#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

extension EnvironmentValues {
    @Entry var settingsCardContentWidth = SettingsPaneScaffold<EmptyView>.cardContentWidth(
        in: SettingsView.minimumWindowWidth - SettingsView.sidebarWidth - PDS.Metrics.dividerSlot
    )
}

/// Shared detail-column chrome: the pane title, then its tiles, inside a scroll view that
/// fills the fixed window frame. KTD2 — the outer frame is fixed, so the scroll view is
/// pinned to `.infinity` rather than relying on ideal sizes (see
/// `docs/solutions/popover-scrollview-zero-height.md`).
struct SettingsPaneScaffold<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let _ = BenchCounters.hit("SettingsPaneScaffold")
        GeometryReader { geometry in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PDS.Space.l) {
                    Text(title)
                        .font(PDS.Typography.paneTitle)
                        .kerning(SettingsType.paneTitleKerning)
                        .accessibilityAddTraits(.isHeader)
                    content
                }
                .padding(PDS.Space.xl)
                .frame(maxWidth: SettingsView.detailContentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("settings.scroll")
            .scrollIndicators(.automatic)
            .environment(\.settingsCardContentWidth, Self.cardContentWidth(in: geometry.size.width))
            .environment(\.pdsSettingsCardInsets, true)
        }
    }

    nonisolated static func cardContentWidth(in detailWidth: CGFloat) -> CGFloat {
        max(0, min(detailWidth, SettingsView.detailContentMaxWidth)
            - 2 * (PDS.Space.xl + PDS.Metrics.cardHorizontalInset))
    }
}
// MARK: - Accounts

/// R9/KD7: one room per provider. The old "Subscription Usage" tile is gone — each
/// provider's on/off switch now rides its own group header in `AccountsSettingsTile`,
/// next to the accounts it governs, and its two display preferences moved to Appearance
/// in U3.
struct AccountsSettingsPane: View {
    let store: UsageStore
    let duplicateLoginLabels: [AccountKey: String]
    let surfaceBinding: (UsageSurface) -> Binding<Bool>

    var body: some View {
        let _ = BenchCounters.hit("AccountsSettingsPane")
        SettingsPaneScaffold(SettingsPane.accounts.label) {
            AccountsSettingsTile(
                store: store,
                duplicateLoginLabels: duplicateLoginLabels,
                surfaceBinding: surfaceBinding
            )
        }
    }
}
