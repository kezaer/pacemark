import Foundation

/// Claude usage provider (U4). Reads the real 5-hour and weekly windows from Claude
/// Code's own `/usage` panel via `ClaudeUsageSource` — the compliant path, since the
/// official CLI makes the request and this only reads what it prints. Never throws:
/// a missing CLI or unreadable panel degrades to a typed stale state (KTD7).
public struct ClaudeProvider: UsageProvider {
    public let id = ProviderID.claude
    public let accountID: AccountID
    public let displayName = "Claude"
    public let pollingLane: ProviderPollingLane = .serial("claude-cli")
    public let reportsProviderCapability = true

    private let borrowedPath: CanonicalHomePath?
    private let source: ClaudeUsageSource
    private let emailSource: ClaudeAccountEmailReading?
    private let now: @Sendable () -> Date

    public init(
        source: ClaudeUsageSource = ClaudeUsageCLIProbe(),
        accountID: AccountID = .primary,
        emailSource: ClaudeAccountEmailReading? = nil,
        borrowedPath: CanonicalHomePath? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.borrowedPath = borrowedPath
        self.source = source
        self.accountID = accountID
        self.emailSource = emailSource
        self.now = now
    }

    public func fetchSnapshot() async -> UsageSnapshot {
        await fetchResult().snapshot
    }

    /// Bracket the official usage report with the account metadata for the same CLI
    /// home. If the login changes during the capture, discard the reading.
    public func fetchResult() async -> UsageProviderFetchResult {
        if let borrowedPath, BorrowedHomePaths.existingDirectory(borrowedPath.url) != borrowedPath {
            return accountResult(stale(.transient("Claude config directory unavailable")))
        }
        let before = emailSource?.readAccountIdentity()
        let capture = await source.captureWithTrace()
        // The print-mode report names no tier, so the chip falls back to the account block.
        var metadataPlan: String?
        if case .panel = capture.result { metadataPlan = emailSource?.readPlanLabel() }
        let result = reading(from: capture.result, metadataPlan: metadataPlan)
            .withCLIVersion(capture.trace.cliVersion)
        guard result.snapshot.freshness == .live else {
            // Discovery failures take precedence over any trace from an invalidated launch.
            guard result.capability == .available else { return result }
            return result.withFailureStage(capture.trace.probeFailureStage ?? result.failureStage)
        }
        guard let before, let emailSource else { return result }
        let outcome = AccountIdentityOutcome.bracketing(
            before: before,
            after: emailSource.readAccountIdentity(),
            steadyUnreadableIsAbsent: false
        )
        guard outcome != .unreadable else {
            return .identityUnreadable(for: id, capability: .available)
        }
        return accountResult(result.snapshot.withIdentity(outcome).withAccountEmail(before.email))
            .withCLIVersion(result.cliVersion)
    }

    private func reading(from panel: ClaudePanelResult, metadataPlan: String?) -> UsageProviderFetchResult {
        switch panel {
        case .cliNotFound:
            return capabilityFailure(.confirmedAbsent)
        case .cliInconclusive(let issue):
            return capabilityFailure(.inconclusive(issue))
        case .loginRequired:
            return accountResult(stale(.providerSetup(.claudeLoginRequired)))
        case .workspaceTrustRequired:
            return accountResult(stale(.providerSetup(.claudeTrustRequired)))
        case .startupQuestion:
            return accountResult(stale(.providerSetup(.claudeStartupQuestion)))
        case .unknownUI:
            return accountResult(stale(.providerSetup(.claudeUnknownUI)))
        case .transientCapture:
            return accountResult(stale(.providerSetup(.claudeTransientCapture)))
                .withFailureStage(.capture)
        case .panel(let text, let planHint):
            let parsed = ClaudeUsageParser.parse(text)
            guard !parsed.isEmpty else {
                return accountResult(stale(.providerSetup(.claudeTransientCapture)))
                    .withFailureStage(.parse)
            }
            let capturedAt = now()
            let windows = parsed.map { window in
                let resetSchedule = ClaudeResetNormalizer.schedule(
                    label: window.resetLabel,
                    timeZoneIdentifier: window.resetTimeZoneIdentifier,
                    kind: window.kind,
                    now: capturedAt
                )
                let labelOnlySchedule = ClaudeResetNormalizer.schedule(
                    label: window.resetLabel,
                    timeZoneIdentifier: nil,
                    kind: window.kind,
                    now: capturedAt
                )
                let resetLabel: String? = switch labelOnlySchedule {
                case .unresolved(.absent), .unresolved(.unparseable): nil
                default: window.resetLabel
                }
                let resetTimeZoneIdentifier = resetLabel.flatMap { _ in
                    window.resetTimeZoneIdentifier.flatMap { TimeZone(identifier: $0)?.identifier }
                }
                // D1/N1 (P3/P4 fix round 1): the panel's reset label names a clock time to
                // the minute, and its percentages are whole.
                return UsageWindow(
                    kind: window.kind,
                    utilization: window.percentUsed,
                    resetSchedule: resetSchedule,
                    resetLabel: resetLabel,
                    resetTimeZoneIdentifier: resetTimeZoneIdentifier,
                    resetPrecision: .minute,
                    utilizationQuantumTenths: UtilizationQuantum.wholePercent
                )
            }
            return accountResult(UsageSnapshot(
                providerID: id,
                windows: windows,
                // The tier in the report, then the PTY startup banner, then the CLI's account block.
                planLabel: ClaudeUsageParser.plan(in: text) ?? planHint ?? metadataPlan,
                capturedAt: capturedAt,
                freshness: .live
            ))
        }
    }

    private func capabilityFailure(_ capability: ProviderCapabilityState) -> UsageProviderFetchResult {
        UsageProviderFetchResult(
            snapshot: stale(.transient("Claude CLI capability unavailable, retrying")),
            capability: capability
        )
    }

    private func accountResult(_ snapshot: UsageSnapshot) -> UsageProviderFetchResult {
        UsageProviderFetchResult(snapshot: snapshot, capability: .available)
    }

    private func stale(_ reason: FailureReason) -> UsageSnapshot {
        .stale(for: id, reason: reason)
    }
}
