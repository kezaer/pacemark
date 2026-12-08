#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import PacemarkCore
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

/// First-run Claude sign-in flow (onboarding redesign, Jul 2026): the trust-required
/// failure renders as a calm, guided "Sign in to Claude" card — value proposition, one
/// primary action, three numbered steps — instead of an amber error. After the user
/// opens setup it becomes a "Waiting for approval…" card, so the existing silent
/// auto-retries (12/35/75s) have visible feedback. Values were tuned in the HTML
/// mockup (.context/pacemark-claude-onboarding.html) and are transferred 1:1.
@MainActor
enum ClaudeSetupSession {
    /// Waiting state lives in the observable `SetupSessionActivity` so rows repaint
    /// the instant a Terminal handoff opens; cleared on app relaunch, so the payoff
    /// chip never becomes permanent UI.
    private static var retryTasks: [AccountID: [Task<Void, Never>]] = [:]

    static func openedSetupAt(for accountID: AccountID) -> Date? {
        SetupSessionActivity.shared.openedAt(for: AccountKey(providerID: .claude, accountID: accountID))
    }

    static func setOpenedSetupAt(_ date: Date?, for accountID: AccountID) {
        SetupSessionActivity.shared.set(date, for: AccountKey(providerID: .claude, accountID: accountID))
    }

    /// Built-in-account accessor kept for the single-account flow (popover footer,
    /// render harness).
    static var openedSetupAt: Date? {
        get { openedSetupAt(for: .primary) }
        set { setOpenedSetupAt(newValue, for: .primary) }
    }

    /// The Claude workspace the probe drives for an account. Built-in keeps the
    /// original shared folder; extras get their own home under `AccountStorage`.
    static func workspaceURL(for account: ProviderAccount) -> URL {
        account.isBuiltIn
            ? ClaudeUsageWorkspace.defaultDirectoryURL
            : AccountStorage.claudeWorkspaceDirectoryURL(for: account)
    }

    /// KTD5: only a validated absolute executable yields a manual command. The old
    /// nil-path form produced bare `claude` — the very lookup that already failed.
    static func command(
        for account: ProviderAccount = .builtIn(for: .claude),
        executablePath: String
    ) -> String? {
        let configuration = ProviderAccountConfiguration.make(for: account)
        return ClaudeSetupCommand.manualCommand(for: ClaudeSetupDescriptor(
            accountKey: account.key,
            executablePath: executablePath,
            loginPath: "",
            workspaceDirectory: configuration.claudeWorkspaceDirectory?.path ?? workspaceURL(for: account).path,
            configDirectory: configuration.claudeConfigDirectory?.path
        ))
    }

    /// Resolves through the shared locator so every displayed/copied command names the
    /// same validated executable the probe launches (R6). No resolution, no command.
    static func resolvedCommand(
        for account: ProviderAccount = .builtIn(for: .claude),
        locator: any CLIExecutableLocating = SetupSessions.claudeLocator
    ) async -> String? {
        guard let executablePath = await locator.locate().path else { return nil }
        return command(for: account, executablePath: executablePath)
    }

    private static func ensureWorkspace(for setup: SetupCapableAccount) throws -> URL {
        guard let owned = setup.ownedHome else { return try ClaudeUsageWorkspace.ensureDefaultDirectory() }
        try AccountStorage.ensureDirectories(for: owned)
        return workspaceURL(for: setup.account)
    }

    /// Tilde-abbreviated form of a resolved command for display; the absolute command is
    /// what's copied.
    static func displayForm(of command: String) -> String {
        command.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    /// Copies an already-resolved absolute command. Callers hold the resolved value, so
    /// there is no path where an unresolved lookup reaches the pasteboard.
    @discardableResult
    static func copy(_ command: String, for account: ProviderAccount = .builtIn(for: .claude)) -> Bool {
        // Terminal may have filesystem permission the app lacks, and the manual command
        // provisions its own workspace. Never leave an older account command on the pasteboard.
        guard let setup = SetupCapableAccount(account) else { return false }
        _ = try? ensureWorkspace(for: setup)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(command, forType: .string)
    }

    /// Pure staged-script builder for the legacy handoff, extracted so the launch line can
    /// be proven without opening Terminal.
    static func script(
        for account: ProviderAccount,
        workspacePath: String,
        executablePath: String?
    ) -> String {
        let configExport = account.isBuiltIn
            ? ""
            : "export CLAUDE_CONFIG_DIR=\(shellQuoted(AccountStorage.claudeConfigDirectoryURL(for: account).path))\n"
        let intro = account.isBuiltIn
            ? """
            echo "Pacemark needs Claude Code to trust this empty folder before it can read /usage."
            echo
            echo "When Claude asks, choose: Yes, I trust this folder"
            echo "After approving, return to Pacemark. It will retry automatically."
            """
            : """
            echo "Adding another Claude account to Pacemark."
            echo
            echo "1. When Claude asks, sign in with the account you want to add."
            echo "   (This login is kept separate from your main Claude Code account.)"
            echo "2. If Claude asks about this folder, choose: Yes, I trust this folder"
            echo "3. Return to Pacemark. It will pick the account up automatically."
            """
        // R1a: the legacy migrate-installer location joins the fallback PATH so this
        // script's environment matches what discovery searches.
        let introduction = """
        #!/bin/zsh
        clear
        export PATH="$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
        \(configExport)cd \(shellQuoted(workspacePath)) || exit 1
        \(intro)
        echo
        """

        // R7/KTD5: without a validated absolute executable there is no launch to stage —
        // a bare `claude` here repeats the lookup Pacemark already failed.
        guard let executablePath else {
            return introduction + "\n" + """
            echo "Claude Code CLI was not found. Install Claude Code, then reopen Pacemark."
            echo
            echo "Press any key to close this window."
            read -k 1
            exit 127
            """
        }

        let executable = shellQuoted(executablePath)
        return introduction + "\n" + """
        if [[ ! -x \(executable) ]]; then
          echo "The Claude CLI moved or is no longer executable. Reopen Pacemark and try again."
          echo
          echo "Press any key to close this window."
          read -k 1
          exit 127
        fi
        exec \(executable)
        """
    }

    /// Writes and opens the guided `.command` script (same mechanism as before the
    /// redesign), marks the session as waiting, and schedules the auto-retries.
    /// Extra accounts additionally export their `CLAUDE_CONFIG_DIR` and walk the user
    /// through signing in with the account being added. R6: discovery runs before
    /// staging so the script launches the same validated absolute executable the probe
    /// uses. The waiting flag flips first — resolution can take up to the locator's
    /// bounded search — and the call stays sync for UI callers.
    static func openSetup(for account: ProviderAccount = .builtIn(for: .claude), onRetry: @escaping () -> Void) {
        setOpenedSetupAt(Date(), for: account.id)
        Task { @MainActor in
            let executablePath = await SetupSessions.claudeLocator.locate().path
            stageAndOpen(for: account, executablePath: executablePath, onRetry: onRetry)
        }
    }

    private static func stageAndOpen(
        for account: ProviderAccount,
        executablePath: String?,
        onRetry: @escaping () -> Void
    ) {
        guard let setup = SetupCapableAccount(account) else { return }
        do {
            let workspace = try ensureWorkspace(for: setup)
            // Script filename is per-account: a shared name let a second account's
            // Sign In overwrite the script a still-open Terminal was about to run,
            // landing the login in the wrong config home (code-review finding).
            let scriptURL = ClaudeUsageWorkspace.defaultDirectoryURL.deletingLastPathComponent()
                .appendingPathComponent(account.isBuiltIn
                    ? "Open Claude Setup.command"
                    : "Add Claude Account \(account.id.raw.prefix(8)).command")
            let script = script(
                for: account,
                workspacePath: workspace.path,
                executablePath: executablePath
            )
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            guard NSWorkspace.shared.open(scriptURL) else {
                setOpenedSetupAt(nil, for: account.id)
                cancelRetries(for: account.id)
                copyResolvedCommand(for: account, executablePath: executablePath)
                return
            }
            scheduleRetries(for: account.id, onRetry)
        } catch {
            // Failed to stage the handoff: clear the waiting flag (no Terminal ever
            // opened, so a spinner would wait forever — code-review finding) and fall
            // back to the copyable command.
            setOpenedSetupAt(nil, for: account.id)
            cancelRetries(for: account.id)
            copyResolvedCommand(for: account, executablePath: executablePath)
        }
    }

    /// Clipboard fallback for the legacy handoff. It reuses the executable resolved for
    /// this attempt, so it copies nothing when discovery found no validated launcher.
    private static func copyResolvedCommand(for account: ProviderAccount, executablePath: String?) {
        guard let executablePath,
              let command = command(for: account, executablePath: executablePath)
        else { return }
        copy(command, for: account)
    }

    /// Stop pending auto-retries. Called once the connection goes live — otherwise the
    /// 35s/75s retries keep spawning full 20–30s Claude CLI cycles after success, and
    /// the popover footer reads "Refreshing…" for minutes.
    static func cancelRetries(for accountID: AccountID) {
        retryTasks[accountID]?.forEach { $0.cancel() }
        retryTasks[accountID] = nil
    }

    static func cancelRetries() { cancelRetries(for: .primary) }

    private static func scheduleRetries(for accountID: AccountID, _ onRetry: @escaping () -> Void) {
        cancelRetries(for: accountID)
        retryTasks[accountID] = [12.0, 35.0, 75.0].map { delay in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                onRetry()
            }
        }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

/// Setup-flow palette, transferred from the mockup's OKLCH light palette (WCAG-checked:
/// button label ≥4.6:1, chip ink 5.1:1) and its dark equivalents.
///
/// PB13 removed `accentText`: S2B retired the last accent-inked label in the setup flow, so
/// the token had been a duplicate of `ProviderStyle.textAccent(for: .claude)` with no call
/// site left. Codex's CTA gradient lives in its own `CodexSetupStyle` rather than here —
/// mirrored deliberately, so the two provider streams stay decoupled.
enum ClaudeSetupStyle {
    /// R2C18: the four CTA literals moved to `PacemarkBrandRamp` as stops on Claude's
    /// constant-hue ramp (H 38.8°, the `claude-color.svg` fill's own hue). The dark top also
    /// dropped L 0.605 → 0.560: it measured white-on 4.05:1, below AA, while the comment here
    /// claimed the ramp "averages ≈4.5:1". It is 4.92:1 now, asserted in
    /// `BrandColorValuesTests`. This enum stays the setup flow's call surface — the two
    /// provider streams remain decoupled — but the numbers have one home.
    static func buttonTop(dark: Bool) -> Color {
        ProviderStyle.claudeCTATop(dark: dark)
    }
    static func buttonBottom(dark: Bool) -> Color {
        ProviderStyle.claudeCTABottom(dark: dark)
    }
    static func stepBackground(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
    }
    static func stepBorder(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }
    /// R2C18: the value now lives in Core as `ProviderStyle.recessedWell`, because the
    /// Settings preview wells read it too and a Claude-branded token should not own a pane
    /// with no Claude in it. Those Settings call sites are WS-C's to move.
    static func wellBackground(dark: Bool) -> Color {
        ProviderStyle.recessedWell(dark: dark)
    }
    static func codeBackground(dark: Bool) -> Color {
        wellBackground(dark: dark)
    }
    static func hairline(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }
    /// "Connected" chip ink — offset from the bar-fill green so it passes AA as text on
    /// the chip tint in both schemes (light darker, dark brighter + thinner tint).
    ///
    /// R2C18: it was a hand-written green sitting beside a chip fill *derived* from
    /// `healthy` — one chip, two greens. It is now a documented OKLCH lightness offset from
    /// that same token, so the pair cannot drift apart again.
    static func connectedInk(dark: Bool) -> Color {
        ProviderStyle.connectedInk(dark: dark)
    }
    static func connectedBackground(dark: Bool) -> Color {
        ProviderStyle.connectedBackground(dark: dark)
    }
}

/// R2B2: the two guided setup cards ran a five-value top-padding ladder (6/11/12/14/13) and
/// a five-value body band (12.5/11.5/12/11/10.5). Five gaps inside a 7pt spread say nothing
/// about which boundaries are group breaks, so the stack read as one undifferentiated list.
/// The ladder is two values — 12 between siblings, 20 before the steps block, which is the
/// card's one real section break — and the band is two: 12.5 for the lead and the steps that
/// answer it, 11 for the tertiary notes.
enum SetupCardMetrics {
    /// Title → its own subtitle; the tightest bind in the card, unchanged.
    static let leadGap: CGFloat = 6
    static let siblingGap: CGFloat = 12
    static let sectionGap: CGFloat = 20

    static let bodySize: CGFloat = 12.5
    static let noteSize: CGFloat = 11

    /// R2B2: one kerning for the 15/semibold card titles. The app carried −0.15 and −0.2 at
    /// the same size and weight, which is a difference nobody chose.
    static let titleKerning: CGFloat = -0.2
}

/// State 1 — the first-run card: value first, one primary action, guided steps, and the
/// raw command demoted behind a disclosure.
struct ClaudeConnectCard: View {
    var outcome: ProviderSetupOutcome = .claudeTrustRequired
    let onOpenSetup: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: .zero) {
            HStack(spacing: PDS.Space.xs) {
                ProviderLogoView(providerID: .claude, size: 20)
                // R2C6: one title in both branches. The card used to say "Sign in to Claude"
                // for a login and "Connect Claude" for a workspace approval — two verbs for
                // the same guided handoff, in the same card, on the same run.
                Text(ProviderSignInCopy.cardTitle(for: .claude))
                    .font(PDS.Typography.rowTitle)
                    .kerning(SetupCardMetrics.titleKerning)
            }
            Text(outcome == .claudeLoginRequired
                 ? "Sign in with the Claude CLI to show this account’s usage."
                 : "See your remaining Claude usage right here.")
                .font(PDS.Typography.body)
                .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                // PB11: 2pt on every line of popover prose that is allowed to wrap.
                .lineSpacing(2)
                // W2A: the only body copy in this card that was missing the wrap allowance.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SetupCardMetrics.leadGap)
            reassurance
                .padding(.top, SetupCardMetrics.siblingGap)
            Button(action: onOpenSetup) {
                Label(outcome.recoveryPresentation.primaryLabel, systemImage: "terminal")
            }
            .buttonStyle(ClaudePrimaryButtonStyle())
            .padding(.top, SetupCardMetrics.siblingGap)
            steps(dark: dark)
                .padding(.top, SetupCardMetrics.sectionGap)
            ClaudeManualCommandDisclosure()
                .padding(.top, SetupCardMetrics.siblingGap)
        }
    }

    /// "official /usage · no login · never spends usage" — the trust line that makes a
    /// first-run user comfortable pressing the button.
    private var reassurance: some View {
        // R2B2: the tertiary note tier. The inline command run stays 0.5pt under the prose
        // around it — monospace at a matched point size reads a size larger.
        Text("Pacemark reads Claude’s official \(Text("/usage").font(PDS.Typography.code)) panel through the Claude CLI. It never sees your password, and checking doesn’t count against your usage.")
            .font(PDS.Typography.secondary)
            .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
            // PB11: the longest prose in the popover — three lines at 293pt — and the line
            // the audit measured at 1.22 leading against Settings' 1.4.
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func steps(dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: PDS.Space.s) {
            HStack(spacing: PDS.Space.xs) {
                Text("Takes about 20 seconds")
                    .font(PDS.Typography.secondary.weight(.semibold))
                    .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
                    .layoutPriority(1)
                Rectangle()
                    .fill(ClaudeSetupStyle.hairline(dark: dark))
                    .frame(height: 1)
            }
            step(1, Text("Terminal opens and starts Claude for you"), dark: dark)
            // W2A: both steps shed a word so neither drops a one-word orphan at 293pt.
            step(2, outcome == .claudeLoginRequired
                 ? Text("Sign in, then approve the workspace if asked")
                 : Text("Choose \(Text("“Yes, I trust this folder”").fontWeight(.semibold).foregroundColor(PDS.Ink.ink)) when asked"), dark: dark)
            step(3, Text("Return here to see your usage"), dark: dark)
        }
    }

    private func step(_ number: Int, _ text: Text, dark: Bool) -> some View {
        HStack(alignment: .top, spacing: PDS.Space.s) {
            Text("\(number)")
                .font(PDS.Typography.secondary.weight(.bold).monospacedDigit())
                .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                .frame(width: 18, height: 18)
                .background(ClaudeSetupStyle.stepBackground(dark: dark), in: Circle())
                .overlay(Circle().strokeBorder(ClaudeSetupStyle.stepBorder(dark: dark), lineWidth: 1))
            // R2B2: the steps answer the lead, so they read at the lead's size.
            text
                .font(PDS.Typography.body)
                .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                // PB11: 2pt on every line of popover prose that is allowed to wrap.
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// KTD12/R14 (2026-09-19 sign-in plan): the chips the compact shell can offer. Try Again is
/// a distinct action rather than a rename of Check Now — PA11 pins that label to the forced
/// poll, and `checkNowCarriesOneLabelInEverySlot` enforces it.
enum ClaudeWaitingCardAction: Equatable, Identifiable {
    /// R14: only while a handoff is open. It fronts the app that opened it and changes no
    /// session state.
    case showTerminal
    case tryAgain

    var label: String {
        switch self {
        case .showTerminal: SetupSessionCopy.showTerminal
        case .tryAgain: "Try Again"
        }
    }

    var id: String { label }
}

func claudeWaitingCardActions(
    state: SetupSessionState,
    hasActiveHandoff: Bool
) -> [ClaudeWaitingCardAction] {
    switch setupRowRecovery(for: state) {
    case .tryAgain:
        // KTD12: Try Again already fronts the window, so a Show Terminal beside it would be
        // the same gesture twice. Stop Waiting is supplied by the card's own action row.
        return [.tryAgain]
    case .sessionOnly:
        // R14: nothing to front once Terminal has closed, which is the confirming phase.
        return hasActiveHandoff ? [.showTerminal] : []
    case .outcomeRecovery:
        return []
    }
}

/// KTD11/KTD12: everything the compact shell renders, derived outside the view so both the
/// branch and its copy are provable without a render.
struct ClaudeWaitingCardContent: Equatable {
    let title: String
    let detail: String?
    let token: SetupWaitingToken?
    /// False for the two failure states — a stalled wait is not progress.
    let showsProgress: Bool
    let actions: [ClaudeWaitingCardAction]
    /// Review #2 (2026-09-19 sign-in review): false where the copyable command would launch
    /// a CLI staging has already refused. See `claudeShellOffersManualCommand`.
    let showsManualCommand: Bool
    var phase: SetupWaitingPhase? = nil

    func loadingMotion(reduceMotion: Bool) -> SetupMotion {
        SetupMotion.resolve(phase: showsProgress ? phase : nil, surface: .card, reduceMotion: reduceMotion)
    }
}

/// Review #2: the version gate refuses a CLI below 2.1.41 because its sign-in can never be
/// confirmed — so the resulting card must not also hand the user a command that launches
/// that same CLI. Every other shell state keeps the disclosure.
func claudeShellOffersManualCommand(state: SetupSessionState) -> Bool {
    state != .failed(.updateRequired)
}

func claudeWaitingCardContent(
    state: SetupSessionState,
    phase: SetupWaitingPhase?,
    hasActiveHandoff: Bool,
    failureMessage: String?,
    failureDetail: String?
) -> ClaudeWaitingCardContent {
    let actions = claudeWaitingCardActions(state: state, hasActiveHandoff: hasActiveHandoff)
    let showsManualCommand = claudeShellOffersManualCommand(state: state)
    let copy = (phase ?? .waitingForUser(.signIn)).copy
    if case .failed = state {
        return ClaudeWaitingCardContent(
            title: failureMessage ?? copy.title,
            detail: failureDetail,
            token: nil,
            showsProgress: false,
            actions: actions,
            showsManualCommand: showsManualCommand
        )
    }
    return ClaudeWaitingCardContent(
        title: copy.title,
        detail: copy.body,
        token: copy.token,
        showsProgress: true,
        actions: actions,
        showsManualCommand: showsManualCommand,
        phase: phase ?? .waitingForUser(.signIn)
    )
}

/// State 2 — the compact shell a returning user sees for every phase of an open handoff and
/// for the two failures that leave one standing (KTD12). The literal the user has to pick or
/// type is a quiet bordered token (not bold prose) so it never competes with the bold title
/// above it.
struct ClaudeWaitingCard: View {
    let content: ClaudeWaitingCardContent
    let perform: (ClaudeWaitingCardAction) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: .zero) {
            HStack(spacing: PDS.Space.xs) {
                ProviderLogoView(providerID: .claude, size: 20)
                if content.showsProgress {
                    let loading = content.loadingMotion(reduceMotion: reduceMotion)
                    // R7: a persistent vessel occupies the old title indicator's slot.
                    HalftoneVesselView(level: loading.level,
                                      motion: loading.motion, width: 10, height: 16, columns: 4, rows: 8)
                }
                Text(content.title)
                    .font(PDS.Typography.rowTitle)
                    .kerning(SetupCardMetrics.titleKerning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail = content.detail {
                // W2A: the trust variant was three lines ending on the single word "approve."
                Text(detail)
                    .font(PDS.Typography.body)
                    .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                    // PB11: 2pt on every line of popover prose that is allowed to wrap.
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, SetupCardMetrics.leadGap)
            }
            if let token = content.token {
                tokenBox(token, dark: dark)
                    .padding(.top, SetupCardMetrics.siblingGap)
            }
            // B3A/P4C/B3: thin chips, leading-aligned at the card's foot, no icon inside.
            // KTD12 (2026-09-19 sign-in plan) reverses B3A's placement note — Check Now is
            // not what a waiting state is about, because nothing the user could force is
            // outstanding while the official CLI still owns the window.
            // B3X: a guided setup card lays its prose out at its own leading edge, so its
            // chip labels start there too.
            if !content.actions.isEmpty {
                CardActionRow(labelInset: 0) {
                    ForEach(content.actions) { action in
                        Button(action.label) { perform(action) }
                            .buttonStyle(SetupChipButtonStyle(size: .small))
                    }
                }
            }
            if content.showsManualCommand {
                ClaudeManualCommandDisclosure()
                    .padding(.top, SetupCardMetrics.siblingGap)
            }
        }
    }

    private func tokenBox(_ token: SetupWaitingToken, dark: Bool) -> some View {
        HStack(spacing: PDS.Space.s) {
            // A command is typed, not picked, so it takes neither the checkmark nor the
            // proportional face the approval option carries.
            if !token.isCommand {
                Image(systemName: "checkmark")
                    .font(PDS.Typography.secondary)
                    .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
            }
            Text(token.text)
                .font(token.isCommand
                      ? .system(size: SetupCardMetrics.bodySize, weight: .semibold, design: .monospaced)
                      : .system(size: SetupCardMetrics.bodySize, weight: .semibold))
                .textSelection(.enabled)
        }
        .padding(.vertical, PDS.Space.xs)
        .padding(.leading, PDS.Space.s).padding(.trailing, PDS.Space.m)
        .background(ClaudeSetupStyle.stepBackground(dark: dark), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ClaudeSetupStyle.stepBorder(dark: dark), lineWidth: 1))
    }
}

/// "Rather run it yourself?" — the manual command, demoted behind a disclosure so the
/// shell never dominates the first-run card. Shown tilde-abbreviated, wraps fully.
struct ClaudeManualCommandDisclosure: View {
    var account: ProviderAccount = .builtIn(for: .claude)

    @State private var open = false
    /// KTD5: the disclosure appears only once discovery produced a validated absolute
    /// executable — there is no command to show or copy without one.
    @State private var resolvedCommand: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .task {
                resolvedCommand = await ClaudeSetupSession.resolvedCommand(for: account)
            }
    }

    @ViewBuilder private var content: some View {
        if let resolvedCommand {
            disclosure(for: resolvedCommand)
        }
    }

    private func disclosure(for command: String) -> some View {
        let dark = scheme == .dark
        // R2M7/S2A: one toggle, two kinds of motion, so it needs two resolved scopes rather
        // than the `reduceMotion ? nil : token` this used to carry — `nil` kills the fade as
        // well as the travel, and S2A says a crossfade keeps its timing under Reduce Motion.
        // The revealed well is the crossfade; the chevron's rotation is movement and takes
        // its own scope below so it snaps.
        let movement = PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion)
        return VStack(alignment: .leading, spacing: PDS.Space.s) {
            Button {
                open.toggle()
            } label: {
                HStack(spacing: PDS.Space.xs) {
                    Image(systemName: "chevron.right")
                        .font(PDS.Typography.smallControl)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .animation(movement, value: open)
                    Text("Rather run it yourself?")
                        .font(PDS.Typography.secondary)
                }
                .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
            }
            .buttonStyle(HoverButtonStyle(horizontalPadding: 5, verticalPadding: 3))
            .accessibilityLabel(open ? "Hide manual Claude login command" : "Show manual Claude login command")
            if open {
                HStack(alignment: .top, spacing: PDS.Space.s) {
                    Text(ClaudeSetupSession.displayForm(of: command))
                        .font(PDS.Typography.code)
                        .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    CopyFeedbackButton(
                        copy: { ClaudeSetupSession.copy(command, for: account) },
                        label: "Copy Claude login command"
                    )
                }
                .padding(.horizontal, PDS.Space.s).padding(.vertical, PDS.Space.s)
                .background(ClaudeSetupStyle.codeBackground(dark: dark), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .transition(PacemarkMotion.fade(PacemarkMotion.settle, reduceMotion: reduceMotion))
            }
        }
        // RM1: `.movement`, so under Reduce Motion the disclosure's height snaps and only the
        // well's fade (on its transition) keeps its timing.
        .animation(movement, value: open)
    }
}

/// Full-width clay gradient primary — the card's one unmistakable action. Hover brightens,
/// press settles on PB12's shared `pressScale`; both input-driven (no idle motion).
struct ClaudePrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, dark: scheme == .dark)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        let dark: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            // S3A: hover in fast, out slow; press lands inside 100ms and returns on settle.
            let hoverAnimation = hovering ? PacemarkMotion.hoverIn : PacemarkMotion.hoverOut
            let pressAnimation = configuration.isPressed ? PacemarkMotion.pressDown : PacemarkMotion.settle
            configuration.label
                .font(PDS.Typography.rowTitle)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, PDS.Space.s)
                .background(
                    shape.fill(LinearGradient(
                        colors: [ClaudeSetupStyle.buttonTop(dark: dark), ClaudeSetupStyle.buttonBottom(dark: dark)],
                        startPoint: .top, endPoint: .bottom))
                )
                .overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 1).blendMode(.plusLighter).opacity(0.6))
                .shadow(color: .black.opacity(0.20), radius: 1, y: 1)
                .brightness(configuration.isPressed ? -0.03 : (hovering ? 0.04 : 0))
                // S2A: brightness is a colour change and keeps its timing under Reduce Motion;
                // the press scale below is movement, so it carries its own modifier.
                .animation(PacemarkMotion.resolved(hoverAnimation, .crossfade, reduceMotion: reduceMotion),
                           value: hovering)
                .animation(PacemarkMotion.resolved(pressAnimation, .crossfade, reduceMotion: reduceMotion),
                           value: configuration.isPressed)
                // PB12: one press scale across all four button styles.
                .scaleEffect(configuration.isPressed ? PacemarkMotion.pressScale : 1)
                .animation(PacemarkMotion.resolved(pressAnimation, .movement, reduceMotion: reduceMotion),
                           value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// B3A (Sep 2026): the one secondary button for every text-labelled action inside a card or
/// tile. The bare `HoverButtonStyle` is reserved for glyph controls. Two sizes so the same
/// chip fits a card foot (regular) and an account row (small).
///
/// **PA11b (Kyle, Sep 2026) supersedes B3H.** B3H had made the popover's chrome hover-only
/// — "only have the button chrome show up on hover (like Refresh and Quit)" — and shipping
/// it showed the cost: at rest, "Install Claude Code" and "Check Again" read as wrapped
/// prose, and the audit caught a half-visible one bisected by the 640pt scroll cap with
/// every signal that it was a control removed. Kyle's call on review: "we do need the
/// resting container for all our buttons." That also lines up with the macOS HIG — push
/// buttons carry a visible border, every custom button needs a press state, and borderless
/// buttons belong in toolbars and status bars, which is exactly where the glyph-only
/// controls (Refresh, `+`, `…`, copy, trash, reset) still live on `HoverButtonStyle`.
///
/// So there is one chrome now: a resting container everywhere, hover lifts the fill one
/// step, pressed goes one step further plus `PacemarkMotion.pressScale`. `Chrome` survives
/// as a single case because call sites that spell out `chrome: .resting` are stating the
/// decision, and because dropping the parameter would churn files this change does not own.
struct SetupChipButtonStyle: ButtonStyle {
    enum Size {
        case regular
        case small

        // CMM1 (Kyle, 2026-09-09): squarer and tighter, after the CleanMyMac popover buttons
        // he sent — the reference sits its 15pt label in a 23pt chip with ≈9.5pt side padding
        // and a radius just over a quarter of the height. Ours keep their heights and take
        // the same proportions: radius ≈ 0.27 × height, 10/8pt sides.
        var horizontalPadding: CGFloat { self == .regular ? 10 : PDS.SetupChip.smallHorizontalPadding }
        var verticalPadding: CGFloat { self == .regular ? 6 : PDS.SetupChip.smallVerticalPadding }
        var cornerRadius: CGFloat { self == .regular ? 7 : 6 }
    }

    /// PA11b: B3H's `.hover` case is gone with the behaviour it named.
    enum Chrome {
        case resting
    }

    var size: Size = .regular
    var chrome: Chrome = .resting

    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, size: size, chrome: chrome, dark: scheme == .dark)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        let size: Size
        let chrome: Chrome
        let dark: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.insidePDSCard) private var insideCard
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
            // M11A: the "Check Now" chip takes the same S3A pair as the popover's quiet buttons.
            let hoverAnimation = hovering ? PacemarkMotion.hoverIn : PacemarkMotion.hoverOut
            let pressAnimation = configuration.isPressed ? PacemarkMotion.pressDown : PacemarkMotion.settle
            configuration.label
                .font(PDS.SetupChip.font)
                // R2C18: was a byte-copy of the shared light neutral beside an unrelated
                // `Color(white: 0.85)`; both steps now read `setupChipInk`.
                .foregroundStyle(labelInk)
                .padding(.horizontal, size.horizontalPadding)
                .padding(.vertical, size.verticalPadding)
                .background {
                    // CMM1 → CMM3 (Kyle, 2026-09-09): "a bit too bright now … more
                    // restrained in a James McDonald way." Four quiet layers instead of one
                    // loud rim: a low-alpha fill, a 1pt *inset* highlight along the top edge
                    // (the light catching the lip), a faint ring for the edge, and a 1pt
                    // shadow underneath so the chip sits *on* the card rather than being
                    // outlined on it. Each layer is near-invisible alone; together they read
                    // as a physical control.
                    if !usesDisabledContrastStyle {
                        shape
                            .fill(fillColor)
                            .overlay {
                                shape
                                    .inset(by: 1)
                                    .strokeBorder(topHighlight, lineWidth: 1)
                                    // Fade the lip out down the sides rather than cutting it —
                                    // a hard mask leaves a ledge where the highlight stops.
                                    .mask {
                                        LinearGradient(
                                            colors: [.white, .clear],
                                            startPoint: .top,
                                            endPoint: .init(x: 0.5, y: 0.55)
                                        )
                                    }
                            }
                            .overlay(shape.strokeBorder(ringColor, lineWidth: 1))
                            .shadow(color: shadowColor, radius: 0.5, y: 1)
                    }
                }
                // S2A: the fill is a colour change and survives Reduce Motion; the press scale
                // below is the only movement here, so it resolves separately.
                .animation(PacemarkMotion.resolved(hoverAnimation, .crossfade, reduceMotion: reduceMotion),
                           value: hovering)
                .animation(PacemarkMotion.resolved(pressAnimation, .crossfade, reduceMotion: reduceMotion),
                           value: configuration.isPressed)
                // B3H follow-up: preserve the 40pt interaction floor by expanding hit testing
                // without wrapping the rendered label in opposing paddings. That layout pair
                // was the only label-local transform after inverted text appeared on reopen.
                .contentShape(Rectangle().inset(by: insideCard ? 0 : -PDS.Space.s))
                // PB12: the same `pressScale` every other button style uses. This was 0.98,
                // which on an 11.5pt chip was close enough to nothing that the press barely
                // registered next to a `HoverButtonStyle` glyph at 0.96.
                .scaleEffect(configuration.isPressed ? PacemarkMotion.pressScale : 1)
                .animation(PacemarkMotion.resolved(pressAnimation, .movement, reduceMotion: reduceMotion),
                           value: configuration.isPressed)
                .onHover { hovering = $0 }
        }

        private var usesDisabledContrastStyle: Bool { !isEnabled && contrast == .increased }

        private var labelInk: Color {
            if isEnabled { return ProviderStyle.setupChipInk(dark: dark) }
            // Keep disabled labels legible without the visual weight of an actionable chip.
            return usesDisabledContrastStyle ? PDS.Ink.disabledText.opacity(0.85) : PDS.Ink.disabledText
        }

        /// PA11b: one three-step ladder — rest, hover one step up, pressed one step further.
        ///
        /// Light goes **subtractive**. B3H's light fills were white-on-white (ΔL 0.012 over a
        /// Settings tile), so the resting container the chrome exists to guarantee did not
        /// render at all; black-alpha over the tile is the mirror of the dark branch's
        /// white-alpha and reads at every step. The drop shadow went with it — a recessed
        /// fill lit from above is a contradiction, and the 1pt border already carries the
        /// edge.
        private var fillColor: Color {
            let step = configuration.isPressed ? 2 : (hovering ? 1 : 0)
            return dark
                ? Color.white.opacity(Self.darkFillSteps[step])
                : Color.black.opacity(Self.lightFillSteps[step])
        }

        // CMM3: quiet steps — rest barely lifts off the card; hover and press add one step
        // each so the ladder still reads in motion.
        private static let darkFillSteps: [Double] = [0.07, 0.11, 0.15]
        private static let lightFillSteps: [Double] = [0.04, 0.07, 0.10]

        /// CMM3: the inset top lip. Dark catches white light; light catches a whiter white
        /// on the near-white tile, which is what makes a light chip look raised at all.
        private var topHighlight: Color {
            dark ? Color.white.opacity(0.12) : Color.white.opacity(0.70)
        }

        /// CMM3: the edge ring, a hair above the fill so the box still has a boundary.
        private var ringColor: Color {
            dark ? Color.white.opacity(0.08) : Color.black.opacity(0.09)
        }

        /// CMM3: one point of shadow, just enough to seat the chip.
        private var shadowColor: Color {
            dark ? Color.black.opacity(0.35) : Color.black.opacity(0.08)
        }
    }
}
