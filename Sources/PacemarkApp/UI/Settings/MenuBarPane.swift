#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct MenuBarSettingsPane: View {
    let store: UsageStore
    var labelFocus: SettingsNavigation.MenuBarLabelFocus?
    var onOpenAccounts: () -> Void = {}
    @Environment(\.menuBarOverflow) private var overflow
    @Environment(\.separateMenuBarController) private var separateController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.loadingDate) private var pinnedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredAccount: AccountKey?
    @AccessibilityFocusState private var metersFocused: Bool
    @State private var editedTuning: MenuBarMeterTuning?
    private var controls = MenuBarMeterControls()

    var body: some View {
        let _ = BenchCounters.hit("MenuBarSettingsPane")
        let savedTuning = controls.tuning
        let tuning = editedTuning ?? savedTuning
        let date = pinnedDate ?? Date()
        let presentation = store.usesSeparateMenuBarItems ? .full : overflow?.reportedPresentation ?? .full
        ScrollViewReader { scroll in
            SettingsPaneScaffold(SettingsPane.menuBar.label) {
                VStack(alignment: .leading, spacing: .zero) {
                    MenuBarPreviewStrip(
                        store: store, date: date, tuning: tuning, highlightedAccount: hoveredAccount, presentation: presentation,
                        previewAppearance: pinnedDate == nil ? nil : scheme,
                        onShowFewerMeters: {
                            scroll.scrollTo("menuBar.meters", anchor: .top)
                            metersFocused = true
                        }
                    )
                    // The anchor is the normal inter-card gap, so the table gets that
                    // same breathing room when scrolled to the top.
                    Color.clear
                        .frame(height: PDS.Space.l)
                        .id("menuBar.meters")
                        .accessibilityHidden(true)
                    MenuBarMeterTable(store: store, tuning: tuning, date: date, hoveredAccount: $hoveredAccount,
                                      onOpenAccounts: onOpenAccounts, modeFocused: $metersFocused, labelFocus: labelFocus)
                }
                .onChange(of: labelFocus, initial: true) { _, focus in
                    if let focus { scroll.scrollTo(focus.account, anchor: .center) }
                }
                MenuBarStyleTile(tuning: tuningBinding,
                                 showLabels: Binding(get: { store.showMenuBarLabels }, set: { store.showMenuBarLabels = $0 }))
            }
        }
        .onChange(of: savedTuning) { _, _ in editedTuning = nil }
        .task(id: store.usesSeparateMenuBarItems) {
            guard store.usesSeparateMenuBarItems, let separateController else { return }
            while !Task.isCancelled {
                await separateController.refreshVisibleOrder()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: store.showMenuBarLabels)
    }

    private var tuningBinding: Binding<MenuBarMeterTuning> {
        Binding(get: { editedTuning ?? controls.tuning }, set: { updated in
            let previous = editedTuning ?? controls.tuning
            // Both views draw the edit in this transaction, even with in-memory demo defaults.
            editedTuning = updated
            controls.saveChanges(from: previous, to: updated)
        })
    }
}
