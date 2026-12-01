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
    let showsPrimaryLabel: Bool
    let percentageMode: UsagePercentageMode
    let now: Date
    let actions: LedgerAccountActions?
    var pollInterval = LaneSchedule.chosenInterval(minutes: Preferences.defaultIntervalMinutes)
    @Binding var connected: Bool
    /// R6: this row's recent-rate hints by window id, from its own history.
    var recentRateHints: [String: String] = [:]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accountTitleInk) private var titleInk
    @Environment(\.loadingDate) private var pinnedDate
    @State private var hovering = false

    private var account: ProviderAccount { entry.account }
    private var snapshot: UsageSnapshot { entry.snapshot }
    private var recipe: LedgerRowRecipe { presentation.recipe }
    private var plan: String? { PlanLabelPresentation.displayName(snapshot.planLabel, provider: account.providerID) }
    private var nameInset: CGFloat { LedgerMetrics.accountNameInset(for: account.providerID, variant: presentation.variant) }
    private var showsStaleAge: Bool {
        presentation.variant != nil && !entry.isRemembered && providerCardHasTransientStaleState(snapshot)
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
        let recovery = presentation.recovery
        let message = presentation.message
        let drawsGroupRule = presentation.variant?.drawsVerticalRule == true &&
            presentation.inlineWindow == nil && presentation.detailWindows.count > 1
        let centeredWidth = presentation.variant?.centeredRuleWidth
        // Steady variants centre on a reference "M" so every account's rule shares one x.
        let glyphCenter = drawsGroupRule && centeredWidth != nil ? OpticalLeading.firstGlyphInkCenter(
            in: presentation.variant?.steadyRule == true ? "M" : identity.title,
            font: PopoverLedgerType.nameFont, kerning: PopoverLedgerType.nameKerning
        ) : nil
        let ruleWidth = centeredWidth ?? 1 / displayScale
        let ruleLeading = glyphCenter.map { center in
            // SwiftUI rasterizes the name at the nearest pixel. Place the rule on that
            // same grid so rounding the stroke's own left edge doesn't displace its center.
            let textOrigin = (nameInset * displayScale).rounded() / displayScale
            return ((textOrigin + center - ruleWidth / 2) * displayScale).rounded() / displayScale
        } ?? nameInset
        let detailLeading: CGFloat = switch presentation.variant {
        case nil: PDS.Space.l
        case .flushLimits: nameInset
        default: glyphCenter == nil ? LedgerMetrics.accountNameInset :
            max(LedgerMetrics.accountNameInset, ruleLeading + ruleWidth + PDS.Space.s)
        }
        VStack(spacing: .zero) {
            HStack(spacing: LedgerMetrics.rowGap) {
                if let message {
                    identityColumn(dimmed: recipe.isDimmed && recovery.message == nil,
                                   showsStatus: true, count: entry.isRemembered ? bankedCount : nil)
                    HStack(spacing: PDS.Space.xs) {
                        status(message, waitingStart: recovery.waitingStart,
                               wraps: snapshot.freshness.needsSignIn
                                   || SetupSessions.state(for: account) == .failed(.antigravityManagedHomeUnavailable))
                        recoveryActions(recovery)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    HStack(spacing: PDS.Space.xs) {
                        identityColumn(dimmed: recipe.isDimmed,
                                       showsStatus: false, count: bankedCount, limitLabel: presentation.inlineIdentityLabel)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let label = presentation.inlineRailLabel {
                            Text(label).font(PopoverLedgerType.sentence).foregroundStyle(PDS.Ink.inkSecondary)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    if !presentation.usesTiles {
                        readingColumn {
                            if let window = presentation.inlineWindow {
                                reading(window, showsLabel: presentation.inlineIdentityLabel == nil
                                        && presentation.inlineRailLabel == nil && showsPrimaryLabel,
                                        showsInlineReset: false)
                            } else if let message = presentation.hiddenWindowsMessage {
                                statusText(message)
                                    .frame(width: LedgerMetrics.readingWidth(for: presentation.variant))
                            }
                        }
                        .layoutPriority(1)
                    }
                }
            }
            .frame(height: LedgerMetrics.accountContentHeight)
            .overlay(alignment: .bottom) {
                if presentation.variant?.drawsNameRule == true,
                   presentation.inlineWindow == nil, !presentation.detailWindows.isEmpty,
                   presentation.variant != .joinedLimitRule || presentation.detailWindows.count > 1 {
                    PDSDivider().opacity(LedgerMetrics.accountRuleOpacity)
                        .padding(.leading, presentation.variant == .joinedLimitRule ? nameInset : 0)
                        .accessibilityIdentifier("ledger.account.hairline")
                }
            }
            if presentation.usesTiles {
                tileBands
            } else {
                ForEach(presentation.detailWindows, id: \.value.window.kind) { window in
                    detailRow(window, leadingInset: detailLeading)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if drawsGroupRule {
                limitGroupRule(width: ruleWidth, leading: ruleLeading, rounded: centeredWidth != nil)
            }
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
            if let window = presentation.inlineWindow {
                resetCell(window)
                    .frame(height: LedgerMetrics.accountContentHeight)
                    .accessibilityHidden(true)
            }
        }
    }

    private func limitGroupRule(width: CGFloat, leading: CGFloat, rounded: Bool) -> some View {
        // Leave breathing room under the name in the vertical-only version. The joined rule
        // touches the underside of the horizontal hairline without painting its corner twice.
        let gap = presentation.variant == .joinedLimitRule ? 0 : PDS.Space.xs / 2
        var height = presentation.detailHeight - presentation.detailRowHeight / 2 - gap
        var top = LedgerMetrics.accountContentHeight + gap
        if presentation.variant?.steadyRule == true {
            // Overhang the first and last label centres by the same amount, about half a line box.
            let overhang = LedgerMetrics.steadyRuleOverhang
            top = LedgerMetrics.accountContentHeight + presentation.detailRowHeight / 2 - overhang
            height = presentation.detailHeight - presentation.detailRowHeight + 2 * overhang
        }
        return RoundedRectangle(cornerRadius: rounded ? width / 2 : 0)
            .fill(PDS.Ink.separator.opacity(LedgerMetrics.accountRuleOpacity))
            .frame(width: width, height: height)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Limit group rule")
            .accessibilityIdentifier("ledger.account.limitRule")
            .accessibilityHidden(!CommandLine.arguments.contains("--qa-display"))
            .offset(x: leading, y: top)
    }

    private func identityColumn(dimmed: Bool, showsStatus: Bool, count: Int?, limitLabel: String? = nil) -> some View {
        let alignsRememberedStatus = showsStatus && entry.isRemembered
        let chipWidth = count.map(LedgerSectionView.bankedWidth)
        let column = chipWidth != nil || alignsRememberedStatus ? bankedColumn : nil
        let identityWidth = column.map { column in
            chipWidth.map { column.identityWidth(chipWidth: $0) } ?? column.trailing
        }
        return HStack(spacing: LedgerMetrics.rowGap) {
            accountName(dimmed: dimmed && !showsStaleAge, limitLabel: limitLabel)
                .ledgerHoverTip(staleTip)
                .frame(maxWidth: showsStatus && column == nil ? LedgerMetrics.statusIdentityWidth : .infinity, alignment: .leading)
                .frame(width: identityWidth, alignment: .leading)
            if let count {
                bankedChip(count)
                    .pdsHoverTip(BankedCreditDetails.tip(count: count, details: snapshot.bankedCreditDetails, now: now),
                                 pinned: pinsCreditTip)
                    .frame(width: chipWidth, alignment: .trailing)
            }
        }
    }

    private func accountName(dimmed: Bool, limitLabel: String?) -> some View {
        nameLine(dimmed: dimmed, fit: identityFit, limitLabel: limitLabel)
            .padding(.leading, nameInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func nameLine(dimmed: Bool, fit: LedgerBankedColumnLayout.Presentation, limitLabel: String?) -> some View {
        HStack(spacing: LedgerMetrics.nameGap) {
            identityText(dimmed: dimmed, limitLabel: limitLabel)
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

    private func identityText(dimmed: Bool, limitLabel: String?) -> Text {
        let name = Text(identity.title).font(PopoverLedgerType.name).kerning(PopoverLedgerType.nameKerning)
            .foregroundStyle(nameInk(dimmed: dimmed))
        guard let limitLabel else { return name }
        let limit = Text(verbatim: " · \(limitLabel)").font(PopoverLedgerType.sentence)
            .foregroundStyle(PDS.Ink.inkSecondary)
        return Text("\(name)\(limit)")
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
                statusText("\(message) · \(LedgerStatusClock.text(elapsed))")
            }
        } else {
            statusText(message, wraps: wraps)
        }
    }

    private func statusText(_ text: String, wraps: Bool = false) -> some View {
        Text(text)
            .font(PopoverLedgerType.sentence)
            .foregroundStyle(PDS.Ink.inkTertiary)
            .lineLimit(wraps ? 2 : 1)
            .minimumScaleFactor(0.82)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    private func detailRow(_ window: LedgerRowRecipe.Window, leadingInset: CGFloat) -> some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            Group {
                switch presentation.variant {
                case .repeated: identityText(dimmed: recipe.isDimmed && !showsStaleAge, limitLabel: window.detailLabel)
                case nil:
                    Text(window.detailLabel.uppercased())
                        .font(PopoverLedgerType.column).tracking(0.35)
                        .foregroundStyle(PDS.Ink.inkTertiary)
                default:
                    Text(window.detailLabel)
                        .font(PopoverLedgerType.sentence)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                }
            }
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let passedReset = window.passedReset {
                readingColumn {
                    Text(passedReset)
                        .font(PopoverLedgerType.sentence)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                        .lineLimit(1)
                }
            } else {
                reading(window, showsLabel: false)
            }
        }
        .padding(.leading, leadingInset)
        .frame(height: presentation.detailRowHeight)
    }

    private var tileBands: some View {
        let windows = presentation.detailWindows
        let perBand = LedgerLayoutVariant.tilesPerBand
        return VStack(alignment: .leading, spacing: .zero) {
            ForEach(Array(stride(from: 0, to: windows.count, by: perBand)), id: \.self) { start in
                HStack(spacing: PDS.Space.s) {
                    ForEach(windows[start..<min(start + perBand, windows.count)], id: \.value.window.kind) { window in
                        limitTile(window)
                    }
                }
                .frame(height: LedgerLayoutVariant.tileBandHeight)
            }
        }
        .padding(.leading, LedgerMetrics.accountNameInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func limitTile(_ window: LedgerRowRecipe.Window) -> some View {
        let muted = recipe.isDimmed || !window.value.window.freshness.isLive
        let width = LedgerLayoutVariant.tileWidth
        return VStack(alignment: .leading, spacing: .zero) {
            HStack(spacing: PDS.Space.xs) {
                Text(window.detailLabel).font(PopoverLedgerType.sentence)
                    .foregroundStyle(PDS.Ink.inkSecondary).lineLimit(1)
                Spacer(minLength: 0)
                percentageText(window, muted: muted)
            }
            HStack(spacing: PDS.Space.xs) {
                paceBar(window, dimmed: muted, width: width - LedgerMetrics.resetWidth - PDS.Space.xs)
                resetCell(window)
            }
        }
        .frame(width: width)
        .accessibilityElement(children: .contain)
    }

    private func bankedChip(_ count: Int) -> some View {
        LedgerChip(text: LedgerSectionView.bankedLabel(count), icon: "arrow.counterclockwise",
                   outlined: true, compact: true)
            .monospacedDigit().fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ledger.bankedResets")
    }

    private func readingColumn<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            Color.clear.frame(width: LedgerMetrics.readingWidth(for: presentation.variant), height: 1)
        }
        .frame(height: LedgerMetrics.accountContentHeight)
        .overlay(alignment: .trailing, content: content)
    }

    private func reading(_ window: LedgerRowRecipe.Window, showsLabel: Bool, showsInlineReset: Bool = true) -> some View {
        let muted = recipe.isDimmed || !window.value.window.freshness.isLive
        let percentage = window.value.displayedPercentage
        let tier = window.pace?.tier
        let paceWidth = LedgerMetrics.paceWidth(for: presentation.variant)
        let amount = percentage.map { "\($0) percent \(percentageMode == .used ? "used" : "left")" } ?? "no reading"
        // R6 / R11: the one recent-rate hint, hover tip and VoiceOver first; never on a rolling window.
        let liveWindow = window.value.window
        let rateHint = muted || liveWindow.behavior == .rolling ? nil : recentRateHints[liveWindow.kind.persistentID]
        let spokenReading = [
            window.spokenLabel, amount, tier?.label.lowercased(), staleAge(window) ?? window.countdown.map(Countdown.spokenReset),
            window.bankedResets.map { BankedCreditDetails.tip(count: $0, details: snapshot.bankedCreditDetails, now: now) },
            rateHint
        ].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: LedgerMetrics.rowGap) {
            HStack(spacing: LedgerMetrics.rowGap) {
                if showsLabel {
                    VStack(spacing: PDS.Space.xs) {
                        Text(window.column.uppercased()).font(PopoverLedgerType.column)
                            .foregroundStyle(PDS.Ink.inkTertiary)
                            .lineLimit(1).minimumScaleFactor(0.66)
                            .frame(width: paceWidth, alignment: .leading)
                        paceBar(window, dimmed: muted, width: paceWidth)
                    }
                } else {
                    paceBar(window, dimmed: muted, width: paceWidth)
                }
                percentageText(window, muted: muted)
                    .frame(width: LedgerMetrics.percentageWidth(for: presentation.variant), alignment: .trailing)
            }
            .ledgerHoverTip(window.rollingTip ?? rateHint)
            if showsInlineReset {
                resetCell(window)
            } else {
                Color.clear.frame(width: LedgerMetrics.resetWidth, height: 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenReading)
    }

    private func percentageText(_ window: LedgerRowRecipe.Window, muted: Bool) -> some View {
        let percentage = window.value.displayedPercentage
        return Text(percentage.map { "\($0)%" } ?? "—")
            .font(PopoverLedgerType.value)
            .foregroundStyle(muted ? PDS.Ink.inkTertiary :
                LedgerInk.usage(window.pace?.tier, fallback: UsageMeterReading(window: window.value.window).severity, scheme: scheme))
            .contentTransition(PacemarkMotion.numericText(value: Double(percentage ?? 0), reduceMotion: reduceMotion))
            .animation(PacemarkMotion.resolved(PacemarkMotion.valueSpring, .movement, reduceMotion: reduceMotion),
                       value: percentage)
    }

    private func staleAge(_ window: LedgerRowRecipe.Window) -> String? {
        guard showsStaleAge && window.value.displayedPercentage != nil else { return nil }
        return Countdown.updatedLabel(capturedAt: window.value.window.observedAt ?? snapshot.capturedAt, now: now)?
            .replacingOccurrences(of: " hr ago", with: " h ago")
    }

    @ViewBuilder
    private func resetCell(_ window: LedgerRowRecipe.Window) -> some View {
        let age = staleAge(window)
        let text = Text(age ?? (window.countdown == "resets now" ? "now" : window.countdown ?? "—"))
            .font(PopoverLedgerType.countdown).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(PDS.Ink.inkTertiary)
            .frame(width: LedgerMetrics.resetWidth, alignment: .trailing)
        if age != nil {
            text.ledgerHoverTip(staleTip)
        } else {
            text.ledgerResetHelp(deadline: window.resetDeadline, window: window.value.window, now: now)
        }
    }

    private func paceBar(_ window: LedgerRowRecipe.Window, dimmed: Bool, width: CGFloat) -> some View {
        let remaining = window.value.displayedPercentage == nil ? 0 : window.value.window.percentRemaining / 100
        let severity = UsageMeterReading(window: window.value.window).severity ?? .healthy
        return LedgerPaceBar(remaining: remaining, pace: window.pace, severity: severity, width: width,
                             dimmed: dimmed, mode: window.value.displayedPercentage == nil ? .remaining : percentageMode)
    }

    struct Recovery {
        var message: String? = nil
        var chips: [SetupRowChip] = []
        var waitingStart: Date? = nil
        var canContinue = false
        var canOpenTerminal = false
        var canStop = false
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
            case .opencodeUpdateRequired: "Requires OpenCode 2.2+"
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
        return Recovery(message: message, chips: chips, canStop: setupSessionOffersStopWaiting(for: account))
    }

    private func perform(_ chip: SetupRowChip) {
        performSetupRowChip(chip, for: account) { actions?.retry(account.key) }
    }
}

/// The same window rows feed the view and the fixed-height column planner.
struct LedgerAccountPresentation {
    let recipe: LedgerRowRecipe
    let recovery: LedgerAccountRow.Recovery
    let variant: LedgerLayoutVariant?
    let inlineWindow: LedgerRowRecipe.Window?
    let detailWindows: [LedgerRowRecipe.Window]
    let hidesAllWindows: Bool
    let hiddenWindowIDs: Set<String>
    let bankedCount: Int?

    var message: String? { recovery.message ?? recipe.message }
    var usesTiles: Bool { variant == .tiles && message == nil && !detailWindows.isEmpty }
    var inlineIdentityLabel: String? { variant == .repeated ? inlineWindow?.detailLabel : nil }
    var inlineRailLabel: String? {
        variant == .inline && recipe.windows.count > 1 ? inlineWindow?.detailLabel : nil
    }
    var detailRowHeight: CGFloat {
        variant == .repeated ? LedgerMetrics.accountContentHeight : LedgerMetrics.detailRowHeight
    }
    var detailHeight: CGFloat {
        if usesTiles {
            let perBand = LedgerLayoutVariant.tilesPerBand
            let bands = (detailWindows.count + perBand - 1) / perBand
            return CGFloat(bands) * LedgerLayoutVariant.tileBandHeight
        }
        return CGFloat(detailWindows.count) * detailRowHeight
    }

    var hiddenWindowsMessage: String? {
        guard hidesAllWindows else { return nil }
        return recipe.windows.count == 1 ? "Window hidden" : "Windows hidden"
    }

    init(recipe: LedgerRowRecipe, hidden: Set<String> = [], recovery: LedgerAccountRow.Recovery = .init(),
         variant: LedgerLayoutVariant? = nil) {
        self.recipe = recipe
        self.recovery = recovery
        self.variant = variant
        hiddenWindowIDs = hidden
        let windows = recipe.windows.filter { !hidden.contains($0.value.window.kind.persistentID) }
        hidesAllWindows = !recipe.windows.isEmpty && windows.isEmpty
        // Credits belong to the account. Keep their chip on the identity line when a
        // visible window can use them, including when the meters are on separate lines.
        bankedCount = windows.compactMap(\.bankedResets).first
        // Keep the labels and placement of a multi-window account when one remains visible.
        if recovery.message != nil || recipe.message != nil || variant == .tiles {
            inlineWindow = nil
            detailWindows = windows
        } else {
            let chosen = switch variant {
            case .inline: windows.min { first, second in
                (first.value.displayedPercentage == nil ? .infinity : first.value.window.percentRemaining)
                    < (second.value.displayedPercentage == nil ? .infinity : second.value.window.percentRemaining)
            }
            case .repeated: windows.first
            default: recipe.windows.count == 1 ? windows.first : nil
            }
            inlineWindow = chosen
            detailWindows = windows.filter { $0.value.window.kind != chosen?.value.window.kind }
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
}

enum LedgerStatusClock {
    static func text(_ elapsed: TimeInterval) -> String {
        let seconds = Int(elapsed)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

enum LedgerInk {
    static func usage(_ tier: MenuBarPace.Tier?, fallback: UsageSeverity?, scheme: ColorScheme) -> Color {
        let severity = if let tier { tier.isOffPace ? tier.severity : .healthy } else { fallback }
        return switch severity {
        case .low: PDS.Ink.paceWarning(scheme)
        case .critical: PDS.Ink.paceCritical(scheme)
        case .healthy: .primary
        case nil: PDS.Ink.inkTertiary
        }
    }
}
