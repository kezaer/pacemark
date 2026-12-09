#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct PopoverSettingsPane: View {
    let store: UsageStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.loadingDate) private var pinnedDate
    @Environment(\.displayScale) private var displayScale
    private let fixture = SettingsPreviewFixtures()

    var body: some View {
        let _ = BenchCounters.hit("PopoverSettingsPane")
        SettingsPaneScaffold(SettingsPane.appearance.label) {
            SettingsLedgerTile("Preview") { preview.pdsOpticalBox().frame(maxWidth: .infinity) }
            windowVisibility
            summaryTiles
            SettingsLedgerTile("Account display") {
                numbers.padding(.vertical, PDS.Space.s)
                PDSSwatchGroup("Long lists") {
                    longLists
                }.padding(.vertical, PDS.Space.s)
            }
        }
    }

    private var windowVisibility: some View {
        let now = pinnedDate ?? .now
        let accounts = store.providerOrder.flatMap { provider in
            store.displayAccounts(for: provider).compactMap { row -> (DisplayAccount, [LedgerRowRecipe.Window])? in
                let recipe = LedgerRowRecipe(snapshot: store.appDisplaySnapshot(for: row.key),
                                             percentageMode: store.usagePercentageMode, now: now)
                return recipe.windows.isEmpty ? nil : (row, recipe.windows)
            }
        }
        let columns = Self.limitTracks(labels: accounts.flatMap { $0.1.map(\.detailLabel) }, scale: displayScale)
        return SettingsLedgerTile("Limits") {
            if accounts.isEmpty {
                SettingsLedgerHelp("Limits appear here after the first reading.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                PDSSettingsTable(columns: columns) {
                    SettingsTableHeading("Account")
                        .padding(.leading, LedgerMetrics.accountNameInset)
                        .pdsColumnGuide("pds.heading.text.account")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pdsSettingsTableHeadingColumn(SettingsTableColumn.account.rawValue)
                    SettingsTableHeading("Limit")
                        .pdsColumnGuide("pds.heading.text.window")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pdsSettingsTableHeadingColumn(SettingsTableColumn.limit.rawValue)
                    SettingsTableHeading("Show in popover")
                        .frame(maxWidth: .infinity)
                        .pdsSettingsTableHeadingColumn(SettingsTableColumn.visibility.rawValue)
                    SettingsTableHeading("Color by pace")
                        .frame(maxWidth: .infinity)
                        .pdsSettingsTableHeadingColumn(SettingsTableColumn.paceColor.rawValue)
                } rows: { columns in
                    ForEach(accounts, id: \.0.key) { account, windows in
                        let kinds = windows.map(\.value.window.kind)
                        ForEach(windows, id: \.value.window.kind.persistentID) { window in
                            windowRow(account, window: window, kinds: kinds, columns: columns)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("popoverSettings.windows")
    }

    static func limitTracks(labels: [String], scale: CGFloat) -> SettingsTableTracks {
        SettingsTableTracks(columns: [
            .init(.account, .elideWithReveal(minimum: SettingsTableText.identityMinimum)),
            .init(.limit, SettingsTableText.wrapping(labels, heading: "Limit", text: SettingsTableText.caption)),
            .init(.visibility, .required(max(PDS.Metrics.control, SettingsTableText.heading.width("Show in popover")))),
            .init(.paceColor, .required(max(PDS.Metrics.control, SettingsTableText.heading.width("Color by pace"))))
        ], spacing: PDS.Space.s, scale: scale, expanding: .account)
    }

    private func windowRow(_ account: DisplayAccount, window: LedgerRowRecipe.Window, kinds: [WindowKind],
                           columns: SettingsTableTracks) -> some View {
        let key = account.key
        let title = store.desktopAccountName(for: account.account)
        let brand = store.subscriptionPresentation(for: key.providerID)
        let windowID = window.value.window.kind.persistentID
        let name = "\(brand.name), \(title), \(window.spokenLabel)"
        return PDSSettingsTableRow(columns: columns) {
            HStack(spacing: LedgerMetrics.nameGap) {
                ProviderLogoView(providerID: key.providerID, size: PDS.Metrics.providerMark, glyph: brand.glyph)
                Text(title).font(PopoverLedgerType.name).lineLimit(1)
                    .pdsColumnGuide("pds.cell.text.account")
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(brand.name), \(title)")
            .pdsHoverTip("\(brand.name) · \(title)")
            .frame(maxWidth: .infinity, alignment: .leading)
            .pdsSettingsTableCellColumn(SettingsTableColumn.account.rawValue)
            Text(window.detailLabel).font(PopoverLedgerType.sentence)
                .fixedSize(horizontal: false, vertical: true)
                .pdsHoverTip(window.spokenLabel).pdsColumnGuide("pds.cell.text.window")
                .frame(maxWidth: .infinity, alignment: .leading)
                .pdsSettingsTableCellColumn(SettingsTableColumn.limit.rawValue)
            PDSCheckboxCell("Show \(name) in popover", isOn: Binding(
                get: { !store.hiddenPopoverWindowIDs(for: key).contains(windowID) },
                set: { store.setPopoverWindowShown($0, for: key, windowID: windowID) }
            ))
            .accessibilityIdentifier("popoverSettings.show.\(key.description).\(windowID)")
            .pdsOpticalBox()
            .frame(maxWidth: .infinity)
            .pdsSettingsTableCellColumn(SettingsTableColumn.visibility.rawValue)
            let kind = window.value.window.kind
            PDSCheckboxCell("Color \(name) by pace", isOn: Binding(
                get: { store.colorsPopoverWindowByPace(for: key, kind: kind, among: kinds) },
                set: { store.setPopoverWindowColorsByPace($0, for: key, kind: kind, among: kinds) }
            ))
            .accessibilityIdentifier("popoverSettings.paceColor.\(key.description).\(windowID)")
            .pdsHoverTip("Off: this limit always draws in neutral, whatever its pace")
            .pdsOpticalBox()
            .frame(maxWidth: .infinity)
            .pdsSettingsTableCellColumn(SettingsTableColumn.paceColor.rawValue)
        }
        .frame(minHeight: PDS.Metrics.row)
    }

    private var summarySlot1: PopoverSummarySlot {
        get { store.popoverSummarySlot1 }
        nonmutating set {
            store.popoverSummarySlot2 = summarySlot1.otherSlot(afterSelecting: newValue, opposite: summarySlot2)
            store.popoverSummarySlot1 = newValue
        }
    }

    private var summarySlot2: PopoverSummarySlot {
        get { store.popoverSummarySlot2 }
        nonmutating set {
            store.popoverSummarySlot1 = summarySlot2.otherSlot(afterSelecting: newValue, opposite: summarySlot1)
            store.popoverSummarySlot2 = newValue
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: CGFloat(LedgerMetrics.columns.cardGap)) {
            ForEach(fixture.providerOrder, id: \.self) { provider in
                LedgerSectionView(provider: provider, name: provider.displayName,
                                  entries: fixture.entries.filter { $0.account.providerID == provider },
                                  fragment: nil, capability: nil, percentageMode: store.usagePercentageMode,
                                  now: fixture.now, paceTolerance: store.paceTolerance)
            }
        }
        .frame(width: CGFloat(LedgerMetrics.columns.columnWidth))
        .padding(PDS.Space.s)
        .overlay {
            // An extra wash beneath the sample cards makes the dark usage numerals harder to read.
            RoundedRectangle(cornerRadius: PDS.Radius.card).strokeBorder(PDS.Ink.cardStroke)
        }
        .environment(\.accountTitleInk, store.accountTitleInk)
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Popover preview")
    }

    private var numbers: some View {
        let percentage = Binding(get: { store.usagePercentageMode }, set: store.setUsagePercentageMode)
        return PDSSwatchGroup("Percentages") {
            HStack(spacing: PDS.Space.s) {
                ForEach(UsagePercentageMode.allCases) { mode in
                    swatch(mode == .used ? "What’s used" : "What’s left", value: mode, selection: percentage) {
                        percentageSample(mode)
                    }
                }
            }
            .settingsSelectionGroup(value: percentage.wrappedValue)
            .padding(.bottom, PDS.Space.xs)
        }
    }

    @ViewBuilder
    private func percentageSample(_ mode: UsagePercentageMode) -> some View {
        if let window = fixture.entries
            .first(where: { $0.account.providerID == .codex })?.snapshot.windows.first(where: { $0.kind == .weekly }),
           // R7: through the shared eligibility, like every meter.
           let pace = PaceEligibility.pace(for: window, now: fixture.now, paceTolerance: store.paceTolerance) {
            let reading = UsageMeterReading(window: window)
            HStack(spacing: PDS.Space.xs) {
                LedgerPaceBar(remaining: pace.remaining, pace: pace, severity: reading.severity ?? .healthy,
                              width: 32, mode: mode)
                Text("\(reading.roundedPercentage(for: mode) ?? 0)%")
                    .font(PopoverLedgerType.value).fixedSize()
                    .foregroundStyle(LedgerInk.usage(pace, fallback: reading.severity, scheme: scheme,
                                                     paceColors: store.paceColors))
                Text(mode == .used ? "Used" : "Left").font(PopoverLedgerType.unit)
            }
        }
    }

    /// Align each picker with the summary tile it controls.
    private var summaryTiles: some View {
        SettingsLedgerTile("Summary tiles") {
            VStack(alignment: .leading, spacing: PDS.Space.s) {
                summaryPreview.frame(height: summarySlot1 == .off && summarySlot2 == .off ? PDS.Metrics.row : LedgerMetrics.summaryHeight)
                LedgerSummaryColumns {
                    summarySlot("First tile", slot: Binding(get: { summarySlot1 }, set: { summarySlot1 = $0 }))
                    summarySlot("Second tile", slot: Binding(get: { summarySlot2 }, set: { summarySlot2 = $0 }))
                }
                .padding(.vertical, PDS.Space.xs)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, PDS.Space.s)
        }
    }

    private var longLists: some View {
        let expands = Binding(get: { store.expandAccountsHorizontally }, set: store.setExpandAccountsHorizontally)
        return Group {
            HStack(spacing: PDS.Space.s) {
                swatch("Two columns", value: true, selection: expands) {
                    Image(systemName: "rectangle.split.2x1")
                }
                swatch("Scroll", value: false, selection: expands) {
                    Image(systemName: "rectangle.portrait")
                }
            }
            .settingsSelectionGroup(value: expands.wrappedValue)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("appearance.longLists")
            .padding(.bottom, PDS.Space.xs)
        }
    }

    private func swatch<Value: Hashable, Art: View>(
        _ label: String, value: Value, selection: Binding<Value>, @ViewBuilder art: () -> Art
    ) -> some View {
        Button {
            selection.wrappedValue = value
        } label: {
            VStack(spacing: PDS.Space.xs) {
                art()
                    .padding(.horizontal, PDS.Space.s)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: PDS.Radius.control))
                Text(label).font(SettingsType.swatchLabel).lineLimit(1)
            }
            .padding(PDS.Space.s)
            .selectionChrome(isSelected: selection.wrappedValue == value)
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(selection.wrappedValue == value ? [.isSelected] : [])
        .buttonStyle(SettingsSwatchButtonStyle())
        .frame(width: 142)
    }

    private func summarySlot(_ label: String, slot: Binding<PopoverSummarySlot>) -> some View {
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            PDSSectionHeader(label)
            SummarySlotPicker(label: label, selection: slot)
                .pdsOpticalBox()
                .frame(maxWidth: .infinity)
        }
    }

    private var summaryPreview: some View {
        let slots = [summarySlot1, summarySlot2].filter { $0 != .off }
        let now = pinnedDate ?? .now
        let recipe = PopoverSummaryRecipe(slots: slots, candidates: store.popoverSummaryCandidates(at: now),
                                          spend: store.apiSpendProviderOrder.map { store.apiSpendSnapshot(for: $0) },
                                          now: now, paceTolerance: store.paceTolerance)
        return Group {
            if slots.isEmpty {
                PDSHelpText("No summary tiles").frame(maxWidth: .infinity)
            } else {
                LedgerSummaryColumns(count: slots.count) {
                    ForEach(slots) { slot in
                        if let tile = recipe.tiles.first(where: { $0.slot == slot }) {
                            LedgerSummaryTile(tile: tile, period: store.apiSpendPeriod,
                                              mode: store.usagePercentageMode, now: now)
                        } else {
                            PDSCard(slot == .tightest ? "Tightest" : slot.label, accessory: { EmptyView() }) {
                                PDSHelpText("No data yet")
                                    .frame(maxHeight: .infinity, alignment: .leading)
                            }
                            .environment(\.pdsSettingsCardInsets, false)
                            .frame(height: LedgerMetrics.summaryHeight)
                        }
                    }
                }
            }
        }
        .id(slots)
        // A slot edit can halve a bar’s width in one layout pass. Keep the sample
        // and the menu selections together while SwiftUI dismisses the menu.
        .transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        }
        .accessibilityIdentifier("summary.preview")
    }
}

/// NSPopUpButton accepts the width proposed by its grid column. SwiftUI's
/// bordered menu picker otherwise caps the native control at its intrinsic width.
private struct SummarySlotPicker: NSViewRepresentable {
    let label: String
    @Binding var selection: PopoverSummarySlot

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        button.addItems(withTitles: PopoverSummarySlot.allCases.map(\.label))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectSlot(_:))
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier("summary.\(label)")
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        button.selectItem(withTitle: selection.label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: nsView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor final class Coordinator {
        var selection: Binding<PopoverSummarySlot>
        init(selection: Binding<PopoverSummarySlot>) { self.selection = selection }
        @objc func selectSlot(_ button: NSPopUpButton) {
            let slots = PopoverSummarySlot.allCases
            if slots.indices.contains(button.indexOfSelectedItem) {
                selection.wrappedValue = slots[button.indexOfSelectedItem]
            }
        }
    }
}
