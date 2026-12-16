import Foundation

public typealias T3CodexHome = T3Home
public typealias T3CodexScan = T3HomeScan

public struct T3Home: Sendable, Hashable, Codable {
    public let instanceID: String
    public let displayName: String?
    public let path: CanonicalHomePath
    public let binaryPath: String?
    private enum Status: String, Codable { case disabled, unlisted }
    // Older caches omit status, which represents an enabled, listed instance.
    private var status: Status?
    let hasSignInFile: Bool? // Nil when file presence cannot establish sign-in status.
    // Preserve prior tracking during sign-out. Nil identifies a pre-migration cache entry.
    fileprivate(set) var requiresTrackingChoice: Bool?
    // A home discovered at capacity needs Add even if a later scan finds it signed in.
    private var deferredAtCapacity: Bool?

    var isDisabledInT3: Bool { status == .disabled }
    var isListedInT3: Bool { status != .unlisted }

    init(
        instanceID: String, displayName: String?, path: CanonicalHomePath, binaryPath: String?,
        isEnabledInT3: Bool = true, hasSignInFile: Bool? = nil
    ) {
        self.instanceID = instanceID
        self.displayName = displayName
        self.path = path
        self.binaryPath = binaryPath
        self.hasSignInFile = hasSignInFile
        status = isEnabledInT3 ? nil : .disabled
    }

    fileprivate var unlisted: Self {
        var home = self
        home.status = .unlisted
        return home
    }

    fileprivate var deferringTracking: Self {
        var home = self
        home.requiresTrackingChoice = true
        home.deferredAtCapacity = true
        return home
    }

    fileprivate var wasDeferredAtCapacity: Bool { deferredAtCapacity == true }
}

public enum T3HomeScan: Sendable, Equatable {
    case notInstalled
    case found([T3Home])
    case unreadable
}

/// Keep known homes through scan misses so a tracked folder can report its own availability.
public struct T3DiscoveryCache: @unchecked Sendable {
    static let storageKey = "t3CodexDiscovery.v1"
    private let defaults: UserDefaults

    private let provider: ProviderID
    private static let claudeStorageKey = "t3ClaudeDiscovery.v1"

    public init(defaults: UserDefaults, provider: ProviderID = .codex) {
        self.defaults = defaults
        self.provider = provider
    }

    public func load() -> [T3Home] {
        let data = provider == .claude ? defaults.data(forKey: Self.claudeStorageKey) : defaults.data(forKey: Self.storageKey)
        guard let data else { return [] }
        return (try? JSONDecoder().decode([T3Home].self, from: data)) ?? []
    }

    @discardableResult
    public func record(_ scan: T3HomeScan) -> Bool {
        record(scan, preservingLegacyTracking: { [] })
    }

    func record(
        _ scan: T3HomeScan, preservingLegacyTracking: () -> Set<AccountID>,
        keepingDeferredHomes: Set<AccountID> = [],
        deferringAtCapacity: ([T3Home]) -> Set<CanonicalHomePath> = { _ in [] }
    ) -> Bool {
        let homes: [T3Home]
        switch scan {
        case .unreadable: return false
        case .notInstalled: homes = []
        case .found(let found): homes = found
        }
        let previous = load()
        let cachedByPath = Dictionary(previous.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let upgradingSignedOutHomes = homes.contains { home in
            guard let cached = cachedByPath[home.path] else { return false }
            return cached.requiresTrackingChoice == nil && home.hasSignInFile == false
        }
        let previouslyTracked = upgradingSignedOutHomes ? preservingLegacyTracking() : []
        let listed = homes.map { home in
            var home = home
            let cached = cachedByPath[home.path]
            if cached?.wasDeferredAtCapacity == true { return home.deferringTracking }
            if home.hasSignInFile == false {
                let wasTracked = cached != nil && previouslyTracked.contains(.borrowedHome(home.path))
                home.requiresTrackingChoice = cached?.requiresTrackingChoice ?? !wasTracked
            } else {
                home.requiresTrackingChoice = false
            }
            return home
        }
        // Keep missing homes only if they were eligible to track or the user added them.
        let unlisted = previous.filter { !$0.wasDeferredAtCapacity || keepingDeferredHomes.contains(.borrowedHome($0.path)) }
        // Prefer fresh metadata for the same folder, including when T3 renames its instance.
        let candidates = BorrowedHomeRoster.preferredT3Homes(listed + unlisted.map(\.unlisted))
        let deferred = deferringAtCapacity(candidates)
        let updated = candidates.compactMap { home -> T3Home? in
            guard deferred.contains(home.path) else { return home }
            return home.isListedInT3 ? home.deferringTracking : nil
        }
        guard updated != previous,
              let data = try? JSONEncoder().encode(updated)
        else { return false }
        if provider == .claude {
            defaults.set(data, forKey: Self.claudeStorageKey)
        } else {
            defaults.set(data, forKey: Self.storageKey)
        }
        return true
    }
}

public struct BorrowedHomeDecisions: Sendable, Equatable, Codable {
    public struct ManualHome: Sendable, Equatable, Codable {
        public let path: CanonicalHomePath
        public let addedAt: Date
        // Older saved folders were explicitly added and stay tracked.
        var awaitsSignIn: Bool? = nil
    }

    public var manualHomes: [ManualHome] = []
    public var labels: [AccountID: String] = [:]
    public var menuBarBadges: [AccountID: String] = [:]
    public var hidden: Set<AccountID> = []
    var explicitlyTracked: Set<AccountID>?
    var observedDefaultHome: String?
    private var tracksCLIDefaultAlongsideT3: Bool?
    var hasLegacyCLIChoice: Bool { tracksCLIDefaultAlongsideT3 != nil }
    var legacyDefaultWasTracked: Bool { tracksCLIDefaultAlongsideT3 == true }

    static let storageKey = "borrowedCodexHomes.v1"
    static let claudeStorageKey = "borrowedClaudeHomes.v1"
}

public enum BorrowedHomeRoster {
    public struct Resolved: Sendable, Equatable {
        public let visible: [ProviderAccount]
        public let hidden: [ProviderAccount]
    }

    private static func t3Order(_ lhs: T3Home, _ rhs: T3Home) -> Bool {
        (lhs.displayName ?? lhs.instanceID, lhs.instanceID, lhs.path.rawPath, lhs.binaryPath ?? "")
            < (rhs.displayName ?? rhs.instanceID, rhs.instanceID, rhs.path.rawPath, rhs.binaryPath ?? "")
    }

    static func preferredT3Homes(_ homes: [T3Home]) -> [T3Home] {
        var paths: Set<CanonicalHomePath> = []
        return homes.sorted { lhs, rhs in
            if lhs.isListedInT3 != rhs.isListedInT3 { return lhs.isListedInT3 }
            if lhs.isDisabledInT3 != rhs.isDisabledInT3 { return !lhs.isDisabledInT3 }
            return t3Order(lhs, rhs)
        }
        .filter { paths.insert($0.path).inserted }
        .sorted(by: t3Order)
    }

    public static func resolve(provider: ProviderID = .codex, discovered: [T3Home], decisions: BorrowedHomeDecisions) -> Resolved {
        let manualPaths = Set(decisions.manualHomes.map(\.path))
        let t3Homes = preferredT3Homes(discovered)
        let availablePaths = Set(t3Homes.filter { home in
            let id = AccountID.borrowedHome(home.path)
            let chosen = decisions.explicitlyTracked?.contains(id) == true || decisions.manualHomes.contains {
                $0.path == home.path && $0.awaitsSignIn != true
            }
            return home.requiresTrackingChoice == true && !chosen
        }.map(\.path))
        let t3 = t3Homes.compactMap { home -> BorrowedHome? in
            // Keep tracking an unlisted home, but let a stopped home be attached manually.
            let id = AccountID.borrowedHome(home.path)
            guard home.isListedInT3 || (!decisions.hidden.contains(id) && !manualPaths.contains(home.path)
                && !availablePaths.contains(home.path)) else { return nil }
            return BorrowedHome(
                path: home.path, source: .t3Instance(instanceID: home.instanceID, displayName: home.displayName),
                preferredExecutable: home.binaryPath
            )
        }
        let manual = decisions.manualHomes
            .sorted { ($0.addedAt, $0.path.rawPath) < ($1.addedAt, $1.path.rawPath) }
            .map { BorrowedHome(path: $0.path, source: .manual) }
        var seen: Set<AccountID> = []
        var visible: [ProviderAccount] = []
        var hidden: [ProviderAccount] = []
        for home in t3 + manual {
            let id = AccountID.borrowedHome(home.path)
            guard seen.insert(id).inserted else { continue }
            let sourceLabel: String?
            if case .t3Instance(_, let name) = home.source { sourceLabel = name } else { sourceLabel = nil }
            let row = ProviderAccount(
                borrowing: home, providerID: provider,
                label: decisions.labels[id] ?? AccountRegistry.normalizedLabel(sourceLabel)
                    ?? home.path.url.lastPathComponent
            )
            let waitingForFolderSignIn = decisions.manualHomes.contains { $0.path == home.path && $0.awaitsSignIn == true }
            if decisions.hidden.contains(id) || availablePaths.contains(home.path) || waitingForFolderSignIn {
                if home.source.isT3 || waitingForFolderSignIn { hidden.append(row) }
            } else {
                visible.append(row)
            }
        }
        return Resolved(visible: visible, hidden: hidden)
    }
}

public enum BorrowedHomeRejection: Error, Sendable, Equatable {
    case notADirectory
    case isCLIDefault
    case insidePacemarkStorage
    case alreadyTracked(AccountKey)
    case atCapacity
    case unsupportedProvider

    public var message: String {
        switch self {
        case .notADirectory: "Choose an existing Codex folder."
        case .isCLIDefault: "Use the CLI row to track the default Codex home."
        case .insidePacemarkStorage: "Choose a folder outside Pacemark’s account storage."
        case .alreadyTracked: "This folder is already listed in \(ProviderID.codex.displayName) accounts."
        case .atCapacity: "Remove an account before adding another folder."
        case .unsupportedProvider: "External folders are unavailable."
        }
    }
}
