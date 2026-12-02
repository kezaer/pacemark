#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct LedgerAccountRow: View {
    let entry: ProviderAccountEntry
    let identity: DesktopAccountIdentity
    let presentation: LedgerAccountPresentation
    let identityFit: LedgerBankedColumnLayout.Presentation
    let bankedColumn: LedgerBankedColumnLayout.Column?
    let bankedCount: Int?
    let percentageMode: UsagePercentageMode
    let now: Date
    let actions: LedgerAccountActions?
    var pollInterval = LaneSchedule.chosenInterval(minutes: Preferences.defaultIntervalMinutes)
    @Binding var connected: Bool
    /// R6: this row's recent-rate hints by window id, from its own history.
    var recentRateHints: [String: String] = [:]
    var resetStatus: UsageStore.ManualResetStatus?
    var resetFeedback: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.paceColors) private var paceColors
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accountTitleInk) private var titleInk
    @Environment(\.loadingDate) private var pinnedDate
    @State private var hovering = false
    @State private var resetConfirmation: UsageStore.ManualResetOffer?

    private var account: ProviderAccount { entry.account }
    private var snapshot: UsageSnapshot { entry.snapshot }
    private var recipe: LedgerRowRecipe { presentation.recipe }
    private var plan: String? { PlanLabelPresentation.displayName(snapshot.planLabel, provider: account.providerID) }
    private var nameInset: CGFloat { LedgerMetrics.nameInset(for: account.providerID) }
    /// A transiently stale account keeps its last reading, dimmed, with the reading's age.
    /// Its name keeps full ink so every account name reads at one weight.
    private var showsStaleAge: Bool { Self.showsStaleAge(entry) }

    static func showsStaleAge(_ entry: ProviderAccountEntry) -> Bool {
        !entry.isRemembered && providerCardHasTransientStaleState(entry.snapshot)
    }

    /// Only a remembered row's name dims. A transiently stale name keeps full ink with or
    /// without a reading, and a recovery message keeps it readable beside the status.
    static func dimsName(_ entry: ProviderAccountEntry, presentation: LedgerAccountPresentation) -> Bool {
        presentation.recipe.isDimmed && presentation.recovery.message == nil && !showsStaleAge(entry)
    }

    /// When the shown reading was taken, if the reset column should show its age.
    static func readAt(_ window: LedgerRowRecipe.Window, entry: ProviderAccountEntry) -> Date? {
        guard !entry.isRemembered, window.value.displayedPercentage != nil,
              showsStaleAge(entry) || entry.snapshot.freshness.needsSignIn else { return nil }
        return window.value.window.observedAt ?? entry.snapshot.capturedAt
    }

    /// The rule's leading edge, on the pixel grid SwiftUI rasterizes the name on, so
    /// rounding the stroke's own edge doesn't displace its centre.
    private var limitRuleLeading: CGFloat {
        let textOrigin = (nameInset * displayScale).rounded() / displayScale
        let leading = textOrigin + LedgerMetrics.limitRuleGlyphCenter - LedgerMetrics.limitRuleWidth / 2
        return (leading * displayScale).rounded() / displayScale
    }

    private var limitLabelLeading: CGFloat {
        max(LedgerMetrics.limitLabelInset, limitRuleLeading + LedgerMetrics.limitRuleWidth + PDS.Space.s)
    }

    private var staleTip: String? {
        guard !entry.isRemembered,
              let reason = snapshot.staleReadingFailure(at: now, pollInterval: pollInterval) else { return nil }
        return "Stale reading\n\(reason.message)"
    }

    private var pinsCreditTip: Bool {
        account.isBuiltIn && account.providerID == .codex && ProcessInfo.processInfo.arguments.contains("--qa-bank-tip")
    }

    var body: some View {
        let _ = BenchCounters.hit("LedgerAccountRow")
        VStack(spacing: LedgerMetrics.detailGap) {
            HStack(spacing: LedgerMetrics.rowGap) {
                if let message = presentation.nameLineMessage {
                    identityColumn(dimmed: Self.dimsName(entry, presentation: presentation),
                                   showsStatus: true, count: entry.isRemembered ? bankedCount : nil)
                    recoveryLine(message)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    identityColumn(dimmed: Self.dimsName(entry, presentation: presentation),
                                   showsStatus: false, count: bankedCount)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    readingColumn {
                        if let window = presentation.inlineWindow {
                            inlineQuota(window)
                        } else if let message = presentation.hiddenWindowsMessage {
                            statusText(Text(message), spoken: message)
                                .frame(width: LedgerMetrics.readingWidth)
                        }
                    }
                    .layoutPriority(1)
                }
            }
            .frame(height: LedgerMetrics.accountContentHeight)
            ForEach(presentation.detailWindows, id: \.value.window.kind) { window in
                detailRow(window)
            }
            if let message = presentation.helpLineMessage {
                helpLine { recoveryLine(message, beneathName: true) }
            }
            if let resetFeedback {
                helpLine { PDSHelpText(resetFeedback).lineLimit(1).accessibilityIdentifier("ledger.resetError") }
            }
        }
        .overlay(alignment: .topLeading) {
            if let span = presentation.limitRuleSpan { limitRule(span) }
        }
        .contentShape(Rectangle())
        .background(.primary.opacity(hovering ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 5))
        .onHover { entered in
            withAnimation(PacemarkMotion.resolved(
                entered ? PacemarkMotion.rowHoverIn : PacemarkMotion.rowHoverOut, .crossfade,
                reduceMotion: reduceMotion
            )) { hovering = entered }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(identity.title) account")
        .accessibilityHint(recipe.accessibilityHint ?? "")
        .contextMenu {
            if entry.kind.offersRetry, let actions {
                if actions.canMakeMain(account.key) {
                    Button("Make Main") { actions.makeMain(account.key) }
                }
                Button("Refresh This Account") { actions.retry(account.key) }
            }
            if let actions { Button("Settings…", action: actions.settings) }
        }
        .onChange(of: SetupSessions.state(for: account), initial: true) {
            guard actions != nil, !entry.isRemembered else { return }
            SetupSessions.announceFailureIfNeeded(for: account)
            guard let claim = SetupSessions.claimConnectedPayoff(for: account) else { return }
            connected = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                withAnimation(PacemarkMotion.resolved(PacemarkMotion.settle, .crossfade, reduceMotion: reduceMotion)) {
                    connected = false
                }
                SetupSessions.settle(for: account, connectedPayoffClaim: claim)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let window = presentation.inlineWindow, window.passedReset == nil {
                resetCell(window)
                    .frame(height: LedgerMetrics.accountContentHeight)
                    .accessibilityHidden(true)
            }
        }
    }

    func inlineQuota(_ window: LedgerRowRecipe.Window) -> some View {
        quotaReading(window, showsInlineReset: false)
            .accessibilityIdentifier("ledger.account.inlineReading")
    }

    /// Groups a multi-limit account's rows. Decorative: hidden from VoiceOver, which reads
    /// the name and then each limit in order.
    private func limitRule(_ span: ClosedRange<CGFloat>) -> some View {
        let width = LedgerMetrics.limitRuleWidth
        return RoundedRectangle(cornerRadius: width / 2)
            .fill(PDS.Ink.separator.opacity(LedgerMetrics.limitRuleOpacity))
            .frame(width: width, height: span.upperBound - span.lowerBound)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Limit group rule")
            .accessibilityIdentifier("ledger.account.limitRule")
            .accessibilityHidden(!CommandLine.arguments.contains("--qa-display"))
            .offset(x: limitRuleLeading, y: span.lowerBound)
    }

    private func helpLine<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.leading, nameInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: LedgerMetrics.detailRowHeight)
    }

    private func recoveryLine(_ message: String, beneathName: Bool = false) -> some View {
        let recovery = presentation.recovery
        return HStack(spacing: PDS.Space.xs) {
            if beneathName, recovery.waitingStart == nil {
                PDSHelpText(message)
                    .lineLimit(1)
                    .accessibilityLabel(Countdown.spokenAge(message))
                    .accessibilityIdentifier("ledger.account.helpLine")
                    .ledgerHoverTip(recovery.fullMessage ?? recovery.message ?? message)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                status(message, waitingStart: recovery.waitingStart,
                       wraps: !beneathName && (snapshot.freshness.needsSignIn
                           || SetupSessions.state(for: account) == .failed(.antigravityManagedHomeUnavailable)))
                    .ledgerHoverTip(recovery.fullMessage)
            }
            recoveryActions(recovery)
        }
    }

    private func identityColumn(dimmed: Bool, showsStatus: Bool, count: Int?) -> some View {
        let alignsRememberedStatus = showsStatus && entry.isRemembered
        let chipWidth = count.map(LedgerSectionView.bankedWidth)
        let column = chipWidth != nil || alignsRememberedStatus ? bankedColumn : nil
        let chipPaceSpacing = chipWidth == nil ? 0 : LedgerMetrics.bankedChipPaceGap - LedgerMetrics.rowGap
        let identityWidth = column.map { column in
            chipWidth.map { column.identityWidth(chipWidth: $0) } ?? column.rememberedIdentityWidth
        }
        return HStack(spacing: LedgerMetrics.rowGap) {
            accountName(dimmed: dimmed)
                .ledgerHoverTip(staleTip)
                .frame(maxWidth: showsStatus && column == nil ? LedgerMetrics.statusIdentityWidth : .infinity, alignment: .leading)
                .frame(width: identityWidth, alignment: .leading)
            if let count {
                bankedChip(count)
                    .frame(width: chipWidth, alignment: .trailing)
            }
        }
        .padding(.trailing, chipPaceSpacing)
    }

    private func accountName(dimmed: Bool) -> some View {
        nameLine(dimmed: dimmed, fit: identityFit)
            .padding(.leading, nameInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func nameLine(dimmed: Bool, fit: LedgerBankedColumnLayout.Presentation) -> some View {
        return HStack(spacing: LedgerMetrics.nameGap) {
            Text(identity.title)
                .font(PopoverLedgerType.name).kerning(PopoverLedgerType.nameKerning)
                .foregroundStyle(nameInk(dimmed: dimmed))
                .truncationMode(fit.truncationMode(isEmailTitle: identity.isEmailTitle, hasBankedChip: bankedCount != nil))
                .lineLimit(1)
                .minimumScaleFactor(snapshot.freshness.signInOutcome != nil && !identity.isEmailTitle ? 0.9 : 1)
                .layoutPriority(identity.isEmailTitle ? 0 : 1)
            if let badge = fit.badge {
                LedgerChip(text: badge.title, icon: badge.icon, outlined: badge.isConnected)
                    .fixedSize().layoutPriority(3)
            }
            if fit.showsPlan, let plan {
                LedgerChip(text: plan).fixedSize().layoutPriority(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func nameInk(dimmed: Bool) -> Color {
        if dimmed { return PDS.Ink.inkTertiary }
        if titleInk == .brand {
            return ProviderStyle.accountTitleInk(for: account.providerID, ink: titleInk, scheme: scheme)
        }
        return .primary
    }

    @ViewBuilder private func status(_ message: String, waitingStart: Date?, wraps: Bool) -> some View {
        if let start = waitingStart {
            TimelineView(.periodic(from: start, by: 1)) { tick in
                let elapsed = max(0, (pinnedDate ?? tick.date).timeIntervalSince(start))
                // Only the clock run takes tabular figures; the sentence stays proportional.
                let clock = Text(LedgerStatusClock.text(elapsed)).font(PopoverLedgerType.status)
                statusText(Text("\(message) · \(clock)"),
                           spoken: "\(message), \(PopoverSetupStatusText.spokenClock(elapsed))")
            }
        } else {
            statusText(Text(message), spoken: Countdown.spokenAge(message), wraps: wraps)
        }
    }

    private func statusText(_ text: Text, spoken: String, wraps: Bool = false) -> some View {
        text
            .font(PopoverLedgerType.sentence)
            .foregroundStyle(PDS.Ink.inkTertiary)
            .lineLimit(wraps ? 2 : 1)
            .minimumScaleFactor(0.82)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(spoken)
    }

    private func recoveryActions(_ recovery: Recovery) -> some View {
        HStack(spacing: PDS.Space.xs) {
            if let first = recovery.chips.first {
                Button(actionLabel(first)) { perform(first) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .accessibilityLabel(first.label)
                    .pdsHoverTip(first.label)
            }
            if recovery.canContinue {
                Button("Continue Setup") { SetupSessions.continueSetup(for: account) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
            }
            if recovery.canOpenTerminal {
                Button("Open Terminal") { _ = SetupSessions.showTerminal(for: account) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
            }
            if recovery.chips.count > 1 {
                Menu {
                    ForEach(recovery.chips.dropFirst()) { chip in
                        Button(chip.label) { perform(chip) }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 18, height: 20)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More actions for \(identity.title)")
            }
            if recovery.canStop { StopWaitingButton(account: account, style: .glyph) }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func actionLabel(_ chip: SetupRowChip) -> String {
        switch chip {
        case .recovery(.openClaudeWorkspace, _), .recovery(.openCursorWorkspace, _): "Open Workspace"
        case .recovery(.showPrivacyGuidance, _): "Privacy Help"
        default: chip.label
        }
    }

    private func detailRow(_ window: LedgerRowRecipe.Window) -> some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            Text(window.detailLabel)
                .font(PopoverLedgerType.sentence)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ledger.account.detailLabel")
            readingColumn { quotaReading(window) }
        }
        .padding(.leading, limitLabelLeading)
        .frame(height: LedgerMetrics.detailRowHeight)
    }

    @ViewBuilder private func quotaReading(
        _ window: LedgerRowRecipe.Window, showsInlineReset: Bool = true
    ) -> some View {
        if let passedReset = window.passedReset {
            Text(passedReset)
                .font(PopoverLedgerType.sentence)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .lineLimit(1)
        } else {
            reading(window, showsInlineReset: showsInlineReset)
        }
    }

    @ViewBuilder private func bankedChip(_ count: Int) -> some View {
        let tip = BankedCreditDetails.tip(count: count, details: snapshot.bankedCreditDetails, now: now)
        let isUsing = resetStatus == .using
        let chip = LedgerChip(text: LedgerSectionView.bankedLabel(count), icon: "arrow.counterclockwise",
                              outlined: true, compact: true, isLoading: isUsing).fixedSize()
        if let resetStatus, let actions, !entry.isRemembered {
            let offer: UsageStore.ManualResetOffer? = if case .available(let offer) = resetStatus { offer } else { nil }
            let help = switch resetStatus {
            case .available: tip
            case .using: "Using a reset…"
            case .updating: "Updating usage…"
            case .automatic: "Pacemark is using a reset"
            }
            Button { resetConfirmation = offer } label: { chip }
                .buttonStyle(LedgerResetChipStyle())
                .disabled(offer == nil)
                .accessibilityLabel(offer == nil ? "Banked resets, \(count)." : "Use a reset, \(count) left")
                .accessibilityValue(offer == nil ? help : "")
                .accessibilityIdentifier("ledger.bankedResets")
                .pdsHoverTip(help, pinned: pinsCreditTip)
                .popover(isPresented: Binding(
                    get: { resetConfirmation != nil },
                    set: { if !$0 { resetConfirmation = nil } }
                ), attachmentAnchor: .point(.bottom), arrowEdge: .top) {
                    if let confirmation = resetConfirmation {
                        LedgerResetConfirmation(
                            accountName: LedgerResetConfirmation.accountName(for: account, title: identity.title),
                            cancel: { resetConfirmation = nil }
                        ) {
                            resetConfirmation = nil
                            Task { await actions.useReset(confirmation) }
                        }
                    }
                }
        } else {
            chip.accessibilityElement(children: .combine)
                .accessibilityIdentifier("ledger.bankedResets")
                .pdsHoverTip(tip, pinned: pinsCreditTip)
        }
    }

    private func readingColumn<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            Color.clear.frame(width: LedgerMetrics.readingWidth, height: 1)
        }
        .frame(height: LedgerMetrics.accountContentHeight)
        .overlay(alignment: .trailing, content: content)
    }

    private func reading(_ window: LedgerRowRecipe.Window, showsInlineReset: Bool) -> some View {
        let muted = recipe.dimsReading(window)
        let percentage = window.value.displayedPercentage
        let tier = window.pace?.tier
        let amount = percentage.map { "\($0) percent \(percentageMode == .used ? "used" : "left")" } ?? "no reading"
        // R6 / R11: the one recent-rate hint, hover tip and VoiceOver first; never on a rolling window.
        let liveWindow = window.value.window
        let rateHint = muted || liveWindow.behavior == .rolling ? nil : recentRateHints[liveWindow.kind.persistentID]
        let spokenReading = [
            window.spokenLabel, amount, tier?.label.lowercased(),
            staleAge(window) ?? window.countdown.map(Countdown.spokenReset) ?? "reset time unavailable",
            window.bankedResets.map { BankedCreditDetails.tip(count: $0, details: snapshot.bankedCreditDetails, now: now) },
            rateHint
        ].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: LedgerMetrics.rowGap) {
            HStack(spacing: LedgerMetrics.rowGap) {
                paceBar(window, dimmed: muted)
                Group {
                    if let percentage {
                        Text("\(percentage)%")
                            .font(PopoverLedgerType.value)
                            .foregroundStyle(muted ? PDS.Ink.disabledText :
                                LedgerInk.usage(window.pace, fallback: UsageMeterReading(window: window.value.window).severity,
                                                scheme: scheme, paceColors: paceColors))
                            .contentTransition(PacemarkMotion.numericText(value: Double(percentage), reduceMotion: reduceMotion))
                            .animation(PacemarkMotion.resolved(PacemarkMotion.valueSpring, .movement, reduceMotion: reduceMotion),
                                       value: percentage)
                    } else {
                        Color.clear.frame(height: .zero)
                    }
                }
                .frame(width: LedgerMetrics.percentageWidth, alignment: .trailing)
            }
            .ledgerHoverTip(window.rollingTip ?? rateHint)
            if showsInlineReset {
                resetCell(window)
            } else {
                Color.clear.frame(width: LedgerMetrics.resetWidth, height: .zero)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenReading)
    }

    private func readAt(_ window: LedgerRowRecipe.Window) -> Date? { Self.readAt(window, entry: entry) }

    private func staleAge(_ window: LedgerRowRecipe.Window) -> String? {
        Countdown.lastReadLabel(capturedAt: readAt(window), now: now).map { Countdown.spokenAge($0.lowercased()) }
    }

    /// A stale reading shows its age in place of the reset countdown it can no longer vouch for.
    @ViewBuilder
    private func resetCell(_ window: LedgerRowRecipe.Window) -> some View {
        let age = Countdown.readAgeLabel(capturedAt: readAt(window), now: now)
        Group {
            if let label = age ?? window.countdown {
                let text = Text(label == "resets now" ? "now" : label)
                    .font(PopoverLedgerType.countdown).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(recipe.dimsReading(window) ? PDS.Ink.disabledText : PDS.Ink.inkTertiary)
                if age != nil {
                    text.ledgerHoverTip(staleTip)
                } else if recipe.needsSignIn {
                    text
                } else {
                    text.ledgerResetHelp(deadline: window.resetDeadline, window: window.value.window, now: now)
                }
            } else {
                Color.clear.frame(height: .zero)
            }
        }
        .frame(width: LedgerMetrics.resetWidth, alignment: .trailing)
    }

    private func paceBar(_ window: LedgerRowRecipe.Window, dimmed: Bool) -> some View {
        let remaining = window.value.displayedPercentage == nil ? 0 : window.value.window.percentRemaining / 100
        let severity = UsageMeterReading(window: window.value.window).severity ?? .healthy
        return LedgerPaceBar(remaining: remaining, pace: window.pace, severity: severity,
                             dimmed: dimmed, mode: window.value.displayedPercentage == nil ? .remaining : percentageMode)
    }

    struct Recovery {
        var message: String? = nil
        /// The complete status when `message` is its short row form ("Update needed").
        var fullMessage: String? = nil
        var chips: [SetupRowChip] = []
        var waitingStart: Date? = nil
        var canContinue = false
        var canOpenTerminal = false
        var canStop = false
        var isSignInPrompt = false
    }

    static func recovery(for entry: ProviderAccountEntry, capabilityMessage: String?) -> Recovery {
        guard !entry.isRemembered else { return Recovery() }
        let account = entry.account
        let snapshot = entry.snapshot
        let state = SetupSessions.state(for: account)
        if let refusal = setupHandoffRefusalMessage(for: state) {
            return Recovery(message: refusal, canStop: setupSessionOffersStopWaiting(for: account))
        }
        if case .blockedByProviderLogin = state {
            return Recovery(message: "Another \(account.providerID.displayName) sign-in is open",
                            canContinue: true)
        }
        if let phase = SetupSessions.waitingPhase(for: account) {
            let isOpen = SetupSessions.hasActiveHandoff(for: account)
            return Recovery(
                message: isOpen ? "Waiting in Terminal" : phase.copy.title,
                waitingStart: isOpen ? SetupSessions.waitingStart(for: account) : nil,
                canOpenTerminal: isOpen, canStop: setupSessionOffersStopWaiting(for: account)
            )
        }
        let failure = SetupSessions.failureMessage(for: account)
        if failure == nil, snapshot.freshness == .pending, let capabilityMessage {
            return Recovery(message: capabilityMessage)
        }
        let plan = snapshot.planStatusRecovery
        let reason: FailureReason? = if case .stale(let reason) = snapshot.freshness,
            reason.isPermanent || reason.providerSetupOutcome == .opencodeFormatChanged
                || (reason.providerSetupOutcome != nil && snapshot.windows.isEmpty) { reason } else { nil }
        let outcome = reason.flatMap { presentedSetupOutcome(for: $0, providerID: account.providerID) }
        let outcomeRecovery = outcome?.recoveryPresentation(for: account)
        guard let fullMessage = failure ?? plan?.status ?? outcomeRecovery?.status ?? reason?.message else { return Recovery() }
        let message: String = if failure == nil, plan?.primaryAction == .seeOpenCodeGoPlans {
            "No Go plan"
        } else if failure == nil, let outcome {
            switch outcome {
            case .claudeTrustRequired, .cursorTrustRequired: "Approve workspace"
            // Short enough to sit beside About OpenCode 2; the tip keeps the version.
            case .opencodeUpdateRequired: "Update needed"
            default: fullMessage
            }
        } else {
            fullMessage
        }
        let capabilityOwnsRecovery = capabilityMessage != nil && failure == nil && plan == nil
            && snapshot.freshness.signInOutcome == nil
        let chips = capabilityOwnsRecovery ? [] : setupRowChips(
            state: state, presentation: plan ?? outcomeRecovery, hasFailureMessage: failure != nil
        )
        return Recovery(message: message, fullMessage: message == fullMessage ? nil : fullMessage, chips: chips,
                        canStop: setupSessionOffersStopWaiting(for: account),
                        isSignInPrompt: failure == nil && plan == nil && snapshot.freshness.needsSignIn)
    }

    private func perform(_ chip: SetupRowChip) {
        performSetupRowChip(chip, for: account) { actions?.retry(account.key) }
    }
}

/// The same window rows feed the view and the fixed-height column planner.
struct LedgerAccountPresentation {
    let recipe: LedgerRowRecipe
    let recovery: LedgerAccountRow.Recovery
    let inlineWindow: LedgerRowRecipe.Window?
    let detailWindows: [LedgerRowRecipe.Window]
    let hidesAllWindows: Bool
    let hiddenWindowIDs: Set<String>
    let bankedCount: Int?

    var showsSignedOutReading: Bool {
        recipe.needsSignIn && shownWindows.contains { $0.value.displayedPercentage != nil }
    }
    var message: String? {
        if showsSignedOutReading && (recovery.isSignInPrompt || recovery.message == nil) {
            return "Signed out · showing last reading"
        }
        return recovery.message ?? recipe.message
    }
    private var putsMessageBelowName: Bool { inlineWindow != nil || hidesAllWindows || showsSignedOutReading }
    var nameLineMessage: String? { putsMessageBelowName ? nil : message }
    var helpLineMessage: String? { putsMessageBelowName ? message : nil }
    var supplementalRowCount: Int { detailWindows.count + (helpLineMessage == nil ? 0 : 1) }
    func displayedBankedCount(isRemembered: Bool) -> Int? {
        message == nil || isRemembered ? bankedCount : nil
    }
    /// Two or more limit rows under the name share a grouping rule.
    var groupsLimits: Bool { detailWindows.count > 1 }
    var limitRuleSpan: ClosedRange<CGFloat>? {
        guard groupsLimits else { return nil }
        let first = LedgerMetrics.accountContentHeight + LedgerMetrics.detailGap + LedgerMetrics.detailRowHeight / 2
        let last = first + CGFloat(detailWindows.count - 1) * (LedgerMetrics.detailGap + LedgerMetrics.detailRowHeight)
        let overhang = LedgerMetrics.limitRuleOverhang
        return (first - overhang)...(last + overhang)
    }
    /// The windows the row draws, on the name line or under it.
    var shownWindows: [LedgerRowRecipe.Window] { (inlineWindow.map { [$0] } ?? []) + detailWindows }
    var hasReading: Bool {
        shownWindows.contains { $0.value.displayedPercentage != nil || $0.countdown != nil }
    }

    var hiddenWindowsMessage: String? {
        guard hidesAllWindows else { return nil }
        return recipe.windows.count == 1 ? "Limit hidden" : "Limits hidden"
    }

    init(recipe: LedgerRowRecipe, hidden: Set<String> = [], recovery: LedgerAccountRow.Recovery = .init()) {
        self.recipe = recipe
        self.recovery = recovery
        hiddenWindowIDs = hidden
        let windows = recipe.windows.filter { !hidden.contains($0.value.window.kind.persistentID) }
        hidesAllWindows = !recipe.windows.isEmpty && windows.isEmpty
        // Credits belong to the account. Keep their chip on the identity line when a
        // visible window can use them, including when the meters are on separate lines.
        bankedCount = windows.compactMap(\.bankedResets).first
        if windows.count == 1 {
            inlineWindow = windows.first
            detailWindows = []
        } else {
            inlineWindow = nil
            detailWindows = windows
        }
    }
}

extension View {
    @ViewBuilder
    func ledgerHoverTip(_ text: String?) -> some View {
        if let text { self.pdsHoverTip(text) } else { self }
    }

    @ViewBuilder
    func ledgerResetHelp(deadline: Date?, window: UsageWindow, now: Date) -> some View {
        if let deadline, let text = Countdown.resetClockText(deadline: deadline, windowName: window.displayLabel ?? window.kind.spokenName, now: now) {
            self.pdsHoverTip(text)
        } else {
            self
        }
    }
}

struct LedgerAccountActions {
    let retry: (AccountKey) -> Void
    let canMakeMain: (AccountKey) -> Bool
    let makeMain: (AccountKey) -> Void
    let settings: () -> Void
    var resetStatus: (AccountKey) -> UsageStore.ManualResetStatus? = { _ in nil }
    var resetFeedback: (AccountKey) -> String? = { _ in nil }
    var useReset: (UsageStore.ManualResetOffer) async -> Void = { _ in }
}

struct LedgerResetConfirmation: View {
    var accountName: String? = nil
    let cancel: () -> Void
    let confirm: () -> Void

    static func accountName(for account: ProviderAccount, title: String) -> String? {
        account.borrowedHome?.source.accountNameIncludingSource(title, folderSourceName: "CLI folder")
    }

    var message: String {
        if let accountName { return "Refill eligible limits for \(accountName) with one banked reset." }
        return "Refill eligible limits with one banked reset."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PDS.Space.s) {
            Text("Use a reset?").font(PDS.Typography.body.weight(.semibold))
            PDSHelpText(message)
            HStack(spacing: PDS.Space.s) {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("ledger.resetCancel")
                Button("Use reset", action: confirm)
                    .accessibilityIdentifier("ledger.resetConfirm")
            }
        }
        .padding(PDS.Space.m)
        .frame(width: PopoverCardMetrics.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            // SwiftUI registers one keyboard shortcut per button. Keep Escape on the same action.
            Button(action: cancel) { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .frame(width: .zero, height: .zero)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger.resetConfirmation")
    }
}

private struct LedgerResetChipStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Capsule())
            .overlay {
                if enabled && (configuration.isPressed || hovering) {
                    Capsule().fill(configuration.isPressed ? PDS.Ink.cardStroke : PDS.Ink.cardFill)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 }
    }
}

enum LedgerStatusClock {
    static func text(_ elapsed: TimeInterval) -> String { PopoverSetupStatusText.clock(elapsed) }
}

enum LedgerInk {
    static func usage(_ pace: MenuBarPace?, fallback: UsageSeverity?, scheme: ColorScheme,
                      paceColors: PaceColors, colorsHealthyValue: Bool = false) -> Color {
        let severity = pace?.tier?.severity ?? fallback
        if severity != .healthy || colorsHealthyValue, let band = pace?.colorBand, let swatch = paceColors[band] {
            return swatch.isLegibleText(dark: scheme == .dark) ? Color(nsColor: swatch.rgb.menuBarColor) : .primary
        }
        return switch severity {
        case .low: PDS.Ink.paceWarning(scheme)
        case .critical: PDS.Ink.paceCritical(scheme)
        case .healthy: colorsHealthyValue ? ProviderStyle.severityColor(for: .healthy, scheme: scheme) : .primary
        case nil: PDS.Ink.inkTertiary
        }
    }
}
