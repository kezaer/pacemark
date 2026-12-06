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
                        .accessibilityIdentifier("settings.paneTitle")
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
struct AccountsSettingsPane: View {
    let store: UsageStore
    let duplicateLoginLabels: [AccountKey: String]
    let surfaceBinding: (UsageSurface) -> Binding<Bool>
    @Binding var refreshInterval: Int

    var body: some View {
        let _ = BenchCounters.hit("AccountsSettingsPane")
        SettingsPaneScaffold(SettingsPane.accounts.label) {
            AccountsSettingsTile(
                store: store,
                duplicateLoginLabels: duplicateLoginLabels,
                surfaceBinding: surfaceBinding
            )
            AccountRefreshTile(store: store, refreshInterval: $refreshInterval)
        }
    }
}

private struct AccountRefreshTile: View {
    let store: UsageStore
    @Binding var refreshInterval: Int

    @Environment(\.settingsCardContentWidth) private var contentWidth
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let slower = PollCadencePresentation.effectiveIntervals(
            for: store.providerOrder, cadences: store.pollCadences
        )
        SettingsLedgerTile("Background activity") {
            let bounds = Preferences.minimumIntervalMinutes...Preferences.maximumIntervalMinutes
            PDSPickerRow("Refresh every", help: "Choose an interval from \(bounds.lowerBound) to \(bounds.upperBound) minutes.") {
                PDSNumberField("Refresh every", unit: "min", value: $refreshInterval,
                               in: bounds, identifier: "accounts.refreshInterval")
            }
            if !slower.isEmpty {
                cadenceTable(slower)
                SettingsLedgerHelp("Providers read through a CLI take turns, so when one has many accounts, Pacemark reads each of them less often than you chose.")
                    .padding(.vertical, PDS.Space.xs)
            }
        }
    }

    private enum CadenceColumn { case provider, interval }

    private func cadenceTable(_ rows: [PollCadencePresentation.EffectiveInterval]) -> some View {
        let valueFont = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold))
        let values = rows.map { "Every \($0.minutes)\u{00A0}min" }
        let valueWidth = values.map { valueFont.width($0) }.reduce(SettingsTableText.heading.width("Effective interval"), max)
        let plan = PDSFittedColumns<CadenceColumn>(columns: [
            .init(.provider, .elideWithReveal(minimum: SettingsTableText.identityMinimum)),
            .init(.interval, .required(valueWidth), alignment: .trailing)
        ], spacing: PDS.Space.s, scale: displayScale, expanding: .provider).resolve(width: contentWidth)
        return VStack(spacing: .zero) {
            PDSFittedRow(plan: plan, primaryHeight: PDS.Metrics.rowCompact) {
                SettingsTableHeading("Provider").pdsFittedColumn(CadenceColumn.provider)
                SettingsTableHeading("Effective interval").pdsFittedColumn(CadenceColumn.interval)
            }
            PDSTableRows(followsHeadings: true) {
                ForEach(rows, id: \.providerID) { row in
                    let brand = store.subscriptionPresentation(for: row.providerID)
                    let name = brand.name
                    PDSFittedRow(plan: plan, primaryHeight: PDS.Metrics.row) {
                        HStack(spacing: PDS.Space.xs) {
                            ProviderLogoView(providerID: row.providerID, size: PDS.Metrics.providerMark, glyph: brand.glyph)
                            Text(name).font(PDS.Typography.body).lineLimit(1)
                        }
                        .help(name)
                        .accessibilityLabel(name)
                        .pdsFittedColumn(CadenceColumn.provider)

                        Text("Every \(row.minutes)\u{00A0}min")
                            .font(PopoverLedgerType.value)
                            .fixedSize()
                            .pdsFittedColumn(CadenceColumn.interval)
                    }
                }
            }
        }
        .pdsTableStart()
    }
}

struct PaceSettingsPane: View {
    let store: UsageStore
    @Environment(\.loadingDate) private var pinnedDate
    private var controls = MenuBarMeterControls()

    var body: some View {
        let _ = BenchCounters.hit("PaceSettingsPane")
        SettingsPaneScaffold(SettingsPane.pace.label) {
            MenuBarMeterLegend(
                tuning: controls.tuning, date: pinnedDate ?? Date(), tolerance: store.paceTolerance,
                linked: store.paceSettings.linked
            )
            PaceToleranceSettingsTile(
                settings: Binding(get: { store.paceSettings }, set: store.setPaceSettings)
            )
        }
    }
}
