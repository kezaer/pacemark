import Foundation

/// What the store knows at merge time that the evaluators need: display names and the
/// user's switches. Captured as a value so a post's completion reads what was decided.
public struct NotificationEvaluationContext: Sendable, Equatable {
    public var providerName: String
    /// Nil unless the provider shows more than one account (R13, R16).
    public var accountLabel: String?
    public var useItUp: UseItUpSettings
    public var bankedResetsEnabled: Bool

    public init(providerName: String, accountLabel: String?, useItUp: UseItUpSettings, bankedResetsEnabled: Bool) {
        self.providerName = providerName
        self.accountLabel = accountLabel
        self.useItUp = useItUp
        self.bankedResetsEnabled = bankedResetsEnabled
    }
}

/// Armed by an accepted signed-in reading. A confirmed sign-out consumes the edge,
/// even if delivery is disabled. A banner's UUID identifies that episode after relaunch.
enum SignOutNotificationState: Codable, Equatable, Sendable {
    case armed
    case signedOut(outcome: ProviderSetupOutcome?, episode: UUID)
}

/// KTD1: runs both evaluators on each fresh live merge and posts through the injected
/// seam. KTD6: a ledger is written only after the poster accepts, and only while the
/// account is still attached; an in-flight marker stops a second merge from posting the
/// same limit (or the same account's banked notice) before the first post returns.
@MainActor
public final class NotificationCoordinator {
    private struct LimitKey: Hashable {
        let account: AccountKey
        let windowID: String
    }

    private static let signOutStorageKey = "signOutNotifications.v1"

    private let poster: any NotificationPosting
    private let signOutDefaults: UserDefaults
    private var signOutStates: [AccountKey: SignOutNotificationState] {
        didSet {
            guard signOutStates != oldValue else { return }
            signOutDefaults.set(try? JSONEncoder().encode(signOutStates), forKey: Self.signOutStorageKey)
        }
    }
    private let useItUpLedger: UseItUpLedger
    private let bankedResetBaseline: BankedResetNotificationBaseline
    private var limitsInFlight: Set<LimitKey> = []
    private var bankedInFlight: Set<AccountKey> = []
    /// What each in-flight post will record if it is accepted. An account that leaves its
    /// row mid-post takes these with it (default-login plan, KTD5).
    private var useItUpInFlight: [LimitKey: UseItUpLedgerEntry] = [:]
    private var bankedCountInFlight: [AccountKey: Int] = [:]
    private var pendingPosts: [UUID: Task<Void, Never>] = [:]
    /// P3/P4 package 2: the pace coach, posting through the same seam (KTD1).
    public let paceCoach: PaceCoachCoordinator

    /// Fix round 1 (A2): every ledger a caller does not pass lives in memory, never in
    /// `UserDefaults.standard`, so a harness or test that forgets one cannot touch the user's
    /// preferences. The app composes through `init(poster:defaults:)`.
    public init(
        poster: any NotificationPosting,
        useItUpLedger: UseItUpLedger = UseItUpLedger(defaults: DemoMemoryDefaults()),
        bankedResetBaseline: BankedResetNotificationBaseline = BankedResetNotificationBaseline(defaults: DemoMemoryDefaults()),
        paceCoach: PaceCoachCoordinator? = nil,
        signOutDefaults: UserDefaults = DemoMemoryDefaults()
    ) {
        self.poster = poster
        self.signOutDefaults = signOutDefaults
        self.signOutStates = signOutDefaults.data(forKey: Self.signOutStorageKey)
            .flatMap { try? JSONDecoder().decode([AccountKey: SignOutNotificationState].self, from: $0) } ?? [:]
        self.useItUpLedger = useItUpLedger
        self.bankedResetBaseline = bankedResetBaseline
        self.paceCoach = paceCoach ?? PaceCoachCoordinator(poster: poster)
        self.paceCoach.hasUseItUpReminder = { [weak self] member in
            self?.hasUseItUpReminder(for: member) == true
        }
    }

    private func hasUseItUpReminder(for member: PaceCoachMember) -> Bool {
        let limit = LimitKey(account: member.ref.slot, windowID: member.ref.windowID)
        let entries = [useItUpInFlight[limit], useItUpLedger.entry(for: limit.account, windowID: limit.windowID)]
        return entries.compactMap { $0 }.contains {
            !$0.firedKeys.isEmpty
                && PaceCoachCoordinator.sameCycle($0.deadline, member.reading.deadline, precision: member.reading.resetPrecision)
        }
    }

    /// A1: the production composition. All three ledgers, the pace coach's included, persist in
    /// `defaults` (the launch defaults), so decision state survives a relaunch.
    public convenience init(
        poster: any NotificationPosting,
        defaults: UserDefaults,
        scheduler: any PaceCoachScheduling = TaskPaceCoachScheduler(),
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            poster: poster,
            useItUpLedger: UseItUpLedger(defaults: defaults),
            bankedResetBaseline: BankedResetNotificationBaseline(defaults: defaults),
            paceCoach: PaceCoachCoordinator(
                poster: poster, ledger: PaceCoachLedger(storage: DefaultsPaceCoachLedgerStorage(defaults: defaults)),
                scheduler: scheduler, calendar: calendar, now: now
            ),
            signOutDefaults: defaults
        )
    }

    /// KTD2: the store calls this only for a fresh live merge. `isStillAttached` is read
    /// when a post returns, so a removal or reset that raced it leaves no ledger behind.
    public func receive(
        _ snapshot: UsageSnapshot,
        for account: AccountKey,
        context: NotificationEvaluationContext,
        now: Date,
        historyOwner: HistoryOwner? = nil,
        isStillAttached: @escaping @MainActor () -> Bool
    ) {
        evaluateUseItUp(snapshot, for: account, context: context, now: now,
                        historyOwner: historyOwner, isStillAttached: isStillAttached)
        evaluateBankedReset(snapshot, for: account, context: context, isStillAttached: isStillAttached)
    }

    func receiveSignInObservation(
        _ reading: ReadingHealth, for account: AccountKey, accountLabel: String?, namesAccount: Bool = true,
        providerName: String? = nil,
        canDeliver: @escaping @MainActor () -> Bool
    ) {
        if reading.isLive {
            withdrawSignOutCallout(for: account)
            signOutStates[account] = .armed
            return
        }
        guard case .signedOut(let reason) = reading.status, signOutStates[account] == .armed else { return }

        guard let accountLabel, canDeliver() else {
            // An excluded or disabled account still consumes the edge.
            signOutStates[account] = nil
            return
        }
        let episode = UUID()
        let state = SignOutNotificationState.signedOut(outcome: reason.providerSetupOutcome, episode: episode)
        signOutStates[account] = state
        let content = SignOutCallout.content(for: account, accountLabel: namesAccount ? accountLabel : nil,
                                            health: reading.status, episode: episode, providerName: providerName)
        post(content, canDeliver: { self.signOutStates[account] == state && canDeliver() }) { accepted in
            guard !accepted, self.signOutStates[account] == state else { return }
            self.signOutStates[account] = nil
        }
    }

    func signOutState(for account: AccountKey) -> SignOutNotificationState? { signOutStates[account] }

    func restoreSignOutState(_ state: SignOutNotificationState?, for account: AccountKey) {
        if state != signOutStates[account] { withdrawSignOutCallout(for: account) }
        signOutStates[account] = state
    }

    /// Account removal and Sign Out & Set Up Again, beside the acknowledgement purge (KTD7).
    public func purge(for account: AccountKey) {
        withdrawSignOutCallout(for: account)
        signOutStates[account] = nil
        useItUpLedger.purge(for: account)
        bankedResetBaseline.purge(for: account)
    }

    private func withdrawSignOutCallout(for account: AccountKey) {
        guard case .signedOut(_, let episode) = signOutStates[account] else { return }
        let notice = SignOutCallout.identifier(for: episode)
        let task = UUID()
        pendingPosts[task] = Task { @MainActor in
            await self.poster.remove(identifiers: [notice])
            self.pendingPosts[task] = nil
        }
    }

    /// Default-login plan KTD5: the reminder state that belongs to the account behind
    /// `account`, lifted out when that account leaves the row.
    ///
    /// A post still in flight is counted as delivered. Its completion finds the row
    /// re-attached to another account and writes nothing, so without this the banner the
    /// system already showed would be shown again when the account returns. If that post
    /// is refused after all, the account misses one reminder for that reset, which is the
    /// cheaper error.
    public func parkedState(for account: AccountKey) -> (useItUp: [UseItUpLedgerEntry], bankedBaseline: Int?) {
        var entries = useItUpLedger.entries().filter { $0.account == account }
        for (limit, pending) in useItUpInFlight where limit.account == account {
            if let index = entries.firstIndex(where: { $0.windowID == pending.windowID }),
               entries[index].isSameCycle(as: pending.deadline) {
                let stored = entries[index]
                entries[index] = UseItUpLedgerEntry(
                    account: account,
                    windowID: stored.windowID,
                    deadline: stored.deadline,
                    firedKeys: stored.firedKeys + pending.firedKeys.filter { !stored.firedKeys.contains($0) }
                )
            } else {
                entries.removeAll { $0.windowID == pending.windowID }
                entries.append(pending)
            }
        }
        return (entries, bankedCountInFlight[account] ?? bankedResetBaseline.baselineCount(for: account))
    }

    /// Replaces the row's reminder state with an arriving account's parked state. Empty
    /// state leaves the row with none, so a new account's first banked count seeds
    /// silently and no fired rule carries over.
    public func restore(
        useItUp: [UseItUpLedgerEntry],
        bankedBaseline: Int?,
        for account: AccountKey,
        now: Date
    ) {
        useItUpLedger.restore(useItUp, for: account, now: now)
        bankedResetBaseline.purge(for: account)
        if let bankedBaseline { bankedResetBaseline.record(count: bankedBaseline, for: account) }
    }

    /// Default-login plan KTD11: when the one-row merge ends, the hidden built-in row
    /// takes on what the row that stood for it already announced, because both rows read
    /// one account and only the shown row was evaluated. Same-cycle fired keys are joined;
    /// a newer cycle replaces an older one; the banked baseline follows the shown row's.
    /// The source keeps its own state. With `raisesBankedBaselineOnly` (the merge
    /// beginning, when neither row's baseline is known to be the newer) the target keeps a
    /// higher baseline of its own, so a count already announced is not announced again; a
    /// real drop is recorded by the target's next live reading.
    public func handOver(
        from source: AccountKey,
        to target: AccountKey,
        now: Date,
        raisesBankedBaselineOnly: Bool = false
    ) {
        let incoming = parkedState(for: source)
        var entries = useItUpLedger.entries().filter { $0.account == target }
        for entry in incoming.useItUp {
            guard let index = entries.firstIndex(where: { $0.windowID == entry.windowID }) else {
                entries.append(entry)
                continue
            }
            let stored = entries[index]
            if stored.isSameCycle(as: entry.deadline) {
                entries[index] = UseItUpLedgerEntry(
                    account: target,
                    windowID: stored.windowID,
                    deadline: stored.deadline,
                    firedKeys: stored.firedKeys + entry.firedKeys.filter { !stored.firedKeys.contains($0) }
                )
            } else if entry.deadline > stored.deadline {
                entries[index] = entry
            }
        }
        useItUpLedger.restore(entries, for: target, now: now)
        if let baseline = incoming.bankedBaseline {
            if raisesBankedBaselineOnly,
               let stored = parkedState(for: target).bankedBaseline,
               !(baseline > stored) { return }
            bankedResetBaseline.purge(for: target)
            bankedResetBaseline.record(count: baseline, for: target)
        }
    }

    /// Awaits every post started so far and its ledger write. Tests use it to settle.
    public func waitForPendingPosts() async {
        while let post = pendingPosts.values.first {
            await post.value
        }
        await paceCoach.waitForPendingPosts()
    }

    private func evaluateUseItUp(
        _ snapshot: UsageSnapshot,
        for account: AccountKey,
        context: NotificationEvaluationContext,
        now: Date,
        historyOwner: HistoryOwner?,
        isStillAttached: @escaping @MainActor () -> Bool
    ) {
        guard context.useItUp.isEnabled, !context.useItUp.rules.isEmpty else { return }
        let proposals = UseItUpEvaluator.evaluate(
            snapshot: snapshot,
            account: account,
            settings: context.useItUp,
            ledger: useItUpLedger.entries(),
            now: now
        )
        let activeFiringKeys = Set(context.useItUp.rules.map(\.firingKey))
        for proposal in proposals {
            let limit = LimitKey(account: account, windowID: proposal.windowID)
            guard !limitsInFlight.contains(limit) else { continue }
            if let historyOwner, paceCoach.delaysUseItUp(
                for: HistorySeriesKey(owner: historyOwner, windowID: proposal.windowID),
                deadline: proposal.deadline, precision: proposal.resetPrecision, now: now
            ) { continue }
            limitsInFlight.insert(limit)
            useItUpInFlight[limit] = proposal.ledgerEntry
            let content = NotificationContent.useItUp(
                proposal,
                providerName: context.providerName,
                accountLabel: context.accountLabel,
                now: now
            )
            post(content) { [useItUpLedger] accepted in
                self.limitsInFlight.remove(limit)
                self.useItUpInFlight.removeValue(forKey: limit)
                guard accepted, isStillAttached() else { return }
                useItUpLedger.record(proposal.ledgerEntry, activeFiringKeys: activeFiringKeys, now: now)
            }
        }
    }

    private func evaluateBankedReset(
        _ snapshot: UsageSnapshot,
        for account: AccountKey,
        context: NotificationEvaluationContext,
        isStillAttached: @escaping @MainActor () -> Bool
    ) {
        // The in-flight post decides this account's next baseline; every fresh poll
        // re-decides, so skipping here loses nothing.
        guard !bankedInFlight.contains(account) else { return }
        switch bankedResetBaseline.decide(snapshot: snapshot, account: account, isEnabled: context.bankedResetsEnabled) {
        case .ignore:
            return
        case .record(let count):
            bankedResetBaseline.record(count: count, for: account)
        case .notify(let proposal):
            bankedInFlight.insert(account)
            bankedCountInFlight[account] = proposal.count
            let content = NotificationContent.bankedReset(proposal, accountLabel: context.accountLabel)
            post(content) { [bankedResetBaseline] accepted in
                self.bankedInFlight.remove(account)
                self.bankedCountInFlight.removeValue(forKey: account)
                guard accepted, isStillAttached() else { return }
                bankedResetBaseline.record(count: proposal.count, for: account)
            }
        }
    }

    func postExpiringReset(_ content: NotificationContent, canDeliver: @escaping @MainActor () -> Bool) {
        post(content, canDeliver: canDeliver) { _ in }
    }

    func postResetOutcome(
        _ outcome: NotificationContent.ResetOutcome, account: AccountKey, id: UUID,
        canDeliver: @escaping @MainActor () -> Bool
    ) {
        let content = NotificationContent(identifier: "\(outcome.rawValue).\(id.uuidString)",
                                          threadIdentifier: NotificationContent.threadIdentifier(for: account),
                                          title: outcome.text, body: "", target: .init(account: account))
        post(content, canDeliver: canDeliver) { _ in }
    }

    private func post(
        _ content: NotificationContent,
        canDeliver: @escaping @MainActor () -> Bool = { true },
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let poster = poster
        let id = UUID()
        // Main-actor isolated, so the body cannot run before this assignment lands.
        pendingPosts[id] = Task { @MainActor in
            let accepted = canDeliver() ? await poster.post(content) : false
            completion(accepted)
            // Every accepted post sweeps muted pace banners, so a removal that failed
            // while this post was in flight is retried now rather than at the next poll.
            if accepted { self.paceCoach.reconcileQueuedPaceCallouts() }
            self.pendingPosts[id] = nil
        }
    }
}
