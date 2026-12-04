#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct LedgerSummaryColumns<Content: View>: View {
    var count = 2
    var spacing = PDS.Space.s
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing), count: count)) {
            content()
        }
    }
}

struct LedgerSummaryStrip: View {
    let recipe: PopoverSummaryRecipe
    let period: APISpendPeriod
    let mode: UsagePercentageMode
    let now: Date
    var spacing = PDS.Space.s
    let onAccount: (AccountKey) -> Void
    let onSpend: () -> Void

    var body: some View {
        if !recipe.tiles.isEmpty {
            LedgerSummaryColumns(count: recipe.tiles.count, spacing: spacing) {
                ForEach(Array(recipe.tiles.enumerated()), id: \.offset) { _, tile in
                    Button {
                        switch tile {
                        case .tightest(let reading), .nextReset(let reading): onAccount(reading.candidate.key)
                        case .apiSpend: onSpend()
                        }
                    } label: {
                        LedgerSummaryTile(tile: tile, period: period, mode: mode, now: now)
                    }
                    .buttonStyle(LedgerTileButtonStyle())
                }
            }
        }
    }
}

struct LedgerSummaryTile: View {
    let tile: PopoverSummaryRecipe.Tile
    let period: APISpendPeriod
    let mode: UsagePercentageMode
    let now: Date
    @Environment(\.colorScheme) private var scheme
    @Environment(\.paceColors) private var paceColors

    var body: some View {
        switch tile {
        case .tightest(let reading), .nextReset(let reading):
            let window = reading.candidate.window
            let readingMode: UsagePercentageMode = tile.slot == .tightest ? mode : .remaining
            let amount = UsageMeterReading(window: window).roundedPercentage(for: readingMode)
            let unit = readingMode == .used ? "used" : "left"
            let spoken = [
                tile.slot == .tightest ? "Tightest" : tile.slot.label,
                reading.candidate.key.providerID.displayName, reading.candidate.title,
                window.displayLabel ?? window.kind.spokenName,
                amount.map { "\($0) percent \(unit)" } ?? "No reading", reading.pace.tier?.label.lowercased(),
                reading.countdown.map(Countdown.spokenReset) ?? "Reset time unavailable", reading.projection?.emptyLine
            ].compactMap { $0 }.joined(separator: ", ")
            card().accessibilityElement(children: .ignore).accessibilityLabel(spoken)
                .pdsHoverTip("\(reading.candidate.title)\n\(tile.slot == .tightest ? reading.tightestCaption : reading.nextResetCaption)")
        case .apiSpend(let snapshots):
            let amount = Self.spendAmount(snapshots)
            card(spendAmount: amount)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(tile.slot.label), \(period.label), \(amount ?? "Unavailable")")
        }
    }

    private func card(spendAmount: String? = nil) -> some View {
        PDSCard(rhythm: LedgerMetrics.summaryRhythm, accessory: { EmptyView() }) {
            VStack(alignment: .leading, spacing: .zero) {
                HStack(alignment: .firstTextBaseline, spacing: PDS.Space.xs) {
                    PDSSectionHeader(tile.slot == .tightest ? "Tightest" : tile.slot.label)
                        .fixedSize()
                        .ledgerFrame(.summaryHeading, in: tile.slot.rawValue)
                    Spacer(minLength: .zero)
                    switch tile {
                    case .tightest(let reading), .nextReset(let reading):
                        ProviderLogoView(providerID: reading.candidate.key.providerID, size: PDS.Metrics.rowMark)
                            .accessibilityLabel(reading.candidate.key.providerID.displayName)
                        Text(reading.candidate.title).lineLimit(1)
                            .truncationMode(.middle)
                    case .apiSpend:
                        ViewThatFits(in: .horizontal) {
                            Text(period.displayLabel(now: now)).fixedSize()
                            Text(period.label).fixedSize()
                        }
                    }
                }
                .font(PDS.Typography.sectionLabel)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .frame(height: LedgerMetrics.headingText.lineHeight)
                switch tile {
                case .tightest(let reading):
                    let window = reading.candidate.window
                    let amount = UsageMeterReading(window: window).roundedPercentage(for: mode)
                    let fallback = UsageMeterReading(window: window).severity
                    let ink = LedgerInk.usage(reading.pace, fallback: fallback, scheme: scheme,
                                              paceColors: paceColors, colorsHealthyValue: true)
                    value(amount.map { "\($0)%" }, unit: mode == .used ? "used" : "left", ink: ink)
                    paceBar(reading, mode: mode)
                    footnote(reading.tightestCaption, compact: reading.tightestDetail)
                        .ledgerResetHelp(deadline: window.resetSchedule.deadline, window: window, now: now)
                case .nextReset(let reading):
                    value(reading.countdown)
                        .ledgerResetHelp(deadline: reading.candidate.window.resetSchedule.deadline,
                                         window: reading.candidate.window, now: now)
                    paceBar(reading, mode: .remaining)
                    footnote(reading.nextResetCaption, compact: reading.nextResetDetail)
                case .apiSpend:
                    value(spendAmount)
                    Color.clear.frame(height: PDS.Space.s)
                    footnote(period.label)
                }
            }
            .frame(height: LedgerMetrics.summaryContentHeight)
        }
    }

    private func paceBar(_ reading: PopoverSummaryRecipe.Reading, mode: UsagePercentageMode) -> some View {
        GeometryReader { proxy in
            LedgerPaceBar(remaining: reading.pace.remaining, pace: reading.pace,
                          severity: UsageMeterReading(window: reading.candidate.window).severity ?? .healthy,
                          width: proxy.size.width, mode: mode)
                .frame(maxHeight: .infinity)
        }.frame(height: PDS.Space.s)
    }

    static func spendAmount(_ snapshots: [APISpendSnapshot]) -> String? {
        let periodRows = snapshots.filter { $0.kind == .periodSpend && $0.isLive }
        let currency = periodRows.first(where: { $0.amount != nil })?.currency
        let amounts = periodRows.filter { $0.currency == currency }.compactMap(\.amount).filter(\.isFinite)
        guard Set(periodRows.compactMap(\.currency)).count <= 1, !amounts.isEmpty else { return nil }
        return APISpendPresentation.amountText(amount: amounts.reduce(0, +), currency: currency)
    }

    private func value(_ amount: String?, unit: String? = nil, ink: Color = .primary) -> some View {
        Group {
            if let amount {
                HStack(alignment: .firstTextBaseline, spacing: PDS.Space.xs) {
                    ViewThatFits(in: .horizontal) {
                        Text(amount).font(PopoverLedgerType.hero).fixedSize()
                        Text(amount).font(PopoverLedgerType.value).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(ink)
                    .ledgerFrame(.summaryValue, in: tile.slot.rawValue)
                    if let unit {
                        Text(unit).font(PopoverLedgerType.unit).foregroundStyle(PDS.Ink.inkSecondary).fixedSize()
                    }
                }
            } else {
                Color.clear.accessibilityHidden(true)
            }
        }
        .frame(height: LedgerMetrics.summaryValueHeight, alignment: .leading)
    }

    private func footnote(_ text: String, compact: String? = nil) -> some View {
        ViewThatFits(in: .vertical) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            Text(compact ?? text).fixedSize(horizontal: false, vertical: true)
        }
            .font(PopoverLedgerType.status)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .ledgerFrame(.summaryCaption, in: tile.slot.rawValue)
            .frame(height: LedgerMetrics.summaryCaptionHeight, alignment: .bottomLeading)
            .padding(.top, LedgerMetrics.summaryCaptionGap)
    }
}

private struct LedgerTileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? PacemarkMotion.pressScale : 1)
            .animation(PacemarkMotion.resolved(PacemarkMotion.pressDown, .movement, reduceMotion: reduceMotion),
                       value: configuration.isPressed)
    }
}
