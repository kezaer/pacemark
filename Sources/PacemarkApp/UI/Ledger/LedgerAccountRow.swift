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
    @Binding var connected: Bool
    /// R6: this row's recent-rate hints by window id, from its own history.
    var recentRateHints: [String: String] = [:]
    /// The hover plate marks one account among several (to move or act on). A card's only
    /// account is the card itself, so it gets none; its context menu stays.
    var highlightsOnHover = true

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
    /// Keep names readable beside any status sentence and throughout transient failures.
    static func dimsName(_ presentation: LedgerAccountPresentation) -> Bool {
        presentation.recipe.isDimmed && presentation.message == nil && !presentation.showsStaleBadge
    }

    /// The rule's leading edge, on the pixel grid SwiftUI rasterizes the name on, so
    /// rounding the stroke's own edge doesn't displace its centre.
    private var limitRuleLeading: CGFloat {
        let leading = LedgerMetrics.limitRuleGlyphCenter - LedgerMetrics.limitRuleWidth / 2
        return (leading * displayScale).rounded() / displayScale
    }

    private var limitLabelLeading: CGFloat {
        max(LedgerMetrics.limitLabelInset, limitRuleLeading + LedgerMetrics.limitRuleWidth + PDS.Space.s)
    }

    private var pinsCreditTip: Bool {
        account.isBuiltIn && account.providerID == .codex && ProcessInfo.processInfo.arguments.contains("--qa-bank-tip")
    }

    var body: some View {
        let _ = BenchCounters.hit("LedgerAccountRow")
        LedgerRowLines(frameID: account.key.description, nameLineHeight: presentation.nameLineHeight) {
            HStack(spacing: LedgerMetrics.rowGap) {
                if let message = presentation.nameLineMessage {
                    identityColumn(dimmed: Self.dimsName(presentation),
                                   showsStatus: true, count: entry.isRemembered ? bankedCount : nil)
                    recoveryLine(message)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    identityColumn(dimmed: Self.dimsName(presentation), showsStatus: false, count: bankedCount)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if presentation.putsRecoveryActionsOnNameLine {
                        recoveryActions(presentation.recovery)
                    } else {
                        readingColumn {
                            if let window = presentation.inlineWindow {
                                inlineQuota(window)
                            } else if let message = presentation.hiddenWindowsMessage {
                                statusText(Text(message), spoken: message, part: .hiddenStatus)
                                    .frame(width: LedgerMetrics.readingWidth)
                            }
                        }
                        .layoutPriority(1)
                    }
                }
            }
        } details: {
            ForEach(presentation.detailWindows, id: \.window.value.window.kind) { row in
                detailRow(row)
            }
            if let message = presentation.helpLineMessage {
                helpLine(reportsFrame: true) { recoveryLine(message, beneathName: true) }
            }
            if let resetFeedback = presentation.resetFeedback {
                helpLine {
                    PDSHelpText(resetFeedback).lineLimit(1)
                        .accessibilityIdentifier("ledger.resetError")
                        .ledgerHelpLeadingInk(resetFeedback)
                        .ledgerFrame(.resetFeedback, in: account.key.description)
                }
                .ledgerFrame(.resetLine, in: account.key.description)
            }
        } action: { EmptyView() }
        .overlay(alignment: .topLeading) {
            if let span = presentation.limitRuleSpan { limitRule(span) }
        }
        .contentShape(Rectangle())
        .background(.primary.opacity(hovering && highlightsOnHover ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 5))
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
            if let window = presentation.inlineWindow, !window.reset.isMissed {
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
            .ledgerFrame(.limitRule, in: account.key.description)
            .offset(x: limitRuleLeading, y: span.lowerBound)
    }

    private func helpLine<Content: View>(
        reportsFrame: Bool = false, @ViewBuilder content: () -> Content
    ) -> some View {
        LedgerHelpLine(frameID: reportsFrame ? account.key.description : nil) { content() }
    }

    private func recoveryLine(_ message: String, beneathName: Bool = false) -> some View {
        let recovery = presentation.recovery
        return HStack(spacing: PDS.Space.xs) {
            if beneathName, recovery.waitingStart == nil {
                LedgerHelpLineText(
                    message: message,
                    spoken: Countdown.spokenAge(message),
                    tip: recovery.fullMessage ?? recovery.message ?? message,
                    frameID: account.key.description
                )
            } else {
                status(message, waitingStart: recovery.waitingStart,
                       wraps: !beneathName && presentation.wrapsNameLineMessage)
                    .ledgerHoverTip(recovery.fullMessage)
            }
            if !beneathName || !presentation.putsRecoveryActionsOnNameLine {
                recoveryActions(recovery)
            }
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
                .frame(maxWidth: showsStatus && column == nil ? LedgerMetrics.statusIdentityWidth : .infinity, alignment: .leading)
                .frame(width: identityWidth, alignment: .leading)
            if let count {
                bankedChip(count)
                    .offset(y: LedgerMetrics.nameCapCenterOffset)
                    .frame(width: chipWidth, alignment: .trailing)
            }
        }
        .padding(.trailing, chipPaceSpacing)
    }

    private func accountName(dimmed: Bool) -> some View {
        let healthTip = presentation.showsStaleBadge || presentation.showsSignedOutReading
            ? presentation.recipe.health.retainedReadingTip : nil
        let fullNameTip = [identity.title, healthTip].compactMap { $0 }.joined(separator: "\n")
        return nameLine(dimmed: dimmed, fit: identityFit)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .pdsHoverTip(fullNameTip)
    }

    private func nameLine(dimmed: Bool, fit: LedgerBankedColumnLayout.Presentation) -> some View {
        LedgerIdentityNameLine(
            title: identity.title,
            ink: nameInk(dimmed: dimmed),
            truncationMode: fit.truncationMode(isEmailTitle: identity.isEmailTitle, hasBankedChip: bankedCount != nil),
            minimumScaleFactor: presentation.health.needsSignIn && !identity.isEmailTitle ? 0.9 : 1,
            badge: fit.badge.map { .init(title: $0.title, icon: $0.icon, outlined: $0.isConnected) },
            plan: fit.showsPlan ? plan : nil,
            nameColumnWidth: fit.nameColumnWidth,
            frameID: account.key.description
        )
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
                let label = message.hasSuffix("…") ? String(message.dropLast()) : message
                statusText(Text("\(label) · \(clock)"),
                           spoken: "\(label), \(PopoverSetupStatusText.spokenClock(elapsed))")
            }
        } else {
            statusText(Text(message), spoken: Countdown.spokenAge(message), wraps: wraps)
        }
    }

    @ViewBuilder private func statusText(
        _ text: Text, spoken: String, wraps: Bool = false, part: LedgerFramePart = .status
    ) -> some View {
        let label = text
            .font(PopoverLedgerType.sentence)
            .foregroundStyle(PDS.Ink.inkTertiary)
            .lineLimit(wraps ? 2 : 1)
            .minimumScaleFactor(0.82)
            .accessibilityLabel(spoken)
            .accessibilityIdentifier("ledger.account.status", isEnabled: wraps)
        Group {
            if wraps { label.fixedSize(horizontal: false, vertical: true) }
            else { label }
        }
        .ledgerFrame(part, in: account.key.description)
        // In the two-line setup slot, a shorter message still uses the final baseline.
        .frame(height: wraps ? LedgerMetrics.wrappedStatusHeight : nil, alignment: .bottom)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recoveryActions(_ recovery: Recovery) -> some View {
        HStack(spacing: PDS.Space.xs) {
            if let first = recovery.chips.first {
                Button(actionLabel(first)) { perform(first) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .ledgerDragControl()
                    .accessibilityLabel(first.label)
                    .ledgerFrame(.recoveryChip, in: account.key.description)
                    .pdsHoverTip(first.label)
            }
            if recovery.canContinue {
                Button(SetupSessionCopy.continueSetup) { SetupSessions.continueSetup(for: account) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .ledgerDragControl()
                    .ledgerFrame(.continueSetup, in: account.key.description)
            }
            if recovery.canOpenTerminal {
                Button(SetupSessionCopy.showTerminal) { _ = SetupSessions.showTerminal(for: account) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .ledgerDragControl()
                    .ledgerFrame(.showTerminal, in: account.key.description)
            }
            if recovery.chips.count > 1 {
                PDSOverflowMenu("More actions for \(identity.title)") {
                    ForEach(recovery.chips.dropFirst()) { chip in
                        Button(chip.label) { perform(chip) }
                    }
                }
                .ledgerDragControl()
                .ledgerFrame(.overflow, in: account.key.description)
            }
            if recovery.canStop {
                StopWaitingButton(account: account, style: .glyph, glyphTarget: PDS.Metrics.compactGlyphTarget)
                    .ledgerDragControl()
                    .ledgerFrame(.stopWaiting, in: account.key.description)
            }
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

    private func detailRow(_ row: LedgerAccountPresentation.DetailRow) -> some View {
        let frameID = ledgerWindowFrameID(account.key, row.window.value.window.kind)
        return HStack(spacing: LedgerMetrics.rowGap) {
            Text(row.window.detailLabel)
                .font(PopoverLedgerType.sentence)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .ledgerFrame(.detailLabel, in: account.key.description)
                .ledgerFrame(.windowLabel, in: frameID)
                .frame(width: LedgerMetrics.detailLabelWidth, alignment: .leading)
                .frame(height: CGFloat(row.lines) * LedgerMetrics.statusText.lineHeight, alignment: .bottomLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ledger.account.detailLabel")
            readingColumn { quotaReading(row.window) }
        }
        .padding(.leading, limitLabelLeading)
        .frame(height: row.height)
        .ledgerFrame(.windowBand, in: frameID)
    }

    @ViewBuilder private func quotaReading(
        _ window: LedgerRowRecipe.Window, showsInlineReset: Bool = true
    ) -> some View {
        if window.reset.isMissed, let passedReset = window.reset.text {
            Text(passedReset)
                .accessibilityLabel(window.reset.spoken)
                .ledgerHoverTip(window.reset.help)
                .font(PopoverLedgerType.sentence)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .lineLimit(1)
                .ledgerFrame(.windowReset, in: ledgerWindowFrameID(account.key, window.value.window.kind))
        } else {
            reading(window, showsInlineReset: showsInlineReset)
        }
    }

    @ViewBuilder private func bankedChip(_ count: Int) -> some View {
        let tip = BankedCreditDetails.tip(count: count, details: snapshot.bankedCreditDetails, now: now)
        let isPending = if case .pending? = presentation.resetStatus { true } else { false }
        let chip = LedgerSectionView.bankedChip(count, rotatesIcon: isPending)
        if let resetStatus = presentation.resetStatus, let actions {
            let offer: UsageStore.ManualResetOffer? = if case .available(let offer) = resetStatus { offer } else { nil }
            let help = switch resetStatus {
            case .available: tip
            case .pending: "Using a reset…"
            case .automatic: "Pacemark is using a reset"
            }
            Button { resetConfirmation = offer } label: { chip }
                .buttonStyle(LedgerResetChipStyle())
                .ledgerDragControl()
                .disabled(offer == nil)
                .accessibilityLabel(offer == nil ? "Banked resets, \(count)." : "Use a reset, \(count) left")
                .accessibilityValue(offer == nil ? help : "")
                .accessibilityIdentifier("ledger.bankedResets")
                .ledgerFrame(.resetButton, in: account.key.description)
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
                .ledgerFrame(.bankedChip, in: account.key.description)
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
            window.reset.spoken,
            window.bankedResets.map { BankedCreditDetails.tip(count: $0, details: snapshot.bankedCreditDetails, now: now) },
            rateHint
        ].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: LedgerMetrics.rowGap) {
            HStack(spacing: LedgerMetrics.rowGap) {
                paceBar(window, dimmed: muted)
                    .ledgerFrame(.windowPace, in: ledgerWindowFrameID(account.key, liveWindow.kind))
                Group {
                    if let percentage {
                        Text("\(percentage)%")
                            .font(PopoverLedgerType.value)
                            .foregroundStyle(LedgerInk.reading(window, scheme: scheme, paceColors: paceColors,
                                                               colorsByPace: presentation.colorsByPace(window)))
                            .ledgerFrame(.windowPercentage, in: ledgerWindowFrameID(account.key, liveWindow.kind))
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

    private func resetCell(_ window: LedgerRowRecipe.Window) -> some View {
        LedgerReadingTimeCell(window: window, alignsTrailingInk: true,
                              windowFrameID: ledgerWindowFrameID(account.key, window.value.window.kind))
            .ledgerFrame(.resetRail, in: account.key.description)
    }

    private func paceBar(_ window: LedgerRowRecipe.Window, dimmed: Bool) -> some View {
        let remaining = window.value.displayedPercentage == nil ? 0 : window.value.window.percentRemaining / 100
        let severity = UsageMeterReading(window: window.value.window).severity ?? .healthy
        return LedgerPaceBar(remaining: remaining, pace: window.pace, severity: severity,
                             dimmed: dimmed, mode: window.value.displayedPercentage == nil ? .remaining : percentageMode,
                             colorsByPace: presentation.colorsByPace(window))
            .ledgerFrame(.paceBar, in: account.key.description)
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
        var wrapsStatus = false
    }

    static func recovery(for entry: ProviderAccountEntry, health: AccountHealth, capabilityMessage: String?) -> Recovery {
        let account = entry.account
        let state = SetupSessions.state(for: account)
        let sentence = health.sentence(for: account.providerID)
        let canStop = setupSessionOffersStopWaiting(for: account)
        switch health {
        case .remembered, .live, .pending(.checkingUsage):
            return Recovery()
        case .needsAction(.setupOpen):
            return Recovery(message: sentence, canStop: canStop)
        case .needsAction(.blockedByProviderLogin):
            return Recovery(message: sentence, canContinue: true)
        case .pending(.setup):
            let isOpen = SetupSessions.hasActiveHandoff(for: account)
            return Recovery(
                message: SetupSessions.waitingPhase(for: account)?.copy.title ?? sentence,
                waitingStart: isOpen ? SetupSessions.waitingStart(for: account) : nil,
                canOpenTerminal: isOpen, canStop: canStop
            )
        case .needsAction(.capability):
            return Recovery(message: capabilityMessage ?? sentence)
        case .pending(.removing), .needsAction(.removalFailed):
            return Recovery(message: sentence)
        default:
            break
        }

        // A retryable failure already has its stale badge and reading. On a first
        // failure there is room for an available provider recovery action.
        if health.isTransientlyStale && !entry.snapshot.windows.isEmpty { return Recovery() }
        let reading = health == .needsAction(.setupFailed) ? entry.snapshot.accountHealth : health
        let outcome = reading.recoveryOutcome(for: account.providerID)
        let recovery = reading.planRecovery ?? outcome?.recoveryPresentation
        let failure = SetupSessions.failureMessage(for: account)
        let fullMessage = failure ?? sentence
        let message: String = if failure == nil, health.planRecovery != nil {
            health.shortLabel
        } else if failure == nil {
            switch outcome {
            case .claudeTrustRequired, .cursorTrustRequired: "Approve workspace"
            case .opencodeUpdateRequired: "Update needed"
            default: fullMessage
            }
        } else {
            fullMessage
        }
        let capabilityOwnsRecovery = capabilityMessage != nil && failure == nil
            && health.planRecovery == nil && !health.needsSignIn
        let chips = capabilityOwnsRecovery ? [] : setupRowChips(
            state: state, presentation: recovery, hasFailureMessage: failure != nil
        )
        return Recovery(message: message, fullMessage: message == fullMessage ? nil : fullMessage, chips: chips,
                        canStop: canStop, isSignInPrompt: health.confirmsSignOut,
                        wrapsStatus: outcome == .antigravityT3SignInUnverified)
    }

    private func perform(_ chip: SetupRowChip) {
        performSetupRowChip(chip, for: account) { actions?.retry(account.key) }
    }
}

/// The same window rows feed the view and the fixed-height column planner.
struct LedgerAccountPresentation {
    private static let showsFixtureResetFeedback = Bundle.main.bundleIdentifier == "org.pacemark.qa.fixture"
        && CommandLine.arguments.contains("--qa-reset-feedback")

    struct DetailRow {
        let window: LedgerRowRecipe.Window
        let lines: Int
        var height: CGFloat { max(LedgerMetrics.detailRowHeight, CGFloat(lines) * LedgerMetrics.statusText.lineHeight) }

        init(_ window: LedgerRowRecipe.Window) {
            self.window = window
            // Keep a backing pixel of width in reserve for type and frame rounding.
            lines = LedgerMetrics.statusLineCount(for: window.detailLabel, width: LedgerMetrics.detailLabelWidth - 1)
        }
    }

    let recipe: LedgerRowRecipe
    let recovery: LedgerAccountRow.Recovery
    let inlineWindow: LedgerRowRecipe.Window?
    let detailWindows: [DetailRow]
    let hidesAllWindows: Bool
    let hiddenWindowIDs: Set<String>
    /// Limits the user excluded from pace colors (Settings › Popover › Color by pace).
    let neutralWindowIDs: Set<String>
    let bankedCount: Int?
    private let manualResetStatus: UsageStore.ManualResetStatus?
    private let manualResetFeedback: String?

    let health: AccountHealth
    func colorsByPace(_ window: LedgerRowRecipe.Window) -> Bool {
        !neutralWindowIDs.contains(window.value.window.kind.persistentID)
    }
    var showsStaleBadge: Bool { recipe.health.isTransientlyStale }
    var needsSetupAttention: Bool { health.needsSetupAttention }

    private var hasRetainedReading: Bool { shownWindows.contains(where: \.isRetainedReading) }
    var showsSignedOutReading: Bool { recipe.confirmsSignOut && hasRetainedReading }
    var message: String? {
        if showsSignedOutReading && (recovery.isSignInPrompt || recovery.message == nil) {
            return AccountHealth.signedOutReading
        }
        return recovery.message ?? recipe.message
    }
    var putsRecoveryActionsOnNameLine: Bool {
        // A returning account has longer instructions and a wider Sign In Again
        // button. With no reading, the actions can share the name line instead.
        recipe.windows.isEmpty && health.needsSignIn && !recovery.chips.isEmpty
            && health.readingFailure?.providerSetupOutcome?.isNeverSignedIn != true
    }
    private var putsMessageBelowName: Bool {
        inlineWindow != nil || hidesAllWindows || hasRetainedReading || putsRecoveryActionsOnNameLine
    }
    var nameLineMessage: String? { putsMessageBelowName ? nil : message }
    var helpLineMessage: String? { putsMessageBelowName ? message : nil }
    var wrapsNameLineMessage: Bool {
        nameLineMessage != nil && recovery.waitingStart == nil && (health.needsSignIn || recovery.wrapsStatus)
    }
    var nameLineHeight: CGFloat {
        guard nameLineMessage != nil || putsRecoveryActionsOnNameLine else { return LedgerMetrics.accountContentHeight }
        return max(LedgerMetrics.accountContentHeight,
                   wrapsNameLineMessage ? LedgerMetrics.wrappedStatusHeight : .zero,
                   recoveryControlHeight)
    }
    private var recoveryControlHeight: CGFloat {
        let hasChip = !recovery.chips.isEmpty || recovery.canContinue || recovery.canOpenTerminal
        let hasGlyph = recovery.chips.count > 1 || recovery.canStop
        return max(hasChip ? LedgerMetrics.setupChipHeight : .zero,
                   hasGlyph ? PDS.Metrics.compactGlyphTarget : .zero)
    }

    var endsWithNameLine: Bool {
        resetFeedback == nil && helpLineMessage == nil && detailWindows.isEmpty
    }

    func lastRowOptics(nameChipHeight: CGFloat? = nil) -> PDSOpticalLayout.Band {
        let detailHeight = LedgerMetrics.detailRowHeight
        if resetFeedback != nil {
            return .init(height: detailHeight, edges: [.textBaseline(LedgerMetrics.statusText.baseline(in: detailHeight))])
        }
        if helpLineMessage != nil {
            return LedgerMetrics.helpLineOptics(
                controlHeight: putsRecoveryActionsOnNameLine ? .zero : recoveryControlHeight
            )
        }
        if let last = detailWindows.last {
            var edges: [PDSOpticalLayout.Edge] = [
                .textBaseline(LedgerMetrics.nameText.baseline(in: last.height)),
                .textBaseline(LedgerMetrics.statusText.baseline(in: last.height, lines: last.lines)),
            ]
            if let rule = limitRuleSpan {
                edges.append(.groupRuleEdge(rule.upperBound - (height - last.height)))
            }
            return .init(height: last.height, edges: edges)
        }
        let height = nameLineHeight
        var edges = LedgerMetrics.nameLineEdges(height: height, chipHeight: nameChipHeight)
        if nameLineMessage != nil {
            edges += statusEdges(in: height, lines: wrapsNameLineMessage ? 2 : 1, includesControls: true)
        }
        return .init(height: height, edges: edges)
    }

    private func statusEdges(
        in height: CGFloat, lines: Int = 1, includesControls: Bool
    ) -> [PDSOpticalLayout.Edge] {
        var edges: [PDSOpticalLayout.Edge] = [.textBaseline(LedgerMetrics.statusText.baseline(in: height, lines: lines))]
        if includesControls, recoveryControlHeight > .zero {
            edges.append(PDSOpticalLayout.centeredControl(height: recoveryControlHeight, in: height))
        }
        return edges
    }
    var height: CGFloat {
        let extraLines = (helpLineMessage == nil ? 0 : 1) + (resetFeedback == nil ? 0 : 1)
        return nameLineHeight + detailWindows.reduce(0) { $0 + $1.height + LedgerMetrics.detailGap }
            + CGFloat(extraLines) * (LedgerMetrics.detailRowHeight + LedgerMetrics.detailGap)
    }
    var resetStatus: UsageStore.ManualResetStatus? {
        guard !recipe.readingHealth.isRemembered, displayedBankedCount(isRemembered: false) != nil else { return nil }
        return manualResetStatus
    }
    var resetFeedback: String? { resetStatus == nil ? nil : manualResetFeedback }
    func displayedBankedCount(isRemembered: Bool) -> Int? {
        message == nil || isRemembered ? bankedCount : nil
    }
    /// Two or more limit rows under the name share a grouping rule.
    var groupsLimits: Bool { detailWindows.count > 1 }
    var limitRuleSpan: ClosedRange<CGFloat>? {
        guard groupsLimits, let firstRow = detailWindows.first, let lastRow = detailWindows.last else { return nil }
        let first = nameLineHeight + LedgerMetrics.detailGap + firstRow.height / 2
        let last = nameLineHeight + detailWindows.reduce(.zero) { $0 + LedgerMetrics.detailGap + $1.height } - lastRow.height / 2
        let overhang = LedgerMetrics.limitRuleOverhang
        return (first - overhang)...(last + overhang)
    }
    /// The windows the row draws, on the name line or under it.
    var shownWindows: [LedgerRowRecipe.Window] { (inlineWindow.map { [$0] } ?? []) + detailWindows.map(\.window) }
    var hasReading: Bool {
        shownWindows.contains { $0.value.displayedPercentage != nil }
    }

    var hiddenWindowsMessage: String? {
        guard hidesAllWindows else { return nil }
        return recipe.windows.count == 1 ? "Limit hidden" : "Limits hidden"
    }

    @MainActor
    init(entry: ProviderAccountEntry, store: UsageStore, now: Date, capabilityMessage: String? = nil) {
        let recipe = LedgerSectionView.recipe(
            for: entry, percentageMode: store.usagePercentageMode, now: now, paceTolerance: store.paceTolerance
        )
        let health = store.accountHealth(for: entry.account.key, reading: recipe.readingHealth)
        let kinds = recipe.windows.map(\.value.window.kind)
        let neutral = Set(kinds.filter {
            !store.colorsPopoverWindowByPace(for: entry.account.key, kind: $0, among: kinds)
        }.map(\.persistentID))
        self.init(recipe: recipe, health: health, hidden: store.hiddenPopoverWindowIDs(for: entry.account.key),
                  neutral: neutral,
                  recovery: LedgerAccountRow.recovery(for: entry, health: health, capabilityMessage: capabilityMessage),
                  resetStatus: store.manualResetStatus(for: entry.account.key),
                  resetFeedback: Self.showsFixtureResetFeedback && entry.account.isBuiltIn
                    ? "Couldn’t use the reset. Try again."
                    : store.manualResetFeedback(for: entry.account.key))
    }

    init(
        recipe: LedgerRowRecipe, health: AccountHealth? = nil, hidden: Set<String> = [],
        neutral: Set<String> = [],
        recovery: LedgerAccountRow.Recovery = .init(),
        resetStatus: UsageStore.ManualResetStatus? = nil, resetFeedback: String? = nil
    ) {
        self.recipe = recipe
        self.health = health ?? recipe.health
        self.recovery = recovery
        manualResetStatus = resetStatus
        manualResetFeedback = resetFeedback
        hiddenWindowIDs = hidden
        neutralWindowIDs = neutral
        let windows = recipe.windows.filter { !hidden.contains($0.value.window.kind.persistentID) }
        hidesAllWindows = !recipe.windows.isEmpty && windows.isEmpty
        // Credits belong to the account. Keep their chip on the identity line when a
        // visible window can use them, including when the meters are on separate lines.
        if !windows.isEmpty, case .pending(let count)? = resetStatus {
            bankedCount = count
        } else {
            bankedCount = windows.compactMap(\.bankedResets).first
        }
        if windows.count == 1 {
            inlineWindow = windows.first
            detailWindows = []
        } else {
            inlineWindow = nil
            detailWindows = windows.map(DetailRow.init)
        }
    }
}

extension View {
    @ViewBuilder
    func ledgerHoverTip(_ text: String?) -> some View {
        if let text { self.pdsHoverTip(text) } else { self }
    }
}

struct LedgerAccountActions {
    let retry: (AccountKey) -> Void
    let canMakeMain: (AccountKey) -> Bool
    let makeMain: (AccountKey) -> Void
    let settings: () -> Void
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
        PDSConfirm("Use a reset?", message: message, confirmTitle: "Use Reset",
                   accessibilityIDPrefix: "ledger.reset", cancel: cancel, confirm: confirm)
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

/// The Ledger and Menu Bar table draw the same reset or read age from the same window.
struct LedgerReadingTimeCell: View {
    let window: LedgerRowRecipe.Window?
    var showsBlankCell = false
    var alignsTrailingInk = false
    var width = LedgerMetrics.resetWidth
    var settingsCell: String?
    var windowFrameID: String?

    var body: some View {
        Group {
            if let window, let label = window.reset.text {
                Text(label)
                    .font(PopoverLedgerType.countdown)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(window.isDimmed ? PDS.Ink.disabledText : PDS.Ink.inkTertiary)
                    .accessibilityLabel(window.reset.spoken)
                    .pdsColumnGuide("pds.cell.number.resets")
                    .pdsSettingsTableCellColumn(settingsCell)
                    .modifier(OptionalLedgerFrame(part: .windowReset, frameID: windowFrameID))
                    .padding(.trailing, alignsTrailingInk ? -OpticalLeading.trailingInkBearing(
                        for: label, size: PDS.Typography.secondarySize, weight: .regular
                    ) : .zero)
                    .ledgerHoverTip(window.reset.help)
            } else if showsBlankCell {
                let time = window?.reset.spoken ?? "reset time unavailable"
                PDSBlankCell(window?.value.displayedPercentage == nil ? "No reading, \(time)" : time)
            } else {
                Color.clear.frame(height: .zero)
            }
        }
        .frame(width: width, alignment: .trailing)
    }
}

struct LedgerIdentityNameLine: View {
    private static let exposesGeometry = CommandLine.arguments.contains("--qa-ledger-geometry")

    struct Badge {
        let title: String
        var icon: String? = nil
        var outlined: Bool = false
    }

    let title: String
    var accessibilityLabel: String? = nil
    var ink: Color = .primary
    var truncationMode: Text.TruncationMode = .tail
    var minimumScaleFactor: CGFloat = 1
    var badge: Badge? = nil
    var plan: String? = nil
    /// Set, the name takes this width so its chips line up with the other rows' chips.
    var nameColumnWidth: CGFloat? = nil
    let frameID: String
    var namePart: LedgerFramePart = .name

    var body: some View {
        LedgerIdentityLineLayout(nameColumnWidth: nameColumnWidth) {
            Self.nameText(title)
                .foregroundStyle(ink)
                .truncationMode(truncationMode)
                .lineLimit(1)
                .minimumScaleFactor(minimumScaleFactor)
                .accessibilityLabel(accessibilityLabel ?? title)
                .accessibilityIdentifier("ledger.account.name", isEnabled: Self.exposesGeometry)
                .ledgerFrame(namePart, in: frameID)
                .offset(y: LedgerMetrics.nameBaselineOffset)
                .padding(.leading, -PopoverLedgerType.nameBearing(title))
            if let badge {
                metadataChip(badge.title, icon: badge.icon, outlined: badge.outlined, part: .badge)
                    .ledgerFrame(.badge, in: frameID)
                    .offset(y: LedgerMetrics.nameCapCenterOffset)
            }
            if let plan {
                metadataChip(plan, part: .plan)
                    .ledgerFrame(.plan, in: frameID)
                    .offset(y: LedgerMetrics.nameCapCenterOffset)
            }
        }
        .accessibilityElement(children: Self.exposesGeometry ? .contain : .combine)
        .accessibilityIdentifier("ledger.account.identity")
    }

    static func nameText(_ title: String) -> Text {
        Text(title).font(PopoverLedgerType.name).kerning(PopoverLedgerType.nameKerning)
    }

    static func nameWidth(for title: String) -> CGFloat {
        LedgerViewWidths.width(.name(title)) {
            nameText(title).lineLimit(1).fixedSize()
                .padding(.leading, -PopoverLedgerType.nameBearing(title))
        }
    }

    static func chipWidth(_ title: String, icon: String? = nil, outlined: Bool = false) -> CGFloat {
        LedgerViewWidths.width(.chip(title, icon, outlined)) {
            LedgerChip(text: title, icon: icon, outlined: outlined).fixedSize()
        }
    }

    @ViewBuilder private func metadataChip(
        _ title: String, icon: String? = nil, outlined: Bool = false, part: LedgerFramePart
    ) -> some View {
        let chip = LedgerChip(text: title, icon: icon, outlined: outlined).fixedSize()
        if Self.exposesGeometry {
            chip.accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityIdentifier("ledger.account.\(part.rawValue)")
        } else {
            chip
        }
    }
}

/// One name band and its detail lines. Spend uses the trailing action slot to keep its
/// Settings action centered on the complete block, including the help line.
struct LedgerRowLines<Name: View, Details: View, Action: View>: View {
    let frameID: String
    var nameLineHeight = LedgerMetrics.accountContentHeight
    var nameLinePart: LedgerFramePart = .nameLine
    @ViewBuilder let name: () -> Name
    @ViewBuilder let details: () -> Details
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            VStack(alignment: .leading, spacing: LedgerMetrics.detailGap) {
                name()
                    .frame(height: nameLineHeight)
                    .ledgerFrame(nameLinePart, in: frameID)
                details()
            }
            action()
        }
    }
}

/// The card chooses a common name track from its rows' ideal sizes and width budgets.
/// The row proposes that track to the actual name, so even a truncated name ends at the
/// same chip edge. Chip widths here come directly from the layout subviews.
private struct LedgerIdentityLineLayout: Layout {
    let nameColumnWidth: CGFloat?

    private func sizes(in subviews: Subviews, width: CGFloat?) -> (name: CGFloat, sizes: [CGSize]) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        guard let name = ideal.first else { return (0, []) }
        let chips = ideal.dropFirst().reduce(CGFloat.zero) { $0 + $1.width + LedgerMetrics.nameGap }
        let preferred = nameColumnWidth ?? name.width
        let room = width.map { max(0, $0 - chips) } ?? preferred
        let track = max(0, min(room, preferred))
        let fitted = subviews[0].sizeThatFits(.init(width: track, height: nil))
        return (track, [fitted] + ideal.dropFirst())
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let track = sizes(in: subviews, width: proposal.width)
        return CGSize(width: track.name + track.sizes.dropFirst().reduce(0) { $0 + $1.width + LedgerMetrics.nameGap },
                      height: track.sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let track = sizes(in: subviews, width: bounds.width)
        var x = bounds.minX
        for (index, size) in track.sizes.enumerated() {
            subviews[index].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                                  proposal: .init(width: index == 0 ? track.name : size.width, height: nil))
            x += (index == 0 ? track.name : size.width) + LedgerMetrics.nameGap
        }
    }
}

/// Fixed slot heights need chip admission before SwiftUI places a card. Measure the same
/// SwiftUI leaves used by its rows and bound the cache across account renames and refreshes.
@MainActor
enum LedgerViewWidths {
    enum Key: Hashable {
        case name(String), chip(String, String?, Bool), banked(String), spendAmount(String), spendAction(String)
    }

    private static var widths: [Key: CGFloat] = [:]

    static func width(_ key: Key, content: () -> some View) -> CGFloat {
        if let width = widths[key] { return width }
        if widths.count >= 512 { widths.removeAll(keepingCapacity: true) }
        let width = NSHostingView(rootView: content()).fittingSize.width
        widths[key] = width
        return width
    }
}

/// One help line under a name: the status sentence and its recovery chips. Only the line
/// that carries the recovery message reports its frame, so `.helpLine` stays unique per row.
struct LedgerHelpLine<Content: View>: View {
    let frameID: String?
    let content: Content

    init(frameID: String?, @ViewBuilder content: () -> Content) {
        self.frameID = frameID
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: LedgerMetrics.detailRowHeight)
            .modifier(OptionalLedgerFrame(part: .helpLine, frameID: frameID))
    }
}

private struct OptionalLedgerFrame: ViewModifier {
    let part: LedgerFramePart
    let frameID: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let frameID { content.ledgerFrame(part, in: frameID) } else { content }
    }
}

struct LedgerHelpLineText: View {
    let message: String
    var spoken: String? = nil
    var tip: String? = nil
    let frameID: String

    var body: some View {
        PDSHelpText(message)
            .lineLimit(1)
            .accessibilityLabel(spoken ?? message)
            .accessibilityIdentifier("ledger.account.helpLine")
            .ledgerHelpLeadingInk(message)
            .ledgerFrame(.status, in: frameID)
            .ledgerHoverTip(tip ?? message)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum LedgerInk {
    static func reading(_ window: LedgerRowRecipe.Window, scheme: ColorScheme, paceColors: PaceColors,
                        colorsByPace: Bool = true) -> Color {
        if window.isDimmed { return PDS.Ink.disabledText }
        let severity = UsageMeterReading(window: window.value.window).severity
        // A limit excluded from pace colors reads in plain ink, whatever its pace or quota.
        guard colorsByPace else { return severity == nil ? PDS.Ink.inkTertiary : .primary }
        return usage(window.pace, fallback: severity, scheme: scheme, paceColors: paceColors)
    }

    static func usage(_ pace: MenuBarPace?, fallback: UsageSeverity?, scheme: ColorScheme,
                      paceColors: PaceColors, colorsOnPaceValue: Bool = false) -> Color {
        let severity = pace?.tier?.severity ?? fallback
        let paceBand = pace?.colorBand
        if let band = paceBand ?? severity.flatMap(PaceColors.Band.fallback(for:)) {
            if paceColors.choice(for: band) == .neutral { return .primary }
            if severity != .healthy || paceBand == nil || colorsOnPaceValue, let swatch = paceColors[band] {
                return swatch.isLegibleText(dark: scheme == .dark) ? Color(nsColor: swatch.rgb.menuBarColor) : .primary
            }
        }
        return switch severity {
        case .low: PDS.Ink.paceWarning(scheme)
        case .critical: PDS.Ink.paceCritical(scheme)
        case .healthy: .primary
        case nil: PDS.Ink.inkTertiary
        }
    }
}
