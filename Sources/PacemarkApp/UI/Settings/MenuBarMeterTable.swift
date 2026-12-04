#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct MenuBarMeterTable: View {
    let store: UsageStore
    let tuning: MenuBarMeterTuning
    let date: Date
    @Binding var hoveredAccount: AccountKey?
    let onOpenAccounts: () -> Void
    var modeFocused: AccessibilityFocusState<Bool>.Binding
    var labelFocus: SettingsNavigation.MenuBarLabelFocus?

    @Environment(\.menuBarOverflow) private var overflow
    @Environment(\.separateMenuBarController) private var separateController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @GestureState private var drag: Drag?
    @State private var tableWidth: CGFloat?

    private typealias Column = MenuBarMeterColumns.Column
    private typealias Plan = MenuBarMeterColumns.Plan
    private typealias Limit = MenuBarMeterColumns.Limit

    private struct Meter {
        let row: MenuBarMeterResolver.ResolvedMeter
        let reading: MenuBarWindowResolver
        let name: String
        let limit: Limit?

        var key: AccountKey { row.key }

        func sizing(at date: Date) -> MenuBarMeterColumns.Content {
            MenuBarMeterColumns.Content(account: name, limit: limit, label: row.item.label,
                left: reading.selected?.value.displayedPercentage.map { "\($0)%" },
                resets: reading.selected?.visibleTime(at: date))
        }
    }

    private struct Drag {
        let key: AccountKey
        let offset: CGFloat
    }

    private var isCompact: Bool { !store.usesSeparateMenuBarItems && overflow?.reportedPresentation.usesCompactStrip == true }
    private var showLabelFields: Bool { store.showMenuBarLabels || labelFocus != nil }

    var body: some View {
        let scale = displayScale
        let rows = store.menuBarMeterRows
        let displayRows = store.usesSeparateMenuBarItems
            ? Self.rowsInMenuBarOrder(rows, visibleOrder: separateController?.visibleOrder ?? [])
            : rows
        let meters = displayRows.map { row in
            let reading = store.menuBarReading(for: row, at: date)
            return Meter(row: row, reading: reading, name: store.desktopAccountName(for: row.account.account),
                         limit: row.account.isRemembered ? nil : limitTitle(for: row, reading: reading))
        }
        let shown = meters.filter { $0.row.isShown }
        let hidden = meters.filter { !$0.row.isShown }
        let columns = MenuBarMeterColumns(rows: meters.map { $0.sizing(at: date) },
                                          showLabels: showLabelFields, scale: scale).columns
        let plan = columns.resolve(width: tableWidth ?? columns.minimumWidth(for: .compactStacked))
        let primaryHeight = primaryHeight(for: plan, meters: meters)
        SettingsLedgerTile(title: "Meters") {
            PDSSectionHeader(isCompact ? "Selected \(shown.count)" : "In menu bar \(shown.count)")
        } content: {
            PDSPickerRow("Show", help: store.menuBarMeterSelection.mode == .chosen
                ? "Shows the meters below, in this order." : "Shows only the account that will run out first.") {
                Picker("Show", selection: Binding(get: { store.menuBarMeterSelection.mode }, set: store.setMenuBarMode)) {
                    Text("Chosen meters").tag(MenuBarMeterSelection.Mode.chosen)
                    Text("Tightest only").tag(MenuBarMeterSelection.Mode.tightest)
                }
                .pdsSegmented()
                .accessibilityIdentifier("menuBar.mode")
                .accessibilityFocused(modeFocused)
                .fixedSize()
            }
            PDSToggleRow(title: "Separate menu bar items", help: "Experimental", isOn: Binding(
                get: { store.separateMenuBarItems }, set: { store.separateMenuBarItems = $0 }
            ))
            if store.usesSeparateMenuBarItems {
                PDSRow { PDSHelpText("Arrange meters by ⌘-dragging them in the menu bar") } trailing: { EmptyView() }
            }
            VStack(alignment: .leading, spacing: .zero) {
                headings(plan)
                if shown.isEmpty {
                    HStack {
                        if store.usesSeparateMenuBarItems {
                            SettingsLedgerHelp("No meters are chosen.")
                        } else {
                            SettingsLedgerHelp(store.menuBarMeterSelection.mode == .chosen
                                ? "No meters. The menu bar shows the Pacemark mark." : "No meters are chosen.")
                        }
                        Spacer()
                        Button("Add Main Accounts", action: store.addMainMenuBarAccounts)
                            .buttonStyle(SetupChipButtonStyle(size: .small))
                            .fixedSize()
                            .disabled(!hidden.contains { !$0.row.account.isRemembered })
                    }
                    .padding(.vertical, PDS.Space.xs)
                } else if store.usesSeparateMenuBarItems {
                    PDSTableRows(followsHeadings: true) {
                        ForEach(shown, id: \.key) { meter in
                            meterRow(meter, plan: plan, primaryHeight: primaryHeight) { EmptyView() }
                        }
                    }
                } else {
                    shownRows(shown, plan: plan, primaryHeight: primaryHeight)
                }
                if !hidden.isEmpty {
                    PDSSectionHeader("Not shown \(hidden.count)")
                        .frame(height: LedgerMetrics.sectionHeaderHeight, alignment: .leading)
                    PDSTableRows {
                        ForEach(hidden, id: \.key) { meter in
                            meterRow(meter, plan: plan, primaryHeight: primaryHeight) { EmptyView() }
                        }
                    }
                }
                disabledProviders
            }
            .frame(minWidth: .zero, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                floor(proxy.size.width * scale) / scale
            } action: { tableWidth = $0 }
            .pdsTableStart()
            .opacity(store.menuBarMeterSelection.mode == .tightest ? 0.72 : 1)
        }
    }

    static func rowsInMenuBarOrder(
        _ rows: [MenuBarMeterResolver.ResolvedMeter], visibleOrder: [AccountKey]
    ) -> [MenuBarMeterResolver.ResolvedMeter] {
        let shownByAccount = Dictionary(uniqueKeysWithValues: rows.filter(\.isShown).map { ($0.key, $0) })
        let placed = visibleOrder.compactMap { shownByAccount[$0] }
        let placedAccounts = Set(placed.map(\.key))
        return placed + rows.filter { !placedAccounts.contains($0.key) }
    }

    private func headings(_ plan: Plan) -> some View {
        PDSFittedRow(plan: plan, primaryHeight: MenuBarMeterColumns.headingHeight) {
            columnTitle(.account)
                .pdsColumnGuide("pds.heading.text.account")
                .padding(.leading, LedgerMetrics.accountNameInset)
                .pdsFittedColumn(Column.account)
            columnTitle(.limit).pdsFittedColumn(Column.limit)
            if plan[.label]?.isStacked == false {
                columnTitle(.label).pdsFittedColumn(Column.label)
            }
            columnTitle(.left).pdsColumnGuide("pds.heading.number.left").pdsFittedColumn(Column.left)
            columnTitle(.resets).pdsColumnGuide("pds.heading.number.resets").pdsFittedColumn(Column.resets)
        }
    }

    private func columnTitle(_ column: Column) -> some View {
        Text(column.title).font(PDS.Typography.sectionLabel)
            .foregroundStyle(PDS.Ink.inkTertiary)
            .fixedSize()
    }

    private func primaryHeight(for plan: Plan, meters: [Meter]) -> CGFloat {
        guard plan.mode == .wrapped, let track = plan[.limit] else { return MenuBarMeterColumns.primaryHeight }
        let width = track.width - PDSFittedMenuMetrics.horizontalChrome
        let labelHeight = meters.compactMap(\.limit).map { limit in
            let title = limit.visible(width: track.width)
            return NSHostingController(rootView: Text(title).font(PopoverLedgerType.sentence))
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }.max() ?? 0
        return max(MenuBarMeterColumns.primaryHeight, ceil(labelHeight) + 2 * PDS.Space.s)
    }

    private func shownRows(_ rows: [Meter], plan: Plan, primaryHeight: CGFloat) -> some View {
        let rowHeight = primaryHeight + (plan.hasStackedTracks ? MenuBarMeterColumns.secondaryHeight : 0)
        let origin = drag.flatMap { drag in rows.firstIndex { $0.key == drag.key } }
        let offset = drag?.offset ?? 0
        let destination = origin.map { landing(from: $0, offset: offset, count: rows.count, rowHeight: rowHeight) }
        return MeterRowsLayout(height: rowHeight, dragOrigin: origin, destination: destination, offset: offset) {
            PDSTableRows(followsHeadings: true) {
                ForEach(Array(rows.enumerated()), id: \.element.key) { index, meter in
                    meterRow(meter, plan: plan, primaryHeight: primaryHeight) {
                        grip(for: meter.row, name: meter.name, index: index, count: rows.count,
                             rowHeight: rowHeight, primaryHeight: primaryHeight)
                    }
                    .zIndex(drag?.key == meter.key ? 1 : 0)
                }
            }
        }
    }

    private func landing(from origin: Int, offset: CGFloat, count: Int, rowHeight: CGFloat) -> Int {
        min(count - 1, max(0, origin + Int((offset / rowHeight).rounded())))
    }

    private func grip(for row: MenuBarMeterResolver.ResolvedMeter, name: String, index: Int, count: Int,
                      rowHeight: CGFloat, primaryHeight: CGFloat) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(PDS.Typography.smallControl)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .frame(width: MenuBarMeterColumns.grip, height: primaryHeight)
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global).updating($drag) { value, state, _ in
                state = Drag(key: row.key, offset: value.translation.height)
            }.onEnded { value in
                let destination = landing(from: index, offset: value.translation.height, count: count, rowHeight: rowHeight)
                store.moveMenuBarMeter(row.key, by: destination - index)
            })
            .focusable()
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                move(row.key, by: press.key == .upArrow ? -1 : 1, modifiers: press.modifiers)
            }
            .accessibilityLabel("Reorder \(name)")
            .accessibilityAction(named: "Move Up") { store.moveMenuBarMeter(row.key, by: -1) }
            .accessibilityAction(named: "Move Down") { store.moveMenuBarMeter(row.key, by: 1) }
            .help("Drag to reorder, or press Option-Command-Up Arrow or Option-Command-Down Arrow.")
    }

    private func move(_ key: AccountKey, by offset: Int, modifiers: EventModifiers) -> KeyPress.Result {
        guard modifiers.contains([.option, .command]) else { return .ignored }
        store.moveMenuBarMeter(key, by: offset)
        return .handled
    }

    private func meterRow<Grip: View>(
        _ meter: Meter, plan: Plan, primaryHeight: CGFloat, @ViewBuilder grip: () -> Grip
    ) -> some View {
        let row = meter.row
        return PDSFittedRow(plan: plan, primaryHeight: primaryHeight,
                            secondaryHeight: row.account.isRemembered ? 0 : MenuBarMeterColumns.secondaryHeight) {
            grip().pdsFittedColumn(Column.grip)
            // Keep the arc and mark proportions inside the specimen's own slot.
            MenuBarMeterGlyph(meter: store.menuBarMeter(for: row, reading: meter.reading),
                             tuning: tuning, reservesMinimumLogoSize: false)
                .frame(width: MenuBarMeterColumns.meter)
                .opacity(row.isShown ? 1 : 0.55)
                .pdsFittedColumn(Column.meter)
            accountCell(meter, width: plan[.account]?.width ?? 0).pdsFittedColumn(Column.account)
            if let limit = meter.limit, let track = plan[.limit] {
                windowMenu(for: meter, limit: limit, width: track.width)
                    .pdsFittedColumn(Column.limit)
                if plan[.label] != nil {
                    MenuBarMeterLabelField(value: row.item.label ?? "", accountLabel: meter.name,
                                           focusRequest: labelFocus?.account == row.key ? labelFocus?.request : nil) {
                        store.setMeterLabel($0 ?? "", for: row)
                    }
                    .pdsFittedColumn(Column.label)
                }
                percentage(meter.reading).pdsFittedColumn(Column.left)
                resetTime(meter.reading, width: plan[.resets]?.width ?? LedgerMetrics.resetWidth)
                    .pdsFittedColumn(Column.resets)
                Button {
                    store.setMenuBarShown(!row.isShown, for: row)
                } label: {
                    Image(systemName: row.isShown ? "minus.circle" : "plus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .help(row.isShown ? "Hide \(meter.name) from the menu bar" : "Show \(meter.name) in the menu bar")
                .accessibilityLabel(row.isShown ? "Hide \(meter.name) from the menu bar" : "Show \(meter.name) in the menu bar")
                .pdsFittedColumn(Column.action)
            } else if let track = plan[.limit] {
                SettingsLedgerHelp("Remembered · not shown in the menu bar")
                    .help("Remembered accounts never appear in the menu bar.")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: plan.width - track.x, alignment: .trailing)
                    .pdsFittedColumn(Column.limit)
            }
        }
        .id(row.key)
        .background {
            Rectangle().fill(.primary.opacity(hoveredAccount == row.key ? 0.05 : 0))
        }
        .onHover { inside in
            if inside { hoveredAccount = row.key }
            else if hoveredAccount == row.key { hoveredAccount = nil }
        }
    }

    private func accountCell(_ meter: Meter, width: CGFloat) -> some View {
        let visibleName = MenuBarMeterColumns.name.elided(meter.name, to: width - LedgerMetrics.accountNameInset)
        return HStack(spacing: LedgerMetrics.nameGap) {
            ProviderLogoView(providerID: meter.key.providerID, size: PDS.Metrics.providerMark)
            ViewThatFits(in: .horizontal) {
                if visibleName == meter.name,
                   let plan = PlanLabelPresentation.displayName(store.appDisplaySnapshot(for: meter.key).planLabel,
                                                                provider: meter.key.providerID) {
                    HStack(spacing: LedgerMetrics.nameGap) {
                        accountName(visibleName, full: meter.name)
                        LedgerChip(text: plan).pdsColumnGuide("pds.table.chip")
                    }.fixedSize()
                }
                accountName(visibleName, full: meter.name)
            }
        }
        .help("\(meter.key.providerID.displayName) · \(meter.name)")
    }

    private func accountName(_ visible: String, full: String) -> some View {
        Text(verbatim: visible)
            .font(PopoverLedgerType.name)
            .fixedSize()
            .accessibilityLabel(full)
            .pdsColumnGuide("pds.cell.text.account")
    }

    private func limitTitle(for row: MenuBarMeterResolver.ResolvedMeter, reading: MenuBarWindowResolver) -> Limit {
        switch row.item.window {
        case .auto:
            // Use the whole provider term, including any source display override.
            Limit(automaticName: reading.selected?.detailLabel)
        case .limit(let id):
            if let reported = reading.reportedLimit {
                Limit(reported.detailLabel + (reading.isMissingLimit ? " (unavailable)" : ""))
            } else {
                Limit((WindowKind(persistentID: id).map { kind in
                    AntigravityOtherModels.displayLabel(for: kind, showsOtherModels: store.showsAntigravityOtherModels) ?? kind.compactName
                } ?? "Limit") + " (not reported)")
            }
        }
    }

    private func windowMenu(for meter: Meter, limit: Limit, width: CGFloat) -> some View {
        let row = meter.row
        let reading = meter.reading
        let visible = limit.visible(width: width)
        let wraps = !Limit.fits(visible, width: width)
        return Menu {
            Button { store.setMenuBarWindow(.auto, for: row) } label: {
                Text(Limit.automatic)
                Text("Empties soonest at your pace")
            }
            if !reading.ledger.windows.isEmpty {
                Divider()
                ForEach(reading.ledger.windows, id: \.value.window.kind.persistentID) { cell in
                    Button(cell.detailLabel) {
                        store.setMenuBarWindow(.limit(cell.value.window.kind.persistentID), for: row)
                    }
                }
            }
        } label: {
            PDSFittedMenuLabel {
                Text(verbatim: visible)
                    .font(PopoverLedgerType.sentence)
                    .fixedSize(horizontal: !wraps, vertical: true)
            }
            .frame(width: width, alignment: .leading)
        }
        .pdsCellMenu()
        .help(limit.full)
        .accessibilityLabel("Limit for \(meter.name), \(limit.full)")
    }

    @ViewBuilder
    private func percentage(_ reading: MenuBarWindowResolver) -> some View {
        if let cell = reading.selected, let percentage = cell.value.displayedPercentage {
            Text("\(percentage)%")
                .font(PopoverLedgerType.value).fixedSize()
                .foregroundStyle(LedgerInk.reading(cell, scheme: scheme, paceColors: store.paceColors))
                .pdsColumnGuide("pds.cell.number.left")
                .accessibilityLabel(cell.isRetainedReading
                    ? "\(AccountHealth.lastReadingLabel), \(percentage) percent" : "\(percentage) percent")
                .ledgerHoverTip(cell.pace?.tier?.label)
        }
    }

    @ViewBuilder
    private func resetTime(_ reading: MenuBarWindowResolver, width: CGFloat) -> some View {
        // The usual reading shares the Ledger cell and its help. Very long ages
        // or countdowns can use the wider fitted track without narrowing the font.
        if let window = reading.selected, let label = window.visibleTime(at: date),
           MenuBarMeterColumns.time.width(label) > LedgerMetrics.resetWidth {
            let time = Text(label).font(PopoverLedgerType.countdown).fixedSize()
                .foregroundStyle(window.isDimmed ? PDS.Ink.disabledText : PDS.Ink.inkTertiary)
                .accessibilityLabel(window.spokenTime(at: date))
                .pdsColumnGuide("pds.cell.number.resets")
                .frame(width: width, alignment: .trailing)
            if window.isRetainedReading {
                time.ledgerHoverTip(reading.ledger.health.retainedReadingTip)
            } else {
                time.ledgerResetHelp(deadline: window.resetDeadline, window: window.value.window, now: date)
            }
        } else {
            LedgerReadingTimeCell(window: reading.selected, health: reading.ledger.health, now: date, showsBlankCell: true)
        }
    }

    @ViewBuilder
    private var disabledProviders: some View {
        let enabled = Set(store.providerOrder)
        let off = store.registeredProviderOrder.filter { !enabled.contains($0) }
        HStack(spacing: PDS.Space.s) {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                SettingsLedgerHelp("Hidden meters still show in the popover.")
                if !off.isEmpty {
                    SettingsLedgerHelp(off.map(\.displayName).formatted(.list(type: .and)) + (off.count == 1 ? " is off." : " are off."))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack(spacing: PDS.Space.s) {
                if !store.usesSeparateMenuBarItems {
                    Button("Reset Order", action: store.resetMenuBarOrder)
                        .buttonStyle(SetupChipButtonStyle(size: .small))
                        .disabled(store.menuBarMeterRows.filter(\.isShown).count < 2)
                }
                if !off.isEmpty {
                    Button("Turn On in Accounts", action: onOpenAccounts)
                        .buttonStyle(SetupChipButtonStyle(size: .small))
                }
            }
            .fixedSize()
        }
        .padding(.vertical, PDS.Space.xs)
    }
}

/// Layout owns the dragged row and its neighbors, so the drop lands at the same position as its preview.
private struct MeterRowsLayout: Layout {
    let height: CGFloat
    let dragOrigin: Int?
    let destination: Int?
    let offset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0,
               height: height * CGFloat(subviews.count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            var y = CGFloat(index) * height
            if let dragOrigin, let destination {
                if index == dragOrigin {
                    y = min(bounds.height - height, max(0, y + offset))
                } else if dragOrigin < index, index <= destination {
                    y -= height
                } else if destination <= index, index < dragOrigin {
                    y += height
                }
            }
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
        }
    }
}
