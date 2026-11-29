#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct MenuBarSettingsPane: View {
    let store: UsageStore
    var onOpenAccounts: () -> Void = {}
    @Environment(\.menuBarOverflow) private var overflow
    @Environment(\.colorScheme) private var scheme
    @Environment(\.loadingDate) private var pinnedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredAccount: AccountKey?
    @AccessibilityFocusState private var metersFocused: Bool
    private var controls = MenuBarMeterControls()

    var body: some View {
        let _ = BenchCounters.hit("MenuBarSettingsPane")
        let tuning = controls.tuning
        let date = pinnedDate ?? Date()
        let presentation = overflow?.presentation ?? .full
        ScrollViewReader { scroll in
            SettingsPaneScaffold(SettingsPane.menuBar.label, subtitle: "Which accounts the menu bar shows, and how each meter looks.") {
                MenuBarPreviewStrip(
                    meters: presentation.usesCompactStrip ? store.compactMenuBarMeters(at: date) : store.menuBarMeters(at: date),
                    tuning: tuning, highlightedAccount: hoveredAccount, presentation: presentation,
                    previewAppearance: pinnedDate == nil ? nil : scheme,
                    onShowFewerMeters: {
                        scroll.scrollTo("menuBar.meters", anchor: .top)
                        metersFocused = true
                    }
                )
                MenuBarMeterTable(store: store, tuning: tuning, date: date, hoveredAccount: $hoveredAccount,
                                  onOpenAccounts: onOpenAccounts, modeFocused: $metersFocused)
                    .id("menuBar.meters")
                MenuBarStyleTile(controls: controls, showLabels: Binding(get: { store.showMenuBarLabels }, set: { store.showMenuBarLabels = $0 }))
            }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: store.showMenuBarLabels)
    }
}
