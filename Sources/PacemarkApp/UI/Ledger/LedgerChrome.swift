#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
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
            .pdsHoverTip("Refresh")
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
        }
        .fixedSize()
    }
}

struct PopoverQuitButton: View {
    var body: some View {
        Button { NSApp.terminate(nil) } label: {
            PopoverFooterGlyph(symbol: "power")
        }
        .buttonStyle(HoverButtonStyle(horizontalPadding: 0, verticalPadding: 0))
        .pdsHoverTip("Quit Pacemark")
        .accessibilityLabel("Quit Pacemark")
        .padding(PDS.Space.s)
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
            .foregroundStyle(isEnabled ? PDS.Ink.inkSecondary : PDS.Ink.inkTertiary)
            .frame(width: Self.pillSize, height: Self.pillSize)
    }
}

struct LedgerFooter: View {
    let store: UsageStore
    let anchors: FreshnessStamp.Anchors
    let now: Date
    let setup: PopoverSetupStatus
    let staleCount: Int
    let openMenuBarSettings: () -> Void
    let openSettings: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let run = store.userRefreshRun
        let work = store.visibleRefreshWork
        let holdEnd = work.popoverReceiptDeadline
        let titles = run?.entries.keys.reduce(into: [AccountKey: String]()) {
            $0[$1] = store.refreshReceiptTitle(for: $1)
        } ?? [:]

        HStack(spacing: PDS.Space.xs) {
            LoadingTimeline(active: false, until: holdEnd, interval: 1 / 4) { date in
                let resting = !work.isInFlight && !(holdEnd.map { date < $0 } ?? false)
                let receipt = RefreshReceiptPresentation.line(run: run, isResting: resting, now: date) { titles[$0] ?? "" }
                let text: String? = if let receipt {
                    receipt.count.map { "Refreshing · \($0)" } ?? receipt.text
                } else if work.isInFlight && !resting {
                    "Refreshing…"
                } else {
                    nil
                }
                if let text {
                    statusText(text)
                } else {
                    LoadingTimeline(active: setup.waitingStart != nil, interval: 1) { clock in
                        let status = PopoverFooterStatus.resolve(setup: setup, anchors: anchors, now: now, clock: clock)
                        switch status.kind {
                        case .setup, .waiting:
                            statusText(status.text)
                        case .updated, .lastChecked, .never:
                            let freshness = status.kind == .updated ? "Updated " + status.text.lowercased() : status.text
                            let stale = staleCount > 0 ? " · \(staleCount) stale" : ""
                            statusText(freshness + stale)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            PopoverFooterActions(
                isRefreshing: work.isInFlight, refresh: { store.refreshNow() },
                openSettings: openSettings, openMenuBarSettings: openMenuBarSettings
            )
            PopoverQuitButton()
        }
        .frame(height: PopoverFooterActions.hitSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("popover.footer")
        .overlay(alignment: .top) {
            Rectangle().fill(.primary.opacity(0.09)).frame(height: 0.5)
                .padding(.horizontal, -LedgerMetrics.margin)
        }
        .padding(.top, PDS.Space.xs)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(PopoverLedgerType.sentence).monospacedDigit()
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
