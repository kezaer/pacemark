import Foundation

extension UsageStore {
    public typealias ManualResetConsumer = @Sendable (ProviderAccount, UUID) async
        -> Result<CodexManualResetTransport.Outcome, FailureReason>

    public struct ManualResetOffer: Equatable, Sendable {
        let account: AccountKey
        let generation: UInt64
    }

    public enum ManualResetStatus: Equatable {
        case available(ManualResetOffer), using, automatic
    }

    struct ManualResetAttempt {
        let offer: ManualResetOffer
        var idempotencyKey: UUID?
        var isInFlight = false
        var feedback: String?
    }

    public func manualResetStatus(for key: AccountKey) -> ManualResetStatus? {
        guard consumeManualReset != nil, manualResetAccount(for: key) != nil else { return nil }
        if expiringResets.sendingAccount == key { return .automatic }
        if manualResetAttempts[key]?.isInFlight == true { return .using }
        guard (snapshot(for: key).bankedResets ?? 0) > 0 else { return nil }
        return .available(.init(account: key, generation: schedulerAttachmentGeneration(for: key)))
    }

    public func manualResetFeedback(for key: AccountKey) -> String? {
        guard let attempt = manualResetAttempts[key], isCurrentManualReset(attempt.offer) else { return nil }
        return attempt.feedback
    }

    public func useManualReset(_ offer: ManualResetOffer) async {
        let key = offer.account
        guard manualResetStatus(for: key) == .available(offer), let consumeManualReset,
              let account = manualResetAccount(for: key) else { return }
        let previous = manualResetAttempts[key].flatMap { $0.offer == offer ? $0.idempotencyKey : nil }
        let idempotencyKey = previous ?? UUID()
        manualResetAttempts[key] = .init(offer: offer, idempotencyKey: idempotencyKey, isInFlight: true)
        defer {
            if !isCurrentManualReset(offer) || (manualResetAttempts[key]?.idempotencyKey == nil
                                                && manualResetAttempts[key]?.feedback == nil) {
                manualResetAttempts[key] = nil
            } else {
                manualResetAttempts[key]?.isInFlight = false
            }
        }

        let result = await consumeManualReset(account, idempotencyKey)
        guard isCurrentManualReset(offer) else { return }
        manualResetAttempts[key]?.feedback = Self.manualResetMessage(result)
        if Self.settledManualReset(result) { manualResetAttempts[key]?.idempotencyKey = nil }
        switch result {
        case .success(.reset):
            await refreshAfterManualReset(offer, idempotencyKey: idempotencyKey, needsFreshReading: true)
        case .success(.alreadyRedeemed):
            await refreshAfterManualReset(offer, idempotencyKey: idempotencyKey, needsFreshReading: false)
        default:
            break
        }
    }

    private static func settledManualReset(_ result: Result<CodexManualResetTransport.Outcome, FailureReason>) -> Bool {
        switch result {
        case .success: true
        case .failure(let reason): reason.isPermanent || reason.providerSetupOutcome == .codexAppServerUnsupported
        }
    }

    static func manualResetMessage(_ result: Result<CodexManualResetTransport.Outcome, FailureReason>) -> String? {
        switch result {
        case .success(.reset), .success(.alreadyRedeemed): nil
        case .success(.nothingToReset): "No limit to refill right now"
        case .success(.noCredit): "No resets left"
        case .failure(.providerSetup(.codexAppServerUnsupported)): "Update Codex to use resets."
        case .failure: "Couldn’t use the reset. Try again."
        }
    }

    private func manualResetAccount(for key: AccountKey) -> ProviderAccount? {
        guard key.providerID == .codex, schedulerIsEligible(key),
              setupCoordinator?.state(for: key).holdsDisplayMerge != true else { return nil }
        return accounts(for: .codex).first { $0.key == key && $0.borrowedHome == nil }
    }

    private func isCurrentManualReset(_ offer: ManualResetOffer) -> Bool {
        schedulerAttachmentGeneration(for: offer.account) == offer.generation
    }

    private func refreshAfterManualReset(_ offer: ManualResetOffer, idempotencyKey: UUID, needsFreshReading: Bool) async {
        let key = offer.account
        await (schedulerProvider(for: key) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        let before = snapshot(for: key).capturedAt
        // A reset invalidates the displayed usage. Match T3's three retries at 1, 2, and 4 seconds.
        for delay in [0, 1, 2, 4] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard isCurrentManualReset(offer), manualResetAccount(for: key) != nil, !Task.isCancelled else { return }
            await scheduler.refreshAfterAccountAction(key)
            let reading = snapshot(for: key)
            if !needsFreshReading || (reading.freshness == .live && reading.capturedAt != before) { break }
        }
        guard isCurrentManualReset(offer), manualResetAccount(for: key) != nil, notificationsEnabled else { return }
        let visible = displayMergeMaps[.codex]?[key] ?? key
        notificationCoordinator?.postResetOutcome(.manualUsed, account: visible, id: idempotencyKey) { [weak self] in
            guard let self else { return false }
            return self.notificationsEnabled && self.isCurrentManualReset(offer) && self.manualResetAccount(for: key) != nil
        }
    }
}
