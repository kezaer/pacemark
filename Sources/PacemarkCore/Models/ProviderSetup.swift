public enum SetupSessionCopy {
    public static let showTerminal = "Show Terminal"
    public static let continueSetup = "Continue Setup"
    public static let closeSetup = "Close setup, then try again"
    public static let waitingForSignIn = "Waiting for sign-in…"
    public static let waitingForClaudeCode = "Waiting for Claude Code…"
    public static let waitingForDeviceCode = "Waiting for device code…"

    public static func blockedByProviderLogin(_ provider: ProviderID) -> String {
        "Another \(provider.toolName) sign-in is open"
    }
}

/// R2C6 — one verb for the whole flow: **sign in**. The app used to name one act four ways
/// ("sign in" / "connect" / "set up" / "needs sign-in"), so a status sentence, a card title,
/// the popover footer and a Settings row could each call it something different and the
/// reader had to work out whether the buttons did different things. All four CLIs call it
/// `login`; "connect" describes nothing the user actually does.
///
/// The wording lives in Core rather than in a view because four surfaces render it — the
/// popover card, the popover footer, the guided setup card and the Settings account row —
/// and a rename that reaches three of them is how the four names happened the first time.
public enum ProviderSignInCopy {
    /// B3T: every label here is a button on some surface, so both are Title Case.
    public static let button = "Sign In"
    public static let buttonAgain = "Sign In Again"

    /// The official CLI a provider's sign-in runs in, named the way its own docs name it.
    public static func cliName(for providerID: ProviderID) -> String {
        if let source = providerID.grokBuildSourceName { return source }
        return switch providerID {
        case .claude: "Claude CLI"
        case .codex: "Codex CLI"
        case .copilot: "GitHub Copilot CLI"
        default: "\(providerID.toolName) CLI"
        }
    }

    /// The name install and discovery copy uses. Claude's command ships inside the Claude
    /// Code product, so "not installed" has to name the product a user would go and get;
    /// the sign-in sentence names the command they run.
    public static func cliProductName(for providerID: ProviderID) -> String {
        providerID == .claude ? "Claude Code CLI" : cliName(for: providerID)
    }

    /// The account-state sentence shared by the popover card and the Settings account row.
    public static func status(for providerID: ProviderID, again: Bool = false) -> String {
        "\(again ? "Sign in again" : "Sign in") with the official \(cliName(for: providerID))"
    }

    /// PA10's one-line popover setup status, derived from the same state the card switches on.
    public static func popoverSetup(for providerID: ProviderID, again: Bool = false) -> String {
        again
            ? "Sign in to \(providerID.toolName) again"
            : "Sign in to \(providerID.toolName) to begin"
    }

    /// The guided setup card's title.
    public static func cardTitle(for providerID: ProviderID, again: Bool = false) -> String {
        again
            ? "Sign in to \(providerID.toolName) again"
            : "Sign in to \(providerID.toolName)"
    }

    /// R2C7: the sentence states the cause; the button beside it names the act. "Install
    /// Claude Code to show usage" sat directly above **Install Claude Code**, spending the
    /// card's one explanatory line restating its own button.
    ///
    /// Claude's reads as a failed *search* because Pacemark's locator can also come back
    /// inconclusive (`ProviderCapabilityState`) and neither state may claim more than it
    /// knows; the other three read a file their CLI either wrote or didn't.
    ///
    /// `hasRetainedReading` is true when the card is still showing numbers from an earlier
    /// capture. A "can't find the CLI" sentence above three live-looking percentages leaves
    /// the reader to decide which one to believe, so the sentence reconciles them itself.
    public static func cliMissing(for providerID: ProviderID, hasRetainedReading: Bool = false) -> String {
        let name = cliProductName(for: providerID)
        if hasRetainedReading {
            return "Pacemark can’t find the \(name). Showing the last reading"
        }
        return providerID == .claude
            ? "Pacemark can’t find the \(name) on this Mac"
            : "\(name) isn’t installed on this Mac"
    }
}

/// KTD1/R6 (2026-09-19 sign-in plan): why staging chose the interactive launch over the
/// sign-in script. The two reasons need different waiting copy — an unreadable version
/// leaves the user at the CLI's own screen with `/login` to type, while a never-onboarded
/// extra config shows the CLI's login selector by itself (AE7) — and neither can be
/// re-derived at render time, because the installed CLI can change while the original
/// Terminal is still open.
public enum ClaudeInteractiveLaunchReason: String, Sendable, Equatable, CaseIterable {
    case versionUnreadable
    case neverOnboardedExtraAccount
    case startupQuestion
}

/// KTD11: what an open handoff is asking the user for. It is the one dimension the waiting
/// and confirming copy both turn on, so a workspace approval never borrows a sign-in
/// sentence and vice versa.
public enum SetupWaitingPrompt: Sendable, Equatable, CaseIterable {
    case signIn
    /// R6: the interactive launch chosen because the CLI's version could not be read. The
    /// CLI shows its own screen and the user has to type `/login` there.
    case signInNeedsLoginCommand
    case workspaceApproval
    /// The interactive launch opened so the user can answer a startup question Claude Code
    /// asks before its prompt. Pacemark never answers it, so the copy names no option.
    case startupQuestion
    case deviceCode
    /// KTD11 (OpenCode plan): Sign Out & Set Up Again. OpenCode's logout opens an account
    /// picker in Terminal before the device-code login, so the copy names that step first.
    case deviceCodeAfterSignOut
}

/// KTD11: the literal the user has to pick or type, set apart from the prose in the card's
/// quiet bordered box rather than bolded inside a sentence.
public struct SetupWaitingToken: Sendable, Equatable {
    public let text: String
    /// True when the token is something the user types, so a card sets it in the same
    /// monospaced face the manual-command disclosure uses and drops the "choose this"
    /// checkmark that belongs to an option.
    public let isCommand: Bool

    public init(text: String, isCommand: Bool) {
        self.text = text
        self.isCommand = isCommand
    }
}

public struct SetupWaitingCopy: Sendable, Equatable {
    public let title: String
    public let body: String
    public let token: SetupWaitingToken?

    public init(title: String, body: String, token: SetupWaitingToken? = nil) {
        self.title = title
        self.body = body
        self.token = token
    }
}

/// A provider/setup condition that changes which recovery action Pacemark may offer.
/// These values deliberately carry no provider output, paths, account identity, or
/// caught errors. Presentation copy is derived separately so behavior never depends
/// on matching a user-facing string.
public enum ProviderSetupOutcome: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case claudeCLIMissing
    case claudeLoginRequired
    case claudeTrustRequired
    case claudeUnknownUI
    /// Claude Code is stopped on a recognized one-time question before its prompt (the Chrome
    /// onboarding). Answering it changes the user's Claude settings, so only the user can.
    case claudeStartupQuestion
    case claudeTransientCapture
    case codexCLIMissing
    case codexSignedOutInT3
    case codexSignedOutInFolder
    case codexAppServerUnsupported
    case codexAPIKeyHome
    case codexHomeMissing
    case codexAppServerUnavailable
    case codexAuthAbsent
    case codexPermissionDenied
    case codexUnsafePermissions
    case codexMalformedAuth
    case codexCredentialIO
    case codexRejectedAuth
    case codexSessionUnverified
    case codexStorageMismatch
    case codexCallbackIncomplete
    case grokCLIMissing
    case grokUpdateRequired
    case grokAuthAbsent
    case grokPermissionDenied
    case grokUnsafePermissions
    case grokMalformedAuth
    case grokCredentialIO
    case grokBillingAccountMismatch
    case grokRejectedAuth
    case grokTransientCapture
    case grokUsageFormatChanged
    case grokUsageSetupRequired
    case cursorCLIMissing
    case cursorAuthAbsent
    case cursorTrustRequired
    case cursorMCPApprovalRequired
    case cursorUnknownUI
    case cursorTransientCapture
    case copilotCLIMissing
    case copilotSignedOut
    /// A session log under `~/.copilot` exists but could not be read. A partial sum would
    /// look like a real, lower number, so nothing is shown until every log reads.
    case copilotLogsUnreadable
    // OpenCode plan, KTD3/KTD4/KTD20. KTD22's `opencodeUpdateHeld` is added only if the
    // migration measurement shows the hold is needed.
    case opencodeCLIMissing
    /// The installed `opencode` is older than 2.2.0, so Pacemark never runs its usage read.
    case opencodeUpdateRequired
    case opencodeSignedOut
    /// Connected with a stored API key rather than a Console sign-in, which has no Go usage.
    case opencodeConsoleSignInRequired
    /// The usage read says the Console sign-in can no longer be refreshed.
    case opencodeSignInExpired
    /// The usage read's output no longer matches the contract; only a Pacemark update fixes it.
    case opencodeFormatChanged
    case opencodeTransientCapture
    case antigravityCLIMissing
    /// The installed `agy` is older than the version the usage payload was captured on, so
    /// Pacemark never runs its usage read.
    case antigravityUpdateRequired
    /// A read answered with a model turn or spent tokens, so Pacemark stopped running the
    /// client until it changes. Only a different `agy`, or a Pacemark update, fixes it.
    case antigravityUnsupportedClient
    /// `agy` printed its sign-in prompt instead of answering.
    case antigravitySignedOut
    /// Preserve decoding of captures written before an inconclusive T3 read had its own state.
    case antigravityT3SignInUnverified = "antigravitySignedOutInT3"
    case antigravityManagedSourceUnavailable
    case antigravitySignInTargetUnknown
    /// The usage answer no longer matches the contract; only a Pacemark update fixes it.
    case antigravityFormatChanged
    case antigravityTransientCapture

    // W2A: these render in the popover's 295pt recovery line and again, wrapping freely
    // since S2B, in a ≈197pt account state row. The `\u{00A0}` runs glue tails that would otherwise
    // wrap to a bare orphan at 295 ("CLI" at 7%, "read it" at 13%) and keep an em dash
    // off the start of a line; they are inert at the narrower measure.
    //
    // R2B1: the nbsp-around-em-dash rule now covers the whole set rather than a sample of
    // it — five of the nine dashes were bare, so the same construction wrapped two ways
    // depending on which case produced it.
    //
    // R2C6: the sign-in sentences come from `ProviderSignInCopy`. The "— reconnect" tails
    // became "— sign in again" for the same reason: they are the prose half of a button
    // that now reads "Sign In Again".
    public var message: String {
        switch self {
        case .claudeCLIMissing: ProviderSignInCopy.cliMissing(for: .claude)
        case .claudeLoginRequired: ProviderSignInCopy.status(for: .claude)
        case .claudeTrustRequired: "Approve Pacemark’s workspace in\u{00A0}the\u{00A0}Claude\u{00A0}CLI"
        case .claudeUnknownUI: "Claude opened an unrecognized setup screen"
        case .claudeStartupQuestion: "Claude Code is waiting on a one-time question"
        case .claudeTransientCapture: "Couldn’t read Claude usage, retrying"
        case .codexCLIMissing: ProviderSignInCopy.cliMissing(for: .codex)
        case .codexSignedOutInT3, .codexSignedOutInFolder: "Sign in to Codex for this folder"
        case .codexAppServerUnsupported: "Update the Codex CLI for this account to read usage"
        case .codexAPIKeyHome: "Sign in with a ChatGPT subscription to see Codex usage"
        case .codexHomeMissing: "Pacemark can’t find this Codex folder"
        case .codexAppServerUnavailable: "Couldn’t read Codex usage, retrying"
        case .codexAuthAbsent: ProviderSignInCopy.status(for: .codex)
        case .codexPermissionDenied: "Allow Pacemark to read the Codex sign-in file"
        case .codexUnsafePermissions: "Codex sign-in isn’t stored privately. Sign in again"
        case .codexMalformedAuth: "Codex sign-in data is unreadable. Sign in again"
        case .codexCredentialIO: "Couldn’t read Codex sign-in data"
        // R2C6: the canonical re-auth state, so it carries the re-auth sentence verbatim;
        // the two diagnostic siblings above keep their cause and take only the new tail.
        case .codexRejectedAuth: ProviderSignInCopy.status(for: .codex, again: true)
        case .codexSessionUnverified: "Couldn’t verify the Codex session"
        case .codexStorageMismatch: "Codex saved its sign-in where Pacemark can’t\u{00A0}read\u{00A0}it"
        case .codexCallbackIncomplete: "Codex sign-in didn’t finish"
        case .grokCLIMissing: ProviderSignInCopy.cliMissing(for: .grok)
        case .grokUpdateRequired: "Update the Grok Build CLI to read usage"
        case .grokAuthAbsent: ProviderSignInCopy.status(for: .grok)
        case .grokPermissionDenied: "Couldn’t check Grok Build CLI sign-in"
        case .grokUnsafePermissions: "Grok Build CLI sign-in isn’t stored privately. Sign in again"
        case .grokMalformedAuth: "Grok Build CLI sign-in data is unreadable. Sign in again"
        case .grokBillingAccountMismatch: "Grok Build billing and CLI accounts differ"
        case .grokCredentialIO: "Couldn’t read Grok Build CLI sign-in data"
        case .grokRejectedAuth: ProviderSignInCopy.status(for: .grok, again: true)
        case .grokTransientCapture: "Couldn’t read usage from the Grok Build CLI, retrying"
        case .grokUsageFormatChanged: "Pacemark couldn’t read the Grok Build /usage screen"
        case .grokUsageSetupRequired: "Open Grok Build and finish setup to read usage"
        case .cursorCLIMissing: ProviderSignInCopy.cliMissing(for: .cursor)
        case .cursorAuthAbsent: ProviderSignInCopy.status(for: .cursor)
        case .cursorTrustRequired: "Approve Pacemark’s workspace in the Agent CLI"
        case .cursorMCPApprovalRequired: "Review the Agent CLI’s external tools"
        case .cursorUnknownUI: "The Agent CLI opened an unrecognized screen"
        case .cursorTransientCapture: "Couldn’t read usage from the Agent CLI, retrying"
        case .copilotCLIMissing: ProviderSignInCopy.cliMissing(for: .copilot)
        case .copilotSignedOut: ProviderSignInCopy.status(for: .copilot)
        case .copilotLogsUnreadable: "Couldn’t read Copilot session logs, retrying"
        // KTD21's copy table.
        case .opencodeCLIMissing: ProviderSignInCopy.cliMissing(for: .opencode)
        case .opencodeUpdateRequired: "Go usage needs OpenCode 2.2 or later"
        case .opencodeSignedOut: ProviderSignInCopy.status(for: .opencode)
        case .opencodeConsoleSignInRequired: "Sign in to OpenCode Console to see Go usage"
        case .opencodeSignInExpired: ProviderSignInCopy.status(for: .opencode, again: true)
        case .opencodeFormatChanged: "Pacemark can’t read OpenCode usage after an OpenCode change. Contact support"
        case .opencodeTransientCapture: "Couldn’t read OpenCode usage, retrying"
        case .antigravityCLIMissing: ProviderSignInCopy.cliMissing(for: .antigravity)
        case .antigravityUpdateRequired: "Antigravity usage needs agy\u{00A0}1.5.9 or later"
        case .antigravityUnsupportedClient: "Pacemark paused Antigravity after an agy change. Contact support"
        case .antigravitySignedOut: ProviderSignInCopy.status(for: .antigravity)
        case .antigravityT3SignInUnverified: "Couldn’t verify Antigravity sign-in through T3 Code"
        case .antigravityManagedSourceUnavailable: "Set up the Antigravity source in T3 Code"
        case .antigravitySignInTargetUnknown: "Choose Check Now to find which Antigravity source needs sign-in"
        case .antigravityFormatChanged: "Pacemark can’t read Antigravity usage after an agy change. Contact support"
        case .antigravityTransientCapture: "Couldn’t read Antigravity usage, retrying"
        }
    }

    /// Only outcomes that positively identify a missing or rejected subscription login.
    public var confirmsSignOut: Bool {
        switch self {
        case .claudeLoginRequired, .codexAuthAbsent, .codexRejectedAuth, .codexSignedOutInT3,
             .codexSignedOutInFolder, .grokAuthAbsent, .grokRejectedAuth, .cursorAuthAbsent,
             .copilotSignedOut, .opencodeSignedOut, .opencodeSignInExpired,
             .antigravitySignedOut:
            true
        default:
            false
        }
    }

    var antigravitySignInTarget: AntigravitySignInTarget? {
        switch self {
        case .antigravitySignedOut: .system
        case .antigravityT3SignInUnverified, .antigravityManagedSourceUnavailable: .t3Managed
        default: nil
        }
    }

    public var requiresSignIn: Bool {
        confirmsSignOut || isNeverSignedIn || self == .codexUnsafePermissions || self == .codexMalformedAuth
            || self == .grokUnsafePermissions || self == .grokMalformedAuth
    }

    public var isPermanent: Bool {
        switch self {
        case .claudeUnknownUI, .claudeTransientCapture, .codexCredentialIO, .codexSessionUnverified, .codexAppServerUnavailable,
             .grokCredentialIO, .grokBillingAccountMismatch, .grokTransientCapture, .grokUsageFormatChanged, .grokUsageSetupRequired, .cursorUnknownUI,
             .cursorTransientCapture, .copilotLogsUnreadable,
             .opencodeFormatChanged, .opencodeTransientCapture,
             .antigravityFormatChanged, .antigravityTransientCapture, .antigravitySignInTargetUnknown,
             .antigravityT3SignInUnverified:
            false
        default:
            true
        }
    }

    /// True only when the account has never completed its first official CLI login.
    /// Timer backoff keys off this typed state rather than enumerating providers.
    public var isNeverSignedIn: Bool {
        switch self {
        // KTD12 (OpenCode plan): an API-key connection has never signed in to the Console.
        case .claudeLoginRequired, .codexAuthAbsent, .grokAuthAbsent, .cursorAuthAbsent, .copilotSignedOut,
             .opencodeSignedOut, .opencodeConsoleSignInRequired, .antigravitySignedOut,
             .codexSignedOutInT3, .codexSignedOutInFolder, .codexAPIKeyHome:
            true
        default:
            false
        }
    }

    /// B3T (Kyle, Sep 2026): every label here is a button on some surface, so all of them
    /// are Title Case — round 3's sentence case made them read as prose beside the sentences
    /// they answer, which is exactly what a chip must not do once B3H removes its resting box.
    ///
    /// PA11: one label per action — `.checkNow` is always "Check Now". The old split ("Check
    /// Again" in a primary slot, "Check Now" in a secondary one) named the same forced poll two
    /// ways on adjacent cards. "Refresh" stays reserved for the footer's whole-app poll.
    ///
    /// R2C6 extends PA11 one level up, on the most consequential action: signing in is
    /// **Sign In** the first time and **Sign In Again** on a re-auth, on every provider and
    /// every surface. "Connect Codex", "Connect Grok", "Connect Cursor", "Reconnect …" and
    /// "Open Claude Setup" were five names for those two acts.
    public func recoveryPresentation(for account: ProviderAccount) -> ProviderRecoveryPresentation {
        recoveryPresentation
    }

    public var recoveryPresentation: ProviderRecoveryPresentation {
        switch self {
        case .claudeCLIMissing:
            // R7: mirrors the capability presentation — install guidance plus a fresh
            // discovery check, never a copied bare-name command.
            .init(status: message, primaryLabel: "Install Claude Code", primaryAction: .installClaudeCLI,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .claudeLoginRequired:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .openClaudeSetup,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .claudeTrustRequired:
            // KTD5 (2026-09-19 sign-in plan): approval is its own handoff purpose. Sharing
            // Sign In's action staged the sign-in script, which exits on an already
            // signed-in account before the approval prompt can appear (AE3).
            .init(status: message, primaryLabel: "Open Claude Workspace", primaryAction: .openClaudeWorkspace,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .claudeStartupQuestion:
            // The question sits in front of the prompt only in an interactive launch, so the
            // recovery opens one for the user to answer. Guided Setup runs the sign-in
            // script, which exits on a signed-in account before the question can appear.
            .init(status: message, primaryLabel: "Open Claude Code", primaryAction: .answerClaudeQuestion,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .claudeUnknownUI:
            // An unrecognized screen is almost always another startup question. The old
            // "Open Guided Setup" secondary ran the sign-in script, which can never show it,
            // so it was a dead end; the interactive launch lets the user see the screen.
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow,
                  secondaryLabel: "Open Claude Code", secondaryAction: .answerClaudeQuestion)
        case .claudeTransientCapture:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow,
                  secondaryLabel: "Open Guided Setup", secondaryAction: .openClaudeSetup)
        case .codexCLIMissing:
            .init(status: message, primaryLabel: "Install Codex CLI", primaryAction: .installCodexCLI)
        case .codexSignedOutInT3, .codexSignedOutInFolder, .codexAPIKeyHome:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .connectCodex,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .codexAppServerUnsupported, .codexHomeMissing, .codexAppServerUnavailable:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .codexAuthAbsent:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .connectCodex,
                  secondaryLabel: "Use Device Code", secondaryAction: .connectCodexDeviceCode,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .codexPermissionDenied:
            .init(status: message, primaryLabel: "Privacy and Security Help", primaryAction: .showPrivacyGuidance,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .codexUnsafePermissions, .codexMalformedAuth, .codexRejectedAuth:
            .init(status: message, primaryLabel: ProviderSignInCopy.buttonAgain, primaryAction: .reconnectCodex,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .codexCredentialIO:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .codexSessionUnverified:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow,
                  secondaryLabel: ProviderSignInCopy.buttonAgain, secondaryAction: .reconnectCodex)
        case .codexStorageMismatch:
            .init(status: message, primaryLabel: "Fix Sign-In…", primaryAction: .resolveCodexStorage,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .codexCallbackIncomplete:
            .init(status: message, primaryLabel: "Reopen Codex Login", primaryAction: .reconnectCodex,
                  secondaryLabel: "Use Device Code", secondaryAction: .connectCodexDeviceCode)
        case .grokCLIMissing:
            .init(status: message, primaryLabel: "Install Grok Build CLI", primaryAction: .installGrokCLI)
        case .grokUpdateRequired:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .grokAuthAbsent:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .connectGrok,
                  secondaryLabel: "Use Device Code", secondaryAction: .connectGrokDeviceCode,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .grokPermissionDenied:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .grokUnsafePermissions, .grokMalformedAuth, .grokRejectedAuth:
            .init(status: message, primaryLabel: ProviderSignInCopy.buttonAgain, primaryAction: .reconnectGrok,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .grokCredentialIO, .grokBillingAccountMismatch, .grokTransientCapture, .grokUsageFormatChanged, .grokUsageSetupRequired:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .cursorCLIMissing:
            .init(status: message, primaryLabel: "Install Agent CLI", primaryAction: .installCursorAgent)
        case .cursorAuthAbsent:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .connectCursor,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .cursorTrustRequired:
            .init(status: message, primaryLabel: "Open Workspace", primaryAction: .openCursorWorkspace,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .cursorMCPApprovalRequired:
            .init(status: message, primaryLabel: "Review External Tools", primaryAction: .reviewCursorTools,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .cursorUnknownUI, .cursorTransientCapture:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow,
                  secondaryLabel: ProviderSignInCopy.buttonAgain, secondaryAction: .connectCursor)
        case .copilotCLIMissing:
            .init(status: message, primaryLabel: "Install Copilot CLI", primaryAction: .installCopilotCLI)
        case .copilotSignedOut:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .connectCopilot,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        // An unreadable log is never a sign-in problem, so it gets a fresh read and no
        // Terminal sign-in.
        case .copilotLogsUnreadable:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .opencodeCLIMissing:
            .init(status: message, primaryLabel: "Install OpenCode CLI", primaryAction: .installOpenCodeCLI,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        // KTD3: a 1.x install needs a major upgrade, which only the user can run. U12 found
        // the default curl and npm installs still give 1.x, so the action explains OpenCode 2
        // rather than promising a one-step update.
        case .opencodeUpdateRequired:
            .init(status: message, primaryLabel: "About OpenCode 2", primaryAction: .updateOpenCode,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .opencodeSignedOut, .opencodeConsoleSignInRequired:
            .init(status: message, primaryLabel: ProviderSignInCopy.button, primaryAction: .connectOpenCode,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .opencodeSignInExpired:
            .init(status: message, primaryLabel: ProviderSignInCopy.buttonAgain, primaryAction: .connectOpenCode,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        // KTD21: the usage route is experimental, and only a Pacemark update can follow a
        // change to it, so the action is the feedback email rather than a sign-in.
        case .opencodeFormatChanged:
            .init(status: message, primaryLabel: "Contact Support", primaryAction: .contactSupport,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .opencodeTransientCapture:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        case .antigravityCLIMissing:
            .init(status: message, primaryLabel: "Install Antigravity CLI", primaryAction: .installAntigravityCLI,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .antigravityUpdateRequired:
            .init(status: message, primaryLabel: "Update Antigravity CLI", primaryAction: .installAntigravityCLI,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        // Check Now is a user request, which reads the local version and resumes only when it
        // changed; nothing else runs the client again.
        case .antigravityUnsupportedClient, .antigravityFormatChanged:
            .init(status: message, primaryLabel: "Contact Support", primaryAction: .contactSupport,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .antigravitySignedOut:
            .init(status: message, primaryLabel: ProviderSignInCopy.button,
                  primaryAction: .connectAntigravity,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow,
                  automaticPolicy: .boundedChecksAfterHandoff)
        case .antigravityT3SignInUnverified:
            .init(status: message, primaryLabel: "Open T3 Code", primaryAction: .openT3Code,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .antigravityManagedSourceUnavailable:
            .init(status: message, primaryLabel: "Manage T3 Source", primaryAction: .openT3Code,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        case .antigravityTransientCapture, .antigravitySignInTargetUnknown:
            .init(status: message, primaryLabel: "Check Now", primaryAction: .checkNow)
        }
    }
}

public enum SetupRecoveryAction: Sendable, Equatable, Hashable {
    case installClaudeCLI
    case openClaudeSetup
    case installCodexCLI
    case openT3Code
    case connectCodex
    case connectCodexDeviceCode
    case reconnectCodex
    case installGrokCLI
    case connectGrok
    case connectGrokDeviceCode
    case reconnectGrok
    case installCursorAgent
    case connectCursor
    case installCopilotCLI
    case connectCopilot
    case installOpenCodeCLI
    /// Opens the maintainers' OpenCode 2 upgrade guide (KTD21).
    case updateOpenCode
    /// Sign In and Sign In Again both run `opencode auth` in Terminal (R6).
    case connectOpenCode
    /// KTD7: the no-Go row's link to OpenCode's Go plans.
    case seeOpenCodeGoPlans
    /// Install and update both open the Antigravity CLI's own page.
    case installAntigravityCLI
    /// Runs the CLI's own interactive Google sign-in in Terminal.
    case connectAntigravity
    /// Opens the same pre-filled feedback email as Settings › About › Send Feedback
    /// (KTD21), so Pacemark still sends nothing itself.
    case contactSupport
    case openClaudeWorkspace
    /// Opens interactive Claude Code in the account's workspace so the user can answer a
    /// startup question (or see an unrecognized screen). Same launch as
    /// `.openClaudeWorkspace`, recorded with `ClaudeInteractiveLaunchReason.startupQuestion`.
    case answerClaudeQuestion
    case openCursorWorkspace
    case reviewCursorTools
    case showPrivacyGuidance
    case resolveCodexStorage
    case checkNow
}

public extension UsageSnapshot.PlanStatus {
    /// KTD7/D2 (OpenCode plan): a live reading with no plan draws one sentence and one
    /// button where the meter would be. Nil for a provider that never reports the status.
    func recoveryPresentation(for providerID: ProviderID) -> ProviderRecoveryPresentation? {
        switch (self, providerID) {
        case (.noActivePlan, .opencode):
            .init(status: "No Go plan on this workspace", primaryLabel: "See Go Plans",
                  primaryAction: .seeOpenCodeGoPlans,
                  secondaryLabel: "Check Now", secondaryAction: .checkNow)
        default:
            nil
        }
    }
}

public enum SetupAutomaticPolicy: Sendable, Equatable, Hashable {
    case none
    case boundedChecksAfterHandoff
}

public struct ProviderRecoveryPresentation: Sendable, Equatable {
    public let status: String
    public let primaryLabel: String
    public let primaryAction: SetupRecoveryAction
    public let secondaryLabel: String?
    public let secondaryAction: SetupRecoveryAction?
    public let automaticPolicy: SetupAutomaticPolicy

    public init(
        status: String,
        primaryLabel: String,
        primaryAction: SetupRecoveryAction,
        secondaryLabel: String? = nil,
        secondaryAction: SetupRecoveryAction? = nil,
        automaticPolicy: SetupAutomaticPolicy = .none
    ) {
        self.status = status
        self.primaryLabel = primaryLabel
        self.primaryAction = primaryAction
        self.secondaryLabel = secondaryLabel
        self.secondaryAction = secondaryAction
        self.automaticPolicy = automaticPolicy
    }
}

/// Redaction-safe filesystem handshake around an external Terminal setup process.
/// The wrapper writes only its redaction-safe handoff mode/PID and exit status; it
/// never writes provider output, credentials, callback data, paths, or account identity.
public struct SetupCompletionMarker: Sendable, Equatable {
    public let pendingPath: String
    public let completedPath: String

    public init(pendingPath: String, completedPath: String) {
        self.pendingPath = pendingPath
        self.completedPath = completedPath
    }
}
