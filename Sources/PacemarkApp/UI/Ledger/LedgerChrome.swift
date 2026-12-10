import SwiftUI
import AppKit
import PacemarkCore
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

struct PopoverFooterActions: View {
    // The hover style expands the glyph pill by 8pt on each edge. Reserve the full area
    // in layout so the controls share a hit target size without overlapping.
    nonisolated static let hitPadding = PDS.Space.s
    nonisolated static let hitSize = PopoverFooterGlyph.pillSize + 2 * hitPadding

    let isRefreshing: Bool
    let refresh: () -> Void
    let openGeneralSettings: () -> Void
    let settingsShortcut: () -> Void
    var alignsToStatus = false

    var body: some View {
        let style = HoverButtonStyle(horizontalPadding: 0, verticalPadding: 0)
        let previewPlate = CommandLine.arguments.contains("--qa-display")
            && CommandLine.arguments.contains("--qa-ledger-geometry")
        HStack(spacing: PDS.Space.xs) {
            Button(action: refresh) {
                PopoverFooterGlyph(symbol: .refresh, spinning: isRefreshing, alignsToStatus: alignsToStatus)
            }
            .buttonStyle(style)
            .disabled(isRefreshing)
            .keyboardShortcut("r", modifiers: .command)
            .pdsHoverTip(isRefreshing ? "Refreshing…" : "Refresh")
            .accessibilityLabel(isRefreshing ? "Refreshing" : "Refresh")
            .accessibilityIdentifier("popover.footer.refresh")
            .padding(Self.hitPadding)
            .anchorPreference(key: PopoverFooterAnchorKey.self, value: .bounds) { [.refresh: $0] }

            Button(action: openGeneralSettings) {
                PopoverFooterGlyph(symbol: .settings, alignsToStatus: alignsToStatus)
                    .anchorPreference(key: PopoverFooterAnchorKey.self, value: .bounds) { [.settingsPlate: $0] }
            }
            .buttonStyle(HoverButtonStyle(horizontalPadding: 0, verticalPadding: 0, previewHover: previewPlate))
            .pdsHoverTip("Settings")
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("popover.footer.settings")
            .padding(Self.hitPadding)
            .transformAnchorPreference(key: PopoverFooterAnchorKey.self, value: .bounds) { $0[.settings] = $1 }

            Button {
                QuitCleanup.requestQuit()
            } label: {
                PopoverFooterGlyph(symbol: .quit, alignsToStatus: alignsToStatus)
            }
            .buttonStyle(style)
            .pdsHoverTip("Quit Pacemark")
            .accessibilityLabel("Quit Pacemark")
            .accessibilityIdentifier("popover.footer.quit")
            .padding(Self.hitPadding)
            .anchorPreference(key: PopoverFooterAnchorKey.self, value: .bounds) { [.quit: $0] }
        }
        .fixedSize()
        .padding(.trailing, alignsToStatus ? LedgerMetrics.footerActionsTrailingInset : .zero)
        .background {
            // Route ⌘, through the standard Settings action, preserving the pane of an open window.
            Button("Settings", action: settingsShortcut)
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .allowsHitTesting(false)
                .keyboardShortcut(",", modifiers: .command)
                .frame(width: .zero, height: .zero)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

struct PopoverFooterGlyph: View {
    enum Symbol: String, CaseIterable {
        case refresh = "arrow.clockwise"
        case settings = "slider.horizontal.3"
        case quit = "power"

        /// Painted centre below the centre of the unadjusted 13 pt symbol frame.
        var inkDrop: CGFloat {
            switch self {
            case .refresh, .settings: 0.25
            case .quit: 0
            }
        }
    }

    nonisolated static let pillSize = LedgerMetrics.footerContentHeight

    let symbol: Symbol
    var spinning = false
    var alignsToStatus = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: symbol.rawValue)
            // Use the arrow layer's rotation anchor to keep the ring centred.
            .symbolEffect(.rotate.clockwise.byLayer, options: .repeating, isActive: spinning && !reduceMotion)
            .font(PDS.Typography.rowTitle)
            .foregroundStyle(isEnabled ? PDS.Ink.inkSecondary : PDS.Ink.disabledText)
            .offset(x: alignsToStatus ? LedgerMetrics.footerSymbolTrailingOffset : .zero,
                    y: alignsToStatus ? -symbol.inkDrop : .zero)
            .frame(width: Self.pillSize, height: Self.pillSize)
    }
}

/// The footer alone observes work and redraws its clocks.
struct PopoverFooter: View {
    let store: UsageStore
    let anchors: FreshnessStamp.Anchors
    let now: Date
    let setup: PopoverSetupStatus
    /// Ledger adds the freshness prefix and the stale accounts. The other layouts use
    /// the same status slot and controls with their original compact receipts.
    let ledgerStaleNames: [String]?
    let openGeneralSettings: () -> Void
    let settingsShortcut: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let run = store.userRefreshRun
        let work = store.visibleRefreshWork
        let alignsToStatus = ledgerStaleNames != nil
        HStack(spacing: PDS.Space.xs) {
            LoadingTimeline(active: false, until: work.popoverReceiptDeadline, interval: 1 / 4) { date in
                let receipt = RefreshReceiptPresentation.line(
                    run: run, isResting: !work.showsPopoverReceipt(at: date), now: date,
                    title: { store.refreshReceiptTitle(for: $0) }
                )
                LoadingTimeline(active: receipt == nil && !work.isInFlight && setup.waitingStart != nil, interval: 1) { clock in
                    let status = PopoverFooterStatus.resolve(setup: setup, anchors: anchors, now: now, clock: clock)
                    let phase: StatusPhase = if work.isInFlight || receipt != nil {
                        .refreshing
                    } else if status.kind == .setup || status.kind == .waiting {
                        .setup
                    } else {
                        .idle
                    }
                    ZStack(alignment: .leading) {
                        Group {
                            switch phase {
                            case .refreshing:
                                receiptLine(receipt ?? .init(checked: false, text: "Refreshing…", count: nil))
                                    .modifier(LedgerLoadingFrame(active: work.isInFlight))
                            case .setup, .idle:
                                freshnessLine(status, spokenWaiting: status.kind == .waiting
                                    ? setup.waitingStart.map {
                                        PopoverSetupStatusText.spokenWaiting(elapsed: clock.timeIntervalSince($0))
                                    } : nil)
                            }
                        }
                        // Account names and counts can change every probe. Only a new
                        // phase replaces the view, so a burst of landings stays visible.
                        .id(phase)
                        .transition(receiptTransition)
                    }
                    .clipped()
                    .animation(transitionAnimation, value: phase)
                }
            }
            .offset(y: alignsToStatus ? LedgerMetrics.footerTextOffset : .zero)
            .padding(.leading, alignsToStatus ? LedgerMetrics.footerStatusLeadingInset : .zero)
            Spacer(minLength: .zero)
            PopoverFooterActions(
                isRefreshing: work.isInFlight, refresh: { store.refreshNow() },
                openGeneralSettings: openGeneralSettings, settingsShortcut: settingsShortcut,
                alignsToStatus: alignsToStatus
            )
            .frame(height: footerHeight)
        }
        .frame(height: footerHeight)
        .background {
            if ledgerStaleNames != nil && CommandLine.arguments.contains("--qa-display") {
                Color.clear.accessibilityElement(children: .ignore)
                    .accessibilityLabel("Footer content").accessibilityIdentifier("popover.footer.content")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("popover.footer")
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footerHeight: CGFloat {
        ledgerStaleNames == nil ? PopoverFooterActions.hitSize : LedgerMetrics.footerContentHeight
    }

    private enum StatusPhase {
        case idle, refreshing, setup
    }

    private var transitionAnimation: Animation? {
        PacemarkMotion.resolved(PacemarkMotion.settle, .crossfade, reduceMotion: reduceMotion)
    }

    private var receiptTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .move(edge: .top).combined(with: .opacity))
    }

    /// Names the stale accounts when they fit beside the freshness stamp, else counts them.
    @ViewBuilder private func freshnessLine(_ status: PopoverFooterStatus, spokenWaiting: String?) -> some View {
        let lines = Self.freshnessLines(status, staleNames: ledgerStaleNames)
        if lines.count > 1 {
            // Two fixed slots keep each Text's identity across minute ticks, so digits roll.
            ViewThatFits(in: .horizontal) {
                statusLine(lines[0], rollValue: status.rollValue, spoken: spokenWaiting)
                statusLine(lines[1], rollValue: status.rollValue, spoken: spokenWaiting)
            }
        } else {
            statusLine(lines[0], rollValue: status.rollValue, spoken: spokenWaiting)
        }
    }

    /// The stale accounts the footer names: "Grok", or "Claude Work" when the provider's card
    /// shows more than one row (remembered rows included), and never "Claude Claude".
    static func staleNames(
        shown: [ProviderAccountEntry], readings: [AccountKey: LedgerAccountPresentation], providerName: (ProviderID) -> String,
        title: (ProviderAccountEntry) -> String
    ) -> [String] {
        shown.filter { readings[$0.account.key]?.showsStaleBadge == true }.map { entry in
            let provider = entry.account.providerID
            let name = providerName(provider)
            let label = title(entry)
            guard shown.count(where: { $0.account.providerID == provider }) > 1,
                  label.caseInsensitiveCompare(name) != .orderedSame else { return name }
            return "\(name) \(label)"
        }
    }

    /// The Ledger status line, longest first: "Updated 1m ago · Grok, Cursor stale", then
    /// "Updated 1m ago · 2 stale". Setup and waiting statuses keep the slot to themselves.
    static func freshnessLines(_ status: PopoverFooterStatus, staleNames: [String]?) -> [String] {
        guard let staleNames, status.kind != .setup, status.kind != .waiting else { return [status.text] }
        let freshness = status.kind == .updated ? "Updated " + status.text.lowercased() : status.text
        switch staleNames.count {
        case 0: return [freshness]
        case 1, 2: return ["\(freshness) · \(staleNames.joined(separator: ", ")) stale", "\(freshness) · \(staleNames.count) stale"]
        default: return ["\(freshness) · \(staleNames.count) stale"]
        }
    }

    /// VoiceOver hears compact ages and the waiting clock in words ("Updated 2 minutes ago").
    private func statusLine(_ text: String, rollValue: Double? = nil, spoken: String? = nil) -> some View {
        Text(text)
            .accessibilityLabel(spoken ?? Countdown.spokenAge(text))
            .contentTransition(rollValue.map {
                PacemarkMotion.numericText(value: $0, reduceMotion: reduceMotion)
            } ?? .identity)
            .modifier(PopoverFooterStatusLabel(text: text, alignsInk: ledgerStaleNames != nil))
    }

    @ViewBuilder private func receiptLine(_ line: RefreshReceiptPresentation.Line) -> some View {
        if ledgerStaleNames != nil {
            statusLine(line.count.map { "Refreshing · \($0)" } ?? line.text)
        } else {
            let summary = line.count.map { "\(line.text), \($0)" } ?? line.text
            HStack(spacing: PDS.Space.xs) {
                if line.checked {
                    Image(systemName: "checkmark").font(PDS.Typography.smallControl)
                }
                Text(line.text)
                if let count = line.count {
                    Text(count)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, PDS.Space.xs)
                        .layoutPriority(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary)
            .accessibilityAddTraits(.isStaticText)
            .modifier(PopoverFooterStatusLabel(text: summary))
        }
    }
}

private struct PopoverFooterStatusLabel: ViewModifier {
    let text: String
    var alignsInk = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .font(PDS.Typography.numberSmall)
            .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
            .lineLimit(1)
            .accessibilityIdentifier("popover.footer.status")
            .padding(.leading, alignsInk ? -OpticalLeading.leadingInkBearing(
                for: text, font: .monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .regular)
            ) : .zero)
            .pdsHoverTip(text)
    }
}

extension VisibleRefreshWork {
    var popoverReceiptDeadline: Date? {
        // The live fixture freezes reset and reading dates. Show real in-flight work there,
        // then settle immediately so its fixed clock cannot hold a completed receipt open.
        guard DemoFixture.qaDate == nil else { return nil }
        return clearedAt?.addingTimeInterval(LoadingMotionConstants.endHoldDuration)
    }

    func showsPopoverReceipt(at date: Date) -> Bool {
        isInFlight || popoverReceiptDeadline.map { date < $0 } == true
    }
}

struct LedgerEmptyTile: View {
    static let id = "ledger.empty"
    let settings: (SettingsPane) -> Void

    var body: some View {
        VStack(spacing: PDS.Space.s) {
            Text("No accounts to show")
                .font(PopoverLedgerType.name)
                .fixedSize()
                .ledgerFrame(.emptyHeading, in: Self.id)
                .frame(height: LedgerMetrics.nameText.lineHeight)
            PDSHelpText("Add a subscription account to see its usage here.")
                .fixedSize()
                .frame(height: LedgerMetrics.statusText.lineHeight)
            Button("Set Up Accounts…", action: openAccounts)
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .ledgerFrame(.emptyAction, in: Self.id)
                .frame(height: LedgerMetrics.setupChipHeight)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PDS.Metrics.cardHorizontalInset)
        .padding(.top, LedgerMetrics.emptyRhythm.topInset)
        .padding(.bottom, LedgerMetrics.emptyRhythm.bottomInset)
        .modifier(PDSCardSurface())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(Self.id)
        .ledgerFrame(.cardBounds, in: Self.id)
    }

    func openAccounts() {
        settings(.accounts)
    }
}

private struct LedgerLoadingFrame: ViewModifier {
    let active: Bool

    @ViewBuilder func body(content: Content) -> some View {
#if DEBUG
        if active {
            content.ledgerFrame(.loadingStatus, in: "footer")
        } else {
            content
        }
#else
        content
#endif
    }
}
