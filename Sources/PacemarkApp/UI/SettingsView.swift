#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

/// Settings window root. Presented in its own window so dismissing settings never
/// closes the menu bar popover behind it.
///
/// A native sidebar routes to panes that share the Ledger’s type, tiles and rows.
///
struct SettingsView: View {
    let store: UsageStore
    let navigation: SettingsNavigation
    var softwareUpdates: SoftwareUpdateControlling = DisabledSoftwareUpdateController()
    // The launch domain, not `.standard`: production passes this in, but a fallback on
    // `.standard` would put a `--demo` Settings session back in the user's real defaults.
    var preferences = AppComposition.launchPreferences
    var launchControl: LaunchAtLoginControlling = LaunchAtLogin()
    var callouts = AppComposition.menuBarCallouts

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasVisitedAccounts = false
    @State private var intervalMinutes: Int = Preferences.defaultIntervalMinutes
    @State private var launchAtLogin = false
    @State private var apiSpendPeriod: APISpendPeriod = .currentMonth
    @State private var duplicateLoginLabels: [AccountKey: String] = [:]

    private static let settleAnimation = PacemarkMotion.settle

    /// L9A: one window for every destination, resizable on both axes, and the size the
    /// user leaves it at is the size it keeps. Per-pane window heights are retired —
    /// resizing the frame on every pane switch is what read as unfinished, and the real
    /// squeeze in the review was horizontal (help text wrapping in a ~340pt content
    /// column), not vertical. Every pane body is a `ScrollView`, so Appearance — the
    /// tallest room at roughly 812pt of content — simply scrolls at the 700pt default
    /// instead of dictating the window.
    ///
    /// 800 × 700 default, 720 × 600 floor, no ceiling. 800 keeps the Appearance Fill row
    /// on one line: the row needs 392pt of grid (5 × 72pt swatches + 4 × 8pt gaps) beside
    /// its 46pt label, and the detail column offers `width − sidebar − 124` — 460pt at
    /// 800/216, against 380pt at the old 720. 600 tall is the floor because the sidebar's
    /// identity block and six destinations need roughly 340pt before the list itself
    /// scrolls; the seventh (Notifications, 2026-09-26) adds one ~28pt row, still well
    /// inside the floor. The scene declares these via `.windowResizability(.contentSize)`,
    /// which reads the min and max off this frame; leaving max unset is what makes the
    /// window resizable at all.
    static let windowWidth: CGFloat = 800
    /// R2B2: 770, up from 700. The opening height of a resizable window matters only for
    /// where it *cuts*, and 700 cut through the middle of the Fill swatch row — a half-drawn
    /// control is the one thing an opening frame must not show. Measured off the harness
    /// render of Appearance (the tallest pane) after R2C19's spacing: the Fill grid's last
    /// swatch ends at ≈766pt and its help line starts 6pt later, so 770 puts the fold in that
    /// gap. Every control in the pane is whole; only prose waits below it. 760 was two points
    /// short and clipped the second line of the wrapped swatch labels. Re-measure if the
    /// pane's spacing or content changes again.
    static let windowHeight: CGFloat = 770
    static let minimumWindowWidth: CGFloat = 720
    static let minimumWindowHeight: CGFloat = 600
    /// L9A: leading-aligned cap on a pane's content so a window dragged to 1200pt does
    /// not run a help line to full measure. Sits inside the detail column, outside the
    /// pane's own 20pt padding, and never bites at the default width (the detail column
    /// is ~584pt there).
    static let detailContentMaxWidth: CGFloat = 640
    /// Diagnostic seam: the render harness raises the frame for its multi-account capture
    /// so the whole account list is in the picture. The live window never sets this.
    var frameHeightOverride: CGFloat? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = BenchCounters.hit("SettingsView")
        HStack(spacing: .zero) {
            SettingsSidebar(selection: sidebarBinding, softwareUpdates: softwareUpdates)
                .frame(width: 216)
            Divider()
            detailColumn
        }
        .modifier(PopoverSurfaceModifier(cornerRadius: 0))
        .ignoresSafeArea(.container, edges: .top)
        .containerBackground(.clear, for: .window)
        .environment(\.paceColors, store.paceColors)
        // KTD8: no `.navigationTitle` anywhere in the split view — the window title
        // string set in `PacemarkApp` is what `placeSettingsWindowOnActiveScreen()`
        // matches on, and a navigation title would replace it.
        // L9A: no max on either axis — `.windowResizability(.contentSize)` derives the
        // window's resize limits from this frame, so an unset max is what lets the user
        // drag the window as large as they like. The ideal is only the opening size.
        .frame(
            minWidth: Self.minimumWindowWidth,
            idealWidth: Self.windowWidth,
            minHeight: Self.minimumWindowHeight,
            idealHeight: frameHeightOverride ?? Self.windowHeight
        )
        .onAppear { loadPreferences() }
        #if PACEMARK_BENCH
        // The bench uses the same selection update as the sidebar.
        .onReceive(NotificationCenter.default.publisher(for: BenchSettingsSeam.selectPane)) { note in
            guard let request = note.object as? BenchSettingsSeam.Request else { return }
            navigation.select(request.pane, instantly: request.instant)
        }
        #endif
        .background {
            if hasVisitedAccounts {
                ClaudeDuplicateLoginScan(store: store, labels: $duplicateLoginLabels)
            }
        }
        .onChange(of: navigation.pane, initial: true) { _, newValue in
            if newValue == .accounts { hasVisitedAccounts = true }
        }
        .builtInSignInConfirmation()
    }

    /// macOS can hand a sidebar `List` a nil selection (⌘-click deselect, or a rebuild
    /// mid-transition). Dropping to no pane would blank the detail column, so a nil is
    /// ignored and the last real destination stays selected.
    private var sidebarBinding: Binding<SettingsPane?> {
        Binding(
            get: { navigation.pane },
            set: { newValue in
                guard let newValue else { return }
                // KB1: arrowing through the sidebar swaps panes instantly. Set in the same
                // update as the selection, because the transition is read for both panes then.
                navigation.select(newValue, instantly: PacemarkMotion.isKeyboardInitiated)
            }
        )
    }

    /// M6B: 120ms opacity-only dissolve between destinations. Nothing travels — a pane is a
    /// different room, not the same content moving — and the sidebar's native selection
    /// highlight is left alone. The `ZStack` is what makes the `.id` swap a transition
    /// rather than a hard cut: it is the stable container the outgoing and incoming panes
    /// overlap inside, the same shape as the Menu Bar pane's `preview` strip (MS2).
    /// Panes stay stateless (KTD3), so nothing is lost when one is rebuilt.
    ///
    /// SM2 (2026-09-22): the symmetric 120ms dissolve overlapped two dense rooms at half
    /// opacity each, which read as a double exposure rather than a room change. The exit is
    /// now 80ms and the entrance 200ms out of a 3pt blur (Emil's blur-bridge), so the eye
    /// sees one pane resolve instead of two crossing. Still nothing travels (M6B).
    private var detailColumn: some View {
        ZStack(alignment: .topLeading) {
            detail
                .id(navigation.pane)
                // KB1: a transition's attached animation plays even inside `disablesAnimations`.
                .transition(navigation.paneSwitchIsInstant ? .identity : .settingsPane(reduceMotion: reduceMotion))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        .animation(
            navigation.paneSwitchIsInstant
                ? nil
                : PacemarkMotion.resolved(PacemarkMotion.paneIn, .crossfade, reduceMotion: reduceMotion),
            value: navigation.pane
        )
    }

    @ViewBuilder private var detail: some View {
        switch navigation.pane {
        case .general:
            GeneralSettingsPane(
                intervalMinutes: $intervalMinutes,
                launchAtLogin: $launchAtLogin,
                softwareUpdates: softwareUpdates,
                store: store,
                onIntervalChange: { newValue in
                    preferences.pollIntervalMinutes = newValue
                    store.reschedulePolling()
                },
                onLaunchAtLoginChange: { newValue in
                    try? launchControl.setEnabled(newValue)
                }
            )
        case .appearance:
            PopoverSettingsPane(store: store)
        case .menuBar:
            MenuBarSettingsPane(store: store, onOpenAccounts: {
                navigation.select(.accounts, instantly: false)
            })
        case .warmUp:
            WarmUpSettingsTile(store: store)
        case .expiringResets:
            ExpiringResetsSettingsPane(store: store, onOpenAccounts: {
                navigation.select(.accounts, instantly: false)
            })
        case .notifications:
            NotificationsSettingsPane(
                store: store,
                latenessMinutes: reminderLatenessMinutes,
                callouts: callouts
            )
        case .accounts:
            AccountsSettingsPane(
                store: store,
                duplicateLoginLabels: duplicateLoginLabels,
                surfaceBinding: surfaceBinding
            )
        case .apiSpend:
            APISpendSettingsPane(
                store: store,
                apiSpendPeriod: $apiSpendPeriod,
                surfaceBinding: surfaceBinding
            )
        case .about:
            AboutSettingsPane(store: store)
        }
    }

    private var reminderLatenessMinutes: Int {
        PollCadencePresentation.slowestEffectiveMinutes(
            store.registeredProviderOrder.compactMap { store.pollCadences[$0] },
            chosenInterval: LaneSchedule.chosenInterval(minutes: intervalMinutes)
        )
    }

    // MARK: - Shared bindings

    private func surfaceBinding(_ surface: UsageSurface) -> Binding<Bool> {
        Binding(
            get: { store.isSurfaceEnabled(surface) },
            set: { newValue in
                withAnimation(
                    PacemarkMotion.resolved(Self.settleAnimation, .movement, reduceMotion: reduceMotion)
                ) {
                    store.setSurfaceEnabled(newValue, for: surface)
                }
                if surface.isSubscription {
                    // KTD11 (2026-09-19 polling plan): wake only this provider's now-due
                    // accounts. A full `refreshNow()` here marked every other provider's
                    // accounts due too, which at the account envelope is the very sweep the
                    // per-account scheduler removes.
                    store.dispatchDueNow(for: surface.providerID)
                } else {
                    store.refreshAPISpendNow()
                }
            }
        )
    }

    private func loadPreferences() {
        intervalMinutes = preferences.pollIntervalMinutes
        apiSpendPeriod = store.apiSpendPeriod
        launchAtLogin = launchControl.isEnabled
    }

}

/// KTD3's duplicate-login scan, in a view of its own (DL1, 2026-10-03 perf bench). Its
/// fingerprint reads every Claude snapshot; computed in `SettingsView.body`, it made each
/// Claude refresh re-render the whole window and its open pane once Accounts had been
/// visited. Here a refresh re-runs only this empty view, and the root re-renders only when
/// the badges themselves change.
private struct ClaudeDuplicateLoginScan: View {
    let store: UsageStore
    @Binding var labels: [AccountKey: String]

    var body: some View {
        let _ = BenchCounters.hit("ClaudeDuplicateLoginScan")
        Color.clear
            .accessibilityHidden(true)
            .task(id: fingerprint) {
                let accounts = store.accounts(for: .claude).map { account in
                    var displayed = account
                    displayed.label = store.desktopAccountName(for: account)
                    return displayed
                }
                let identities = Dictionary(uniqueKeysWithValues: accounts.compactMap { account in
                    guard let identity = store.snapshot(for: account.key).identity?.identity else { return nil as (AccountID, AccountIdentity)? }
                    return (account.id, identity)
                })
                let detector = ClaudeDuplicateLoginDetector(readIdentity: { identities[$0] })
                labels = detector.duplicateLabels(for: accounts, mergedAway: store.displayProjection(for: .claude).mergeMap)
            }
    }

    private var fingerprint: String {
        let mergedAway = store.displayProjection(for: .claude).mergeMap
        return store.accounts(for: .claude)
            .map { account in
                let snapshot = store.snapshot(for: account.key)
                let merged = mergedAway[account.key] == nil ? "" : ":merged"
                return "\(account.id.raw):\(store.desktopAccountName(for: account)):\(snapshot.identity?.identity?.digest ?? "")\(merged)"
            }
            .joined(separator: "|")
    }
}

// (RenewalDateField removed — plan-renewal dates were cut from all UI in the
// Jul 2026 density audit; `Preferences.renewalDate` remains for stored data.)

/// The scene and sidebar share a selection so a deep link can set the pane before the
/// Settings window lays out its first frame.
@MainActor
@Observable
final class SettingsNavigation {
    enum OpenAction: Equatable {
        case start(UUID)
        case focus
        case coalesce
    }

    private enum WindowPhase: Equatable {
        case idle
        case opening(UUID)
        case closing(UUID)
    }

    private(set) var pane: SettingsPane
    private(set) var paneSwitchIsInstant = true
    @ObservationIgnored private var windowPhase = WindowPhase.idle

    init(pane: SettingsPane = .general) {
        self.pane = pane
    }

    func open(pane requestedPane: SettingsPane?, windowIsOpen: Bool) -> OpenAction {
        switch windowPhase {
        case .opening:
            if let requestedPane { select(requestedPane, instantly: true) }
            return .coalesce
        case .idle where windowIsOpen:
            if let requestedPane { select(requestedPane, instantly: false) }
            return .focus
        case .idle, .closing:
            let request = UUID()
            windowPhase = .opening(request)
            select(requestedPane ?? .general, instantly: true)
            return .start(request)
        }
    }

    func isOpening(_ request: UUID) -> Bool {
        windowPhase == .opening(request)
    }

    func finishOpening(_ request: UUID) {
        if isOpening(request) { windowPhase = .idle }
    }

    func beginClosing() -> UUID {
        let request = UUID()
        windowPhase = .closing(request)
        return request
    }

    func finishClosing(_ request: UUID, windowIsVisible: Bool) -> Bool {
        guard windowPhase == .closing(request) else { return false }
        windowPhase = .idle
        // The Window menu opens the scene directly. Reset its selection once the old
        // window is hidden so that opening through the menu starts on General too.
        guard !windowIsVisible else { return false }
        select(.general, instantly: true)
        return true
    }

    func select(_ pane: SettingsPane, instantly: Bool) {
        paneSwitchIsInstant = instantly
        self.pane = pane
    }
}
