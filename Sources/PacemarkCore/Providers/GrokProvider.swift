import Foundation

public struct GrokProvider: UsageProvider {
    public let id: ProviderID
    public let accountID: AccountID
    public var displayName: String { id.displayName }
    public var accountCapacity: Int { id == .cursor ? 1 : AccountRegistry.testedEnvelope }
    public let pollingLane: ProviderPollingLane = .serial("grok-cli")

    private let source: any GrokUsageSource
    private let accountStatus: (any GrokAccountStatusReading)?
    private let now: @Sendable () -> Date
    private var resolveOfficialCLI: (@Sendable () -> GrokACPUsageSource)?
    private var structuredCLI: GrokCLIUsageSource?
    private var legacyUsage: GrokLegacyUsageFallback?

    public init(
        source: any GrokUsageSource,
        accountID: AccountID = .primary,
        id: ProviderID = .grok,
        accountStatus: (any GrokAccountStatusReading)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.id = id
        self.source = source
        self.accountID = accountID
        self.accountStatus = accountStatus
        self.now = now
    }

    /// Resolve on each official read so an install or removal can take effect
    /// without restarting the app.
    public init(
        accountID: AccountID, environmentOverrides: [String: String], legacyUsage: GrokLegacyUsageFallback? = nil
    ) {
        self.init(cli: GrokACPUsageSource(grokPath: nil, environmentOverrides: environmentOverrides),
                  accountID: accountID, legacyUsage: legacyUsage)
        resolveOfficialCLI = { GrokACPUsageSource(environmentOverrides: environmentOverrides) }
    }

    public init(
        cli: GrokACPUsageSource, accountID: AccountID = .primary, legacyUsage: GrokLegacyUsageFallback? = nil
    ) {
        let usage = GrokCLIUsageSource(configuration: cli)
        self.init(source: GrokFallbackUsageSource(primary: cli, fallback: usage),
                  accountID: accountID, accountStatus: usage)
        self.structuredCLI = usage
        self.legacyUsage = legacyUsage
    }

    init(agent: GrokCLIUsageSource, legacyUsage: GrokLegacyUsageFallback?) {
        self.init(source: agent, id: .cursor, accountStatus: agent)
        self.structuredCLI = agent
        self.legacyUsage = legacyUsage
    }

    public func invalidateInFlightUsage() {
        guard let structuredCLI else { return }
        legacyUsage?.invalidatePanel(for: structuredCLI.configuration.environmentOverrides)
    }

    public func fetchSnapshot() async -> UsageSnapshot {
        await fetchResult().snapshot
    }

    /// Keep a reading only when the official client's account status agrees on
    /// both sides of the usage request.
    public func fetchResult() async -> UsageProviderFetchResult {
        if let resolveOfficialCLI {
            let cli = await CLIProcessThread.run(resolveOfficialCLI)
            return await GrokProvider(cli: cli, accountID: accountID, legacyUsage: legacyUsage).fetchResult()
        }
        let before = await accountStatus?.readAccountStatus()
        let official = await source.fetchUsage()
        let capture: GrokUsageSourceResult
        if let legacyUsage, let structuredCLI,
           official == .interactiveUsageRequired || official == .methodUnavailable {
            capture = await legacyUsage.fetch(using: structuredCLI, status: before, provider: id)
        } else {
            capture = official
        }
        let snapshot = usageSnapshot(for: capture)
        if capture == .methodUnavailable || capture == .interactiveUsageRequired {
            return UsageProviderFetchResult(snapshot: snapshot).withFailureStage(.methodUnavailable)
        }
        guard snapshot.freshness == .live, let before, let accountStatus else {
            if case .failure = capture, before == .signedOut {
                return UsageProviderFetchResult(snapshot: stale(.providerSetup(.grokAuthAbsent)))
            }
            return UsageProviderFetchResult(snapshot: snapshot)
        }
        let after = await accountStatus.readAccountStatus()
        if before == .signedOut && after == .signedOut {
            return UsageProviderFetchResult(snapshot: stale(.providerSetup(.grokAuthAbsent)))
        }
        guard before != .signedOut, after != .signedOut,
              (before == .unavailable) == (after == .unavailable)
        else { return .identityUnreadable(for: id) }

        let outcome = AccountIdentityOutcome.bracketing(
            before: before.identity(for: id), after: after.identity(for: id)
        )
        guard outcome != .unreadable else { return .identityUnreadable(for: id) }
        return UsageProviderFetchResult(snapshot: snapshot.withIdentity(outcome).withAccountEmail(before.identity(for: id).email))
    }

    private func usageSnapshot(for capture: GrokUsageSourceResult) -> UsageSnapshot {
        switch capture {
        case .payload(let data, .cli, _): return decodeCLIUsage(data)
        case .payload(let data, _, let observedAt): return decode(data, observedAt: observedAt)
        case .panel(let reading):
            return UsageSnapshot(providerID: id, windows: [reading.window], planLabel: reading.plan,
                                 capturedAt: reading.observedAt, freshness: .live)
        case .methodUnavailable, .interactiveUsageRequired: return stale(.providerSetup(.grokUpdateRequired))
        case .cliNotFound: return stale(.providerSetup(.grokCLIMissing))
        case .failure(let reason): return stale(reason)
        }
    }

    private func decodeCLIUsage(_ body: Data) -> UsageSnapshot {
        guard let report = try? JSONDecoder().decode(GrokCLIUsageReportDTO.self, from: body),
              report.status == "ok", let used = report.usedPercent, used.isFinite,
              (0...100).contains(used)
        else { return stale(.decode("Couldn’t read the \(ProviderSignInCopy.cliName(for: id)) usage response")) }

        let schedule: ResetSchedule
        if let reset = DateParsing.iso8601(report.resetsAt) {
            schedule = .scheduled(reset)
        } else {
            schedule = .unresolved(report.resetsAt == nil ? .absent : .unparseable)
        }
        let window = UsageWindow(
            kind: GrokPeriodType.kind(report.period), utilization: used, resetSchedule: schedule,
            utilizationQuantumTenths: UtilizationQuantum.asDelivered(used)
        )
        return UsageSnapshot(
            providerID: id, windows: [window], planLabel: report.plan, capturedAt: now(), freshness: .live
        )
    }

    private func decode(_ body: Data, observedAt: Date?) -> UsageSnapshot {
        guard let normalized = Self.normalizedPayload(body),
              let dto = try? JSONDecoder().decode(GrokBillingResponseDTO.self, from: normalized),
              let config = dto.config,
              let window = usageWindow(config)
        else { return stale(.decode("Couldn’t read the Grok Build CLI usage response")) }

        return UsageSnapshot(
            providerID: id,
            windows: [window],
            planLabel: dto.subscriptionTier,
            capturedAt: observedAt ?? now(),
            freshness: .live
        )
    }

    private func usageWindow(_ config: GrokBillingConfigDTO) -> UsageWindow? {
        let period = config.currentPeriod
        let start = DateParsing.iso8601(period?.start ?? config.billingPeriodStart)
        guard let end = DateParsing.iso8601(period?.end ?? config.billingPeriodEnd) else {
            // Scheduled reset evidence requires a genuine date. Do not manufacture a
            // sentinel when the source stops providing a real period bound.
            return nil
        }
        let duration = start.map { end.timeIntervalSince($0) }
        guard duration == nil || (duration!.isFinite && duration! > 0) else { return nil }

        // N1b/P2 (fix round 2): resolution per payload branch. A percentage field is precise
        // as delivered; used ÷ limit is fractional; an omitted percentage (protobuf default 0)
        // proves nothing, so it is whole percent.
        let utilization: Double?
        var quantum = UtilizationQuantum.wholePercent
        if let preferred = config.creditUsagePercent {
            utilization = preferred
            quantum = UtilizationQuantum.asDelivered(preferred)
        } else if let limit = config.monthlyLimit?.val, limit > 0,
                  let used = config.used?.val {
            utilization = used / limit * 100
            quantum = UtilizationQuantum.fractional
        } else if period != nil {
            // Live capture 2026-08-01: proto3 omitted the zero-valued percentage while
            // retaining a complete typed period. In this verified new-shape response,
            // absence means the scalar's protobuf default (0), not unknown usage.
            utilization = 0
        } else {
            utilization = nil
        }
        guard let utilization, utilization.isFinite else { return nil }

        // N1: a percentage field is precise as delivered; used ÷ limit is fractional. D2: the
        // period's own length is kept even when it is not a week or a month.
        return UsageWindow(
            kind: GrokPeriodType.kind(period?.type, duration: duration),
            utilization: utilization,
            resetSchedule: .scheduled(end),
            utilizationQuantumTenths: quantum,
            declaredDuration: duration
        )
    }

    /// ACP extension responses have shipped both the direct billing object and a
    /// `{ "result": ... }` extension wrapper. Normalize once so the
    /// provider remains transport-agnostic.
    private static func normalizedPayload(_ body: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) else { return nil }
        if let wrapper = object as? [String: Any],
           let nested = wrapper["result"], JSONSerialization.isValidJSONObject(nested) {
            return try? JSONSerialization.data(withJSONObject: nested)
        }
        return body
    }

    private func stale(_ reason: FailureReason) -> UsageSnapshot {
        .stale(for: id, reason: reason)
    }
}
