import Foundation
import os

/// One instance per launch, shared by the Grok and Agent aliases. The panel opens
/// at most once per half hour for the same CLI home, even for manual refreshes.
public final class GrokLegacyUsageFallback: Sendable {
    private struct Attempt {
        let startedAt: ContinuousClock.Instant
        let status: GrokAccountStatus?
        var task: Task<GrokUsageSourceResult, Never>?
    }

    private let allowsPanel: @Sendable () -> Bool
    private let uptime: @Sendable () -> ContinuousClock.Instant
    private let capturePanel: @Sendable (GrokCLIUsageSource) async -> GrokUsageSourceResult
    private let readBilling: @Sendable (URL) async -> GrokUsageSourceResult
    private let attempts = OSAllocatedUnfairLock(initialState: [URL: Attempt]())

    public init(allowsPanel: @escaping @Sendable () -> Bool) {
        self.allowsPanel = allowsPanel
        self.uptime = { .now }
        self.capturePanel = GrokUsageCLIProbe.capture
        self.readBilling = { home in
            await GrokHTTPUsageSource(authReader: GrokAuthFileReader(home: home)).fetchUsage()
        }
    }

    init(
        allowsPanel: @escaping @Sendable () -> Bool,
        uptime: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        capturePanel: @escaping @Sendable (GrokCLIUsageSource) async -> GrokUsageSourceResult,
        readBilling: @escaping @Sendable (URL) async -> GrokUsageSourceResult
    ) {
        self.allowsPanel = allowsPanel
        self.uptime = uptime
        self.capturePanel = capturePanel
        self.readBilling = readBilling
    }

    func fetch(using cli: GrokCLIUsageSource, status: GrokAccountStatus?) async -> GrokUsageSourceResult {
        guard status != .signedOut else { return .failure(.providerSetup(.grokAuthAbsent)) }
        let home = Self.home(for: cli.configuration.environmentOverrides)
        let panel = await readPanel(using: cli, home: home, status: status)
        if case .panel = panel { return panel }
        let billing = await readBilling(home)
        switch billing {
        case .failure(.providerSetup(.grokAuthAbsent)), .failure(.providerSetup(.grokRejectedAuth)):
            // The legacy credential may be absent or out of scope even when the
            // current interactive client is signed in.
            if case .failure = panel { return panel }
            if case .signedIn = status { return .failure(.providerSetup(.grokCredentialIO)) }
        case .failure(.transient):
            if panel == .failure(.providerSetup(.grokUsageFormatChanged))
                || panel == .failure(.providerSetup(.grokUsageSetupRequired)) { return panel }
        default:
            break
        }
        return billing
    }

    func invalidatePanel(for overrides: [String: String]) {
        let home = Self.home(for: overrides)
        // Keep the reservation so a manual setup action cannot start another session
        // inside the interval. A subsequent read can use the official billing path.
        attempts.withLock { $0[home]?.task = nil }
    }

    private static func home(for overrides: [String: String]) -> URL {
        let url = overrides["GROK_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok", isDirectory: true)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func readPanel(
        using cli: GrokCLIUsageSource, home: URL, status: GrokAccountStatus?
    ) async -> GrokUsageSourceResult {
        guard allowsPanel() else { return .methodUnavailable }
        let now = uptime()
        let attempt = attempts.withLock { attempts -> Attempt in
            attempts = attempts.filter { $0.value.startedAt.duration(to: now) < .seconds(30 * 60) }
            if var attempt = attempts[home] {
                // A login change invalidates the reading without removing the rate limit.
                if attempt.status != status {
                    attempt.task = nil
                    attempts[home] = attempt
                }
                return attempt
            }
            let task = Task { await capturePanel(cli) }
            let attempt = Attempt(startedAt: now, status: status, task: task)
            attempts[home] = attempt
            return attempt
        }
        guard let task = attempt.task else { return .methodUnavailable }
        let result = await task.value
        let isCurrent = attempts.withLock { attempts in
            attempts[home]?.startedAt == attempt.startedAt && attempts[home]?.task != nil
        }
        return isCurrent ? result : .methodUnavailable
    }
}
