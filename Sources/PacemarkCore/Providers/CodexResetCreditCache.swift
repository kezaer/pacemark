import Foundation

protocol CodexResetDetailsRefreshing: Sendable {
    func invalidateResetCreditDetails() async
    func setResetCreditLead(_ lead: ExpiringResetLeadTime?) async
}

actor ResetCreditCache {
    private var identity: AccountIdentity?
    private var count: Int?
    private var lead: ExpiringResetLeadTime?
    private var details: BankedCreditDetails?
    private var generation = 0

    func invalidate() {
        details = nil
        generation += 1
    }

    func setLead(_ lead: ExpiringResetLeadTime?) { self.lead = lead }

    func read(count: Int?, identity: AccountIdentity?, now: Date,
              load: @Sendable () async -> [BankedCreditDetails.Credit]?) async -> BankedCreditDetails? {
        if identity != self.identity || self.count != count { invalidate() }
        self.identity = identity
        self.count = count
        guard let count, count > 0 else { return nil }
        if let details, now.timeIntervalSince(details.observedAt) < 21_600,
           !needsFreshDetails(details, now: now) { return details }
        generation += 1
        let request = generation
        let credits = await load()
        guard request == generation else { return nil }
        if let credits { details = .init(credits: credits, observedAt: now) }
        return details
    }

    private func needsFreshDetails(_ details: BankedCreditDetails, now: Date) -> Bool {
        guard let earliest = details.credits.compactMap(\.expiresAt).min() else { return false }
        if !(now < earliest) { return true }
        guard let lead else { return false }
        let entry = earliest.addingTimeInterval(-lead.interval)
        return details.observedAt < entry && !(now < entry)
    }
}
