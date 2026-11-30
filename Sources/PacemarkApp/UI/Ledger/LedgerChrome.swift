import SwiftUI
import AppKit
import PacemarkCore
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

struct PopoverFooterActions: View {
    // The hover style expands the glyph pill by 8pt on each edge. Reserve the full area
    // in layout so the controls share a hit target size without overlapping.
    nonisolated static let hitSize = PopoverFooterGlyph.pillSize + 2 * PDS.Space.s

    let isRefreshing: Bool
    let refresh: () -> Void
    let openSettings: () -> Void
    let openMenuBarSettings: () -> Void

    var body: some View {
        HStack(spacing: PDS.Space.xs) {
            Button(action: refresh) {
                PopoverFooterGlyph(symbol: "arrow.clockwise", spinning: isRefreshing)
            }
            .buttonStyle(HoverButtonStyle(horizontalPadding: 0, verticalPadding: 0))
            .disabled(isRefreshing)
            .keyboardShortcut("r", modifiers: .command)
            .pdsHoverTip(isRefreshing ? "Refreshing…" : "Refresh")
            .accessibilityLabel(isRefreshing ? "Refreshing usage" : "Refresh")
            .accessibilityIdentifier("popover.footer.refresh")
            .padding(PDS.Space.s)

            Menu {
                Button("Settings…", action: openSettings)
                    .keyboardShortcut(",", modifiers: .command)
                Button("Menu Bar Settings…", action: openMenuBarSettings)
            } label: {
                PopoverFooterGlyph(symbol: "slider.horizontal.3")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(HoverButtonStyle(horizontalPadding: 0, verticalPadding: 0))
            .pdsHoverTip("Options")
            .accessibilityLabel("Options")
            .accessibilityIdentifier("popover.footer.options")
            .padding(PDS.Space.s)

            Button {
                NSApp.terminate(nil)
            } label: {
                PopoverFooterGlyph(symbol: "power")
            }
            .buttonStyle(HoverButtonStyle(horizontalPadding: 0, verticalPadding: 0))
            .pdsHoverTip("Quit Pacemark")
            .accessibilityLabel("Quit Pacemark")
            .accessibilityIdentifier("popover.footer.quit")
            .padding(PDS.Space.s)
        }
        .fixedSize()
        .background {
            // AppKit only routes the menu item’s shortcut while its menu is open.
            Button("Settings", action: openSettings)
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .allowsHitTesting(false)
                .keyboardShortcut(",", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

private struct PopoverFooterGlyph: View {
    nonisolated static let pillSize = PDS.Space.xl

    let symbol: String
    var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: symbol)
            .symbolEffect(.rotate.clockwise.wholeSymbol, options: .repeating, isActive: spinning && !reduceMotion)
            .font(PDS.Typography.rowTitle)
            .foregroundStyle(isEnabled ? PDS.Ink.inkSecondary : PDS.Ink.disabledText)
            .frame(width: Self.pillSize, height: Self.pillSize)
    }
}

/// The footer alone observes work and redraws its clocks.
struct PopoverFooter: View {
    let store: UsageStore
    let anchors: FreshnessStamp.Anchors
    let now: Date
    let setup: PopoverSetupStatus
    /// Ledger adds the freshness prefix, stale count, and divider. The other layouts use
    /// the same status slot and controls with their original compact receipts.
    let ledgerStaleCount: Int?
    var ledgerStaleNames: [String]? = nil
    let openMenuBarSettings: () -> Void
    let openSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let run = store.userRefreshRun
        let work = store.visibleRefreshWork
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
                            case .setup, .idle:
                                statusLine(freshnessText(status), rollValue: status.rollValue)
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
            Spacer(minLength: 0)
            PopoverFooterActions(
                isRefreshing: work.isInFlight, refresh: { store.refreshNow() },
                openSettings: openSettings, openMenuBarSettings: openMenuBarSettings
            )
        }
        .frame(height: PopoverFooterActions.hitSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("popover.footer")
        .overlay(alignment: .top) {
            if ledgerStaleCount != nil {
                Rectangle().fill(.primary.opacity(0.09)).frame(height: 0.5)
                    .padding(.horizontal, -LedgerMetrics.margin)
            }
        }
        .padding(.top, ledgerStaleCount == nil ? 0 : PDS.Space.xs)
        .fixedSize(horizontal: false, vertical: true)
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

    private func freshnessText(_ status: PopoverFooterStatus) -> String {
        guard let staleCount = ledgerStaleCount, status.kind != .setup, status.kind != .waiting else {
            return status.text
        }
        let freshness = status.kind == .updated ? "Updated " + status.text.lowercased() : status.text
        if let names = ledgerStaleNames, !names.isEmpty {
            return "\(freshness) · \(names.joined(separator: ", ")) stale"
        }
        return staleCount > 0 ? "\(freshness) · \(staleCount) stale" : freshness
    }

    private func statusLine(_ text: String, rollValue: Double? = nil) -> some View {
        Text(text)
            .contentTransition(rollValue.map {
                PacemarkMotion.numericText(value: $0, reduceMotion: reduceMotion)
            } ?? .identity)
            .modifier(PopoverFooterStatusLabel(text: text))
    }

    @ViewBuilder private func receiptLine(_ line: RefreshReceiptPresentation.Line) -> some View {
        if ledgerStaleCount != nil {
            statusLine(line.count.map { "Refreshing · \($0)" } ?? line.text)
        } else {
            let summary = line.count.map { "\(line.text), \($0)" } ?? line.text
            HStack(spacing: PDS.Space.xs) {
                if line.checked {
                    Image(systemName: "checkmark").font(PDS.Typography.caps)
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
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .font(PDS.Typography.secondary.monospacedDigit())
            .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
            .lineLimit(1)
            .accessibilityIdentifier("popover.footer.status")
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

struct LedgerSurfaceGlow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if !reduceTransparency && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            let tint = PacemarkColorValues.containerBackgroundGlow(dark: scheme == .dark)
            GeometryReader { proxy in
                RadialGradient(colors: [Color(nsColor: tint.menuBarColor), .clear],
                               center: .top, startRadius: 0, endRadius: max(proxy.size.height * 0.60, 1))
            }
            .clipShape(RoundedRectangle(cornerRadius: LedgerMetrics.corner, style: .continuous))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct LedgerEmptyTile: View {
    let settings: () -> Void

    var body: some View {
        VStack(spacing: PDS.Space.s) {
            Text("No subscriptions are being read").font(PopoverLedgerType.name)
            Button("Open Settings", action: settings).buttonStyle(SetupChipButtonStyle(size: .small))
        }
        .frame(maxWidth: .infinity)
        .padding(PDS.Space.m)
        .modifier(PDSCardSurface())
    }
}
