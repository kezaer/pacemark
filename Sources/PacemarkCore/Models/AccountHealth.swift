/// The display state of an account. Poll retry policy remains a property of the failure.
public enum AccountHealth: Sendable, Equatable {
    public enum Pending: Sendable, Equatable {
        case checkingUsage, setup, removing
    }

    public enum Attention: Sendable, Equatable {
        case reading(FailureReason)
        case blockedByProviderLogin(ProviderID)
        case setupOpen
        case setupFailed
        case removalFailed
        case capability(ProviderCapabilityState)
    }

    case live
    case pending(Pending)
    case remembered
    case transientStale(FailureReason)
    case signedOut(FailureReason)
    case needsAction(Attention)
    case planStatus(ProviderRecoveryPresentation)

    public init(
        reading: ReadingHealth, setup: SetupSessionState = .idle,
        removal: AccountRemovalState? = nil, capability: ProviderCapabilityState? = nil
    ) {
        if reading.isRemembered { self = .remembered; return }
        switch removal {
        case .removing: self = .pending(.removing); return
        case .setupActive: self = .needsAction(.setupOpen); return
        case .failed: self = .needsAction(.removalFailed); return
        case nil: break
        }
        switch setup {
        case .preparing, .waiting, .verifying:
            self = .pending(.setup)
        case .blockedByOpenHandoff:
            self = .needsAction(.setupOpen)
        case .blockedByProviderLogin(let providerID, _):
            self = .needsAction(.blockedByProviderLogin(providerID))
        case .failed:
            self = .needsAction(.setupFailed)
        case .removing:
            self = .pending(.removing)
        case .removalFailed:
            self = .needsAction(.removalFailed)
        case .idle, .connected, .cancelled, .removed:
            if reading.isPending, let capability, capability.recoveryPresentation != nil {
                self = .needsAction(.capability(capability))
            } else {
                self = reading.status
            }
        }
    }

    public var shortLabel: String {
        switch self {
        case .live: "Connected"
        case .pending(.checkingUsage): "Checking usage…"
        case .pending(.setup): SetupSessionCopy.waitingForSignIn
        case .pending(.removing): "Removing…"
        case .remembered: "Remembered"
        case .transientStale: Self.staleLabel
        case .signedOut: Self.signedOutLabel
        case .needsAction: "Needs action"
        case .planStatus: Self.noGoPlanLabel
        }
    }

    public static let staleLabel = "Stale"
    static let noGoPlanLabel = "No Go plan"
    public static let signedOutLabel = "Signed out"
    public static let lastReadingLabel = "Last reading"
    public static let signedOutReading = "\(signedOutLabel) · showing last reading"

    /// The reading's explanation. A setup phase can supply its more specific
    /// Terminal prompt, and a setup failure can supply its handoff-specific detail.
    public func sentence(for provider: ProviderID) -> String {
        switch self {
        case .signedOut(let failure), .needsAction(.reading(let failure)):
            recoveryOutcome(for: provider)?.message ?? failure.message
        case .transientStale(let failure): failure.message
        case .needsAction(.blockedByProviderLogin(let provider)):
            SetupSessionCopy.blockedByProviderLogin(provider)
        case .needsAction(.setupOpen): SetupSessionCopy.closeSetup
        case .needsAction(.setupFailed): "Setup failed"
        case .needsAction(.removalFailed): "Couldn’t remove"
        case .needsAction(.capability(let state)):
            state.recoveryPresentation?.status ?? shortLabel
        case .planStatus(let recovery): recovery.status
        default: shortLabel
        }
    }

    public var needsSetupAttention: Bool {
        switch self {
        case .signedOut, .needsAction, .planStatus: true
        default: false
        }
    }

    public var needsSignIn: Bool {
        switch self {
        case .signedOut: true
        case .needsAction(.reading(let failure)): failure.providerSetupOutcome?.requiresSignIn == true
        default: false
        }
    }

    public var showsLastReadStatus: Bool {
        switch self {
        case .transientStale, .signedOut, .needsAction(.reading), .planStatus: true
        default: false
        }
    }

    public var retainedReadingTip: String {
        if case .transientStale(let failure) = self {
            return "Stale reading\n\(failure.message)"
        }
        return Self.lastReadingLabel
    }

    public var isTransientlyStale: Bool {
        if case .transientStale = self { return true }
        return false
    }

    public var confirmsSignOut: Bool {
        if case .signedOut = self { return true }
        return false
    }

    public var readingFailure: FailureReason? {
        switch self {
        case .transientStale(let failure), .signedOut(let failure), .needsAction(.reading(let failure)): failure
        default: nil
        }
    }

    public var planRecovery: ProviderRecoveryPresentation? {
        if case .planStatus(let recovery) = self { return recovery }
        return nil
    }

    public func recoveryOutcome(for provider: ProviderID) -> ProviderSetupOutcome? {
        readingFailure.flatMap { Self.recoveryOutcome(for: $0, provider: provider) }
    }

    public static func recoveryOutcome(for failure: FailureReason, provider: ProviderID) -> ProviderSetupOutcome? {
        if let outcome = failure.providerSetupOutcome { return outcome }
        // Older pending account records use the same preset before their first probe.
        guard failure.message == UsageStore.finishSignInMessage else { return nil }
        return neverSignedInOutcome(for: provider)
    }

    public static func neverSignedInOutcome(for provider: ProviderID) -> ProviderSetupOutcome? {
        switch provider {
        case .claude: return .claudeLoginRequired
        case .codex: return .codexAuthAbsent
        case .grok: return .grokAuthAbsent
        case .cursor: return .cursorAuthAbsent
        case .copilot: return .copilotSignedOut
        case .opencode: return .opencodeSignedOut
        case .antigravity: return .antigravitySignedOut
        default: return nil
        }
    }
}

/// The reading and its provenance. Session state cannot change what a probe observed.
public struct ReadingHealth: Sendable, Equatable {
    public let status: AccountHealth
    private let freshness: Freshness
    public let isRemembered: Bool

    public init(snapshot: UsageSnapshot, isRemembered: Bool = false) {
        self.isRemembered = isRemembered
        freshness = snapshot.freshness
        status = isRemembered ? .remembered : Self.status(for: snapshot)
    }

    public var isLive: Bool { !isRemembered && freshness == .live }
    public var isPending: Bool { !isRemembered && freshness == .pending }
    public var failure: FailureReason? {
        guard !isRemembered, case .stale(let reason) = freshness else { return nil }
        return reason
    }
    public var needsLoginReset: Bool { failure?.isPermanent == true }

    private static func status(for snapshot: UsageSnapshot) -> AccountHealth {
        let plan = snapshot.planStatus?.recoveryPresentation(for: snapshot.providerID)
        switch snapshot.freshness {
        case .pending:
            return .pending(.checkingUsage)
        case .live:
            return plan.map(AccountHealth.planStatus) ?? .live
        case .stale(let failure):
            switch failure {
            case .notLoggedIn, .needsReauth:
                return .signedOut(failure)
            case .providerSetup(let outcome) where outcome.confirmsSignOut:
                return .signedOut(failure)
            case .providerSetup(.opencodeFormatChanged), .providerSetup(.antigravityFormatChanged),
                 .providerSetup(.antigravitySignInTargetUnknown), .providerSetup(.antigravityT3SignInUnverified):
                return .needsAction(.reading(failure))
            default:
                if failure.isPermanent { return .needsAction(.reading(failure)) }
                return plan.map(AccountHealth.planStatus) ?? .transientStale(failure)
            }
        }
    }
}

public extension UsageSnapshot {
    var readingHealth: ReadingHealth { ReadingHealth(snapshot: self) }
    var accountHealth: AccountHealth { readingHealth.status }

    var planStatusRecovery: ProviderRecoveryPresentation? { accountHealth.planRecovery }
}

public extension UsageStore {
    func accountHealth(for row: DisplayAccount, snapshot: UsageSnapshot) -> AccountHealth {
        accountHealth(for: row.key, snapshot: snapshot, isRemembered: row.isRemembered)
    }

    func accountHealth(for key: AccountKey, snapshot: UsageSnapshot, isRemembered: Bool = false) -> AccountHealth {
        accountHealth(for: key, reading: ReadingHealth(snapshot: snapshot, isRemembered: isRemembered))
    }

    func accountHealth(for key: AccountKey, reading: ReadingHealth) -> AccountHealth {
        AccountHealth(
            reading: reading, setup: setupCoordinator?.state(for: key) ?? .idle,
            removal: accountRemovalStates[key],
            capability: providerCapabilities[key.providerID]?.state
        )
    }
}
