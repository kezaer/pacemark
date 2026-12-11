import Foundation
import os

/// Shared by the Grok and Agent aliases. The disk reservation also covers the
/// developer probe and survives a failed capture, a restart, or a crash.
public final class GrokLegacyUsageFallback: Sendable {
    private static let interval: TimeInterval = 30 * 60
    private static let deferred = GrokUsageSourceResult.failure(.providerSetup(.grokTransientCapture))

    private struct HomeReads {
        let generation = UUID()
        let status: GrokAccountStatus?
        var panel: (startedAt: ContinuousClock.Instant, task: Task<GrokUsageSourceResult, Never>)?
        var billing: Billing?
    }

    private struct Billing {
        let id = UUID()
        let startedAt: ContinuousClock.Instant
        let task: Task<GrokUsageSourceResult, Never>
        var served: Set<ProviderID>
        var completed = false
    }

    private let allowsPanel: @Sendable () -> Bool
    private let uptime: @Sendable () -> ContinuousClock.Instant
    private let now: @Sendable () -> Date
    private let state: GrokUsageProbeState?
    private let capturePanel: @Sendable (GrokCLIUsageSource) async -> GrokUsageSourceResult
    private let readBilling: @Sendable (URL, String?) async -> GrokUsageSourceResult
    private let reads = OSAllocatedUnfairLock(initialState: [URL: HomeReads]())

    public convenience init(allowsPanel: @escaping @Sendable () -> Bool) {
        self.init(
            allowsPanel: allowsPanel, state: .shared, capturePanel: GrokUsageCLIProbe.capture,
            readBilling: { home, officialUserID in
                await GrokHTTPUsageSource(
                    authReader: GrokAuthFileReader(home: home), officialUserID: officialUserID
                ).fetchUsage()
            }
        )
    }

    init(
        allowsPanel: @escaping @Sendable () -> Bool,
        uptime: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        now: @escaping @Sendable () -> Date = { Date() },
        state: GrokUsageProbeState? = nil,
        capturePanel: @escaping @Sendable (GrokCLIUsageSource) async -> GrokUsageSourceResult,
        readBilling: @escaping @Sendable (URL, String?) async -> GrokUsageSourceResult
    ) {
        self.allowsPanel = allowsPanel
        self.uptime = uptime
        self.now = now
        self.state = state
        self.capturePanel = capturePanel
        self.readBilling = readBilling
    }

    public func recoverProbeSessions() async {
        await GrokUsageCLIProbe.recoverPendingSessions()
    }

    func fetch(
        using cli: GrokCLIUsageSource, status: GrokAccountStatus?, provider: ProviderID = .grok
    ) async -> GrokUsageSourceResult {
        let overrides = cli.configuration.environmentOverrides
        let home = Self.home(for: overrides)
        guard status != .signedOut else {
            invalidatePanel(for: overrides)
            return .failure(.providerSetup(.grokAuthAbsent))
        }

        let panelEnabled = allowsPanel()
        let (generation, panelTask) = reads.withLock { reads in
            var current = reads[home] ?? HomeReads(status: status)
            if !Self.sameLogin(current.status, status) {
                current.panel?.task.cancel()
                current.billing?.task.cancel()
                current = HomeReads(status: status)
            }
            let uptime = uptime()
            if let existing = current.panel, existing.startedAt.duration(to: uptime) >= .seconds(Self.interval) {
                current.panel = nil
                current.billing = nil
            }
            if panelEnabled, current.panel == nil,
               state?.reserveAttempt(for: home, at: now(), interval: Self.interval) ?? true {
                current.panel = (uptime, Task { await capturePanel(cli) })
            }
            reads[home] = current
            return (current.generation, panelEnabled ? current.panel?.task : nil)
        }

        // A cooldown on its own does not establish a failed attempt for this login.
        if panelEnabled && panelTask == nil { return Self.deferred }
        let panel = await panelTask?.value ?? .methodUnavailable
        guard reads.withLock({ $0[home]?.generation == generation }) else { return Self.deferred }
        if case .panel = panel { return panel }

        let officialUserID: String?
        if case .signedIn(_, let userID) = status { officialUserID = userID } else { officialUserID = nil }
        let billing = reads.withLock { reads -> Billing? in
            guard var current = reads[home], current.generation == generation else { return nil }
            // Pair sequential alias reads as well as coalescing concurrent ones.
            // A subsequent poll by an already served alias can refresh the billing data.
            let uptime = uptime()
            if var existing = current.billing,
               existing.startedAt.duration(to: uptime) < .seconds(Self.interval),
               !existing.completed || !existing.served.contains(provider) {
                existing.served.insert(provider)
                current.billing = existing
            } else {
                current.billing = Billing(startedAt: uptime, task: Task {
                    guard !Task.isCancelled, state?.isStopping != true else { return .methodUnavailable }
                    let result = await readBilling(home, officialUserID)
                    if case .payload(let data, .http, nil) = result {
                        return .payload(data, transport: .http, observedAt: now())
                    }
                    return result
                }, served: [provider])
            }
            reads[home] = current
            return current.billing
        }
        guard let billing else { return Self.deferred }
        let result = await billing.task.value
        let isCurrent = reads.withLock { reads in
            guard reads[home]?.generation == generation else { return false }
            if reads[home]?.billing?.id == billing.id { reads[home]?.billing?.completed = true }
            return true
        }
        guard isCurrent else { return Self.deferred }

        switch result {
        case .failure(.providerSetup(.grokAuthAbsent)), .failure(.providerSetup(.grokRejectedAuth)):
            // A legacy sign-in can be absent or out of scope even when the current CLI is signed in.
            if case .failure = panel { return panel }
            if case .signedIn = status { return .failure(.providerSetup(.grokCredentialIO)) }
        case .failure(.transient):
            if panel == .failure(.providerSetup(.grokUsageFormatChanged))
                || panel == .failure(.providerSetup(.grokUsageSetupRequired)) { return panel }
        default:
            break
        }
        return result
    }

    func invalidatePanel(for overrides: [String: String]) {
        let home = Self.home(for: overrides)
        reads.withLock { reads in
            let previous = reads.removeValue(forKey: home)
            previous?.panel?.task.cancel()
            previous?.billing?.task.cancel()
        }
    }

    private static func sameLogin(_ lhs: GrokAccountStatus?, _ rhs: GrokAccountStatus?) -> Bool {
        if case .signedIn(_, let lhsID?) = lhs, case .signedIn(_, let rhsID?) = rhs { return lhsID == rhsID }
        return lhs == rhs
    }

    private static func home(for overrides: [String: String]) -> URL {
        let url = overrides["GROK_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok", isDirectory: true)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }
}
