import Foundation

/// The diagnostic vocabulary deliberately has no free-text, paths, or identity fields.
enum ProbeFailureStage: Codable, Hashable, Sendable {
    case identityRefused
    case discoveryAbsent
    case discovery(CLIExecutableDiscoveryIssue)
    case capabilityUnavailable
    case claudePrint(ClaudePrintAttempts)
    case claudePTYBoot(ClaudePTYBootStage, afterPrint: ClaudePrintAttempts?)
    case claudePTYPanel(ClaudePTYPanelStage, afterPrint: ClaudePrintAttempts?)
    case claudePTYPanelMissing(afterPrint: ClaudePrintAttempts?)
    case antigravityFormat(AntigravityFormatStage)
    case antigravityTransient(AntigravityTransientCause)
    case openCodeFormat(OpenCodeFormatStage)
    case openCodeTransient(OpenCodeTransientCause)
    case codexAppServer(CodexAppServerFailure.Cause)
    case setup(ProviderSetupOutcome)
    case methodUnavailable, capture, parse
    case transient, needsReauth, scopeDenied, notLoggedIn, incomplete

    var label: String {
        switch self {
        case .identityRefused: "identityRefused"
        case .discoveryAbsent: "discovery.absent"
        case .discovery(let issue): "discovery.\(issue.rawValue)"
        case .capabilityUnavailable: "capabilityUnavailable"
        case .claudePrint(let attempts): "claude.print.\(attempts.label)"
        case .claudePTYBoot(let stage, let print): "claude.ptyBoot.\(stage.rawValue)" + printSuffix(print)
        case .claudePTYPanel(let stage, let print): "claude.ptyPanel.\(stage.rawValue)" + printSuffix(print)
        case .claudePTYPanelMissing(let print): "claude.ptyPanel.missing" + printSuffix(print)
        case .antigravityFormat(let stage): "antigravity.format.\(stage.rawValue)"
        case .antigravityTransient(let stage): "antigravity.transient.\(stage.rawValue)"
        case .openCodeFormat(let stage): "opencode.format.\(stage.rawValue)"
        case .openCodeTransient(let stage): "opencode.transient.\(stage.rawValue)"
        case .codexAppServer(let stage): "codex.appServer.\(stage.rawValue)"
        case .setup(let outcome): "setup.\(outcome.rawValue)"
        case .methodUnavailable: "methodUnavailable"
        case .capture: "capture"
        case .parse: "parse"
        case .transient: "transient"
        case .needsReauth: "needsReauth"
        case .scopeDenied: "scopeDenied"
        case .notLoggedIn: "notLoggedIn"
        case .incomplete: "incomplete"
        }
    }

    private func printSuffix(_ attempts: ClaudePrintAttempts?) -> String {
        attempts.map { ".afterPrint.\($0.label)" } ?? ""
    }
}

struct ClaudePrintAttempts: Codable, Hashable, Sendable {
    let first: ClaudePrintStage
    let retry: ClaudePrintStage?

    var label: String {
        first.rawValue + (retry.map { ".retry.\($0.rawValue)" } ?? "")
    }
}

/// One bounded, local record for subscription probe failures. Callers supply only a
/// provider and category, so even an account identifier cannot reach persistence.
@MainActor
public final class ProbeFailureRecord {
    static let storageKey = "probeFailures.v1"
    static let capacity = 50

    enum Provider: String, Codable {
        case claude, codex, grok, cursor, copilot, opencode, antigravity
    }

    enum AccountCategory: String, Codable {
        case builtIn, extra
    }

    struct Entry: Codable, Equatable {
        let timestamp: Date
        let provider: Provider
        let account: AccountCategory
        let stage: ProbeFailureStage
    }

    struct StageCount: Equatable, Sendable {
        let stage: ProbeFailureStage
        let count: Int
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private var entries: [Entry] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return Array(entries.suffix(Self.capacity))
    }

    func note(provider: ProviderID, builtIn: Bool, stage: ProbeFailureStage, at timestamp: Date) {
        guard let provider = Provider(rawValue: provider.raw) else { return }
        let entry = Entry(timestamp: timestamp, provider: provider, account: builtIn ? .builtIn : .extra, stage: stage)
        let newest = Array(entries.suffix(Self.capacity - 1)) + [entry]
        if let encoded = try? JSONEncoder().encode(newest) { defaults.set(encoded, forKey: Self.storageKey) }
    }

    var counts: [StageCount] {
        Dictionary(grouping: entries, by: \.stage)
            .map { StageCount(stage: $0.key, count: $0.value.count) }
            .sorted { $0.stage.label < $1.stage.label }
    }

    public func diagnosticLines() -> [String] {
        let formatter = ISO8601DateFormatter()
        return entries.map {
            "timestamp=\(formatter.string(from: $0.timestamp)) provider=\($0.provider.rawValue)"
                + " account=\($0.account.rawValue) stage=\($0.stage.label)"
        }
    }
}
