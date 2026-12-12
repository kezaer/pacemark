import Foundation

extension UsageStore {
    public typealias ManualResetConsumer = @Sendable (ProviderAccount, UUID) async
        -> Result<CodexManualResetTransport.Outcome, FailureReason>

    public struct ManualResetOffer: Equatable, Sendable {
        let account: AccountKey
        let generation: UInt64
    }

    public enum ManualResetStatus: Equatable {
        case available(ManualResetOffer), pending(count: Int), automatic
    }

    struct ManualResetAttempt {
        enum Phase: Equatable {
            case idle, consuming, updating(id: UUID, consumedAt: Date)
        }

        struct FeedbackContext: Equatable {
            let count: Int
            let freshness: Freshness
        }

        let offer: ManualResetOffer
        let deductedCount: Int
        var idempotencyKey: UUID?
        var phase: Phase
        var feedbackContext: FeedbackContext?
        var feedback: String?
    }

    public func manualResetStatus(for key: AccountKey) -> ManualResetStatus? {
        guard consumeManualReset != nil, manualResetAccount(for: key) != nil else { return nil }
        if let sending = expiringResets.sendingAccount {
            if let owner = expiringResets.sendingOwner, strongAccountIdentity(for: key) == owner { return .automatic }
            if displayGroupKeys(for: key).contains(sending) { return .automatic }
        }
        if let attempt = manualResetAttempts[key], attempt.phase != .idle, isCurrentManualReset(attempt.offer) {
            return .pending(count: attempt.deductedCount)
        }
        guard (snapshot(for: key).bankedResets ?? 0) > 0 else { return nil }
        return .available(.init(account: key, generation: schedulerAttachmentGeneration(for: key)))
    }

    public func manualResetFeedback(for key: AccountKey) -> String? {
        guard let attempt = manualResetAttempts[key], canShowManualResetFeedback(attempt) else { return nil }
        return attempt.feedback
    }

    public func clearManualResetFeedback(except visible: Set<AccountKey> = []) {
        for key in Array(manualResetAttempts.keys) where !visible.contains(key) {
            clearManualResetFeedback(for: key)
        }
    }

    func clearManualResetFeedback(for key: AccountKey) {
        guard let attempt = manualResetAttempts[key], attempt.feedbackContext != nil else { return }
        if attempt.phase == .idle && attempt.idempotencyKey == nil {
            manualResetAttempts[key] = nil
        } else {
            manualResetAttempts[key]?.feedbackContext = nil
            manualResetAttempts[key]?.feedback = nil
        }
    }

    func clearStaleManualResetFeedback(for key: AccountKey) {
        guard let attempt = manualResetAttempts[key], !canShowManualResetFeedback(attempt) else { return }
        clearManualResetFeedback(for: key)
    }

    private func canShowManualResetFeedback(_ attempt: ManualResetAttempt) -> Bool {
        guard let context = attempt.feedbackContext, isCurrentManualReset(attempt.offer),
              manualResetAccount(for: attempt.offer.account) != nil else { return false }
        let reading = snapshot(for: attempt.offer.account)
        return context.count == reading.bankedResets && context.freshness == reading.freshness
    }

    public func useManualReset(_ offer: ManualResetOffer) async {
        await useManualReset(offer, refreshBudget: .seconds(15))
    }

    @discardableResult
    func useManualReset(
        _ offer: ManualResetOffer, refreshBudget: Duration,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0, clock: .continuous)
        }
    ) async -> Task<Void, Never>? {
        let key = offer.account
        guard manualResetStatus(for: key) == .available(offer), let consumeManualReset,
              let account = manualResetAccount(for: key), let count = snapshot(for: key).bankedResets else { return nil }
        let retried = manualResetAttempts[key].flatMap { $0.offer == offer && $0.idempotencyKey != nil ? $0 : nil }
        let idempotencyKey = retried?.idempotencyKey ?? UUID()
        // A retry after a lost reply keeps its first deduction; the balance may already show it.
        let deductedCount = retried.map { max($0.deductedCount, count - 1) } ?? count - 1
        let confirmationDeadline = now().advanced(by: .seconds(120))
        manualResetAttempts[key] = .init(
            offer: offer, deductedCount: deductedCount, idempotencyKey: idempotencyKey, phase: .consuming,
            feedbackContext: .init(count: count, freshness: snapshot(for: key).freshness)
        )
        defer {
            if let attempt = manualResetAttempts[key], attempt.offer == offer, attempt.phase == .consuming {
                if !isCurrentManualReset(offer) || (attempt.idempotencyKey == nil && attempt.feedback == nil) {
                    manualResetAttempts[key] = nil
                } else {
                    manualResetAttempts[key]?.phase = .idle
                }
            }
        }

        let log = CodexResetLog.manual
        let started = log.attemptStarted()
        let result = await consumeManualReset(account, idempotencyKey)
        log.attemptEnded(result, since: started)
        guard isCurrentManualReset(offer) else { return nil }
        if Self.settledManualReset(result) { manualResetAttempts[key]?.idempotencyKey = nil }
        if let attempt = manualResetAttempts[key], canShowManualResetFeedback(attempt) {
            manualResetAttempts[key]?.feedback = Self.manualResetMessage(result)
        }
        guard case .success(let outcome) = result, manualResetAccount(for: key) != nil else { return nil }
        let usedReset = outcome == .reset || outcome == .alreadyRedeemed
        let pendingPhase: ManualResetAttempt.Phase? =
            usedReset ? .updating(id: idempotencyKey, consumedAt: self.now()) : nil
        let deadline = now().advanced(by: refreshBudget)
        if let phase = pendingPhase {
            manualResetAttempts[key]?.phase = phase
            postManualResetCallout(offer, idempotencyKey: idempotencyKey)
            Task { @MainActor [weak self] in
                do { try await sleepUntil(confirmationDeadline) }
                catch { return }
                guard let self, let attempt = manualResetAttempts[key],
                      attempt.offer == offer, attempt.phase == phase else { return }
                manualResetAttempts[key] = nil
            }
        }
        return Task { @MainActor [weak self] in
            await self?.refreshAfterManualReset(offer, pendingPhase: pendingPhase,
                                                until: deadline, now: now, sleepUntil: sleepUntil)
        }
    }

    func confirmManualReset(for key: AccountKey, from reading: UsageSnapshot) {
        guard let attempt = manualResetAttempts[key], case .updating(_, let consumedAt) = attempt.phase,
              isCurrentManualReset(attempt.offer), reading.freshness == .live,
              let capturedAt = reading.capturedAt, consumedAt < capturedAt,
              let count = reading.bankedResets, count <= attempt.deductedCount else { return }
        manualResetAttempts[key] = nil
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
        return accounts(for: .codex).first { $0.key == key }
    }

    private func isCurrentManualReset(_ offer: ManualResetOffer) -> Bool {
        schedulerAttachmentGeneration(for: offer.account) == offer.generation
    }

    private func refreshAfterManualReset(
        _ offer: ManualResetOffer, pendingPhase: ManualResetAttempt.Phase?, until deadline: ContinuousClock.Instant,
        now: @Sendable () -> ContinuousClock.Instant,
        sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    ) async {
        let key = offer.account
        guard isCurrentManualReset(offer), manualResetAccount(for: key) != nil else { return }
        let log = CodexResetLog.manual
        let started = log.refreshStarted()
        defer { log.refreshEnded(since: started) }
        let merged = mergedBuiltIn(shownBy: key)
        await (schedulerProvider(for: key) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        if let merged, merged == mergedBuiltIn(shownBy: key),
           isCurrentManualReset(offer), manualResetAccount(for: key) != nil {
            let generation = schedulerAttachmentGeneration(for: merged)
            await (schedulerProvider(for: merged) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
            if now() < deadline, merged == mergedBuiltIn(shownBy: key),
               generation == schedulerAttachmentGeneration(for: merged),
               isCurrentManualReset(offer), manualResetAccount(for: key) != nil, !Task.isCancelled {
                scheduler.requestPostAccountAction(merged)
            }
        }
        // Retry unconfirmed usage at 1, 2, and 4 seconds within the existing budget.
        for delay in pendingPhase == nil ? [0] : [0, 1, 2, 4] {
            if delay > 0 { try? await sleepUntil(min(deadline, now().advanced(by: .seconds(delay)))) }
            guard now() < deadline, isCurrentManualReset(offer), manualResetAccount(for: key) != nil,
                  !Task.isCancelled else { return }
            if let pendingPhase, manualResetAttempts[key]?.phase != pendingPhase { return }
            guard await scheduler.refreshAfterAccountAction(key, until: deadline) else { return }
            if let pendingPhase, manualResetAttempts[key]?.phase != pendingPhase { return }
        }
    }

    private func postManualResetCallout(_ offer: ManualResetOffer, idempotencyKey: UUID) {
        guard notificationsEnabled else { return }
        let key = offer.account
        let visible = displayKey(for: key)
        notificationCoordinator?.postResetOutcome(.manualUsed, account: visible, id: idempotencyKey) { [weak self] in
            guard let self else { return false }
            return self.notificationsEnabled && self.isCurrentManualReset(offer) && self.manualResetAccount(for: key) != nil
        }
    }
}
