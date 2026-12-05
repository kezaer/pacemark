#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct MenuBarPreviewStrip: View {
    let store: UsageStore
    let date: Date
    let tuning: MenuBarMeterTuning
    let highlightedAccount: AccountKey?
    var presentation: MenuBarOverflowPolicy.Presentation = .full
    var previewAppearance: ColorScheme? = nil
    var onShowFewerMeters: () -> Void = {}
    @State private var darkBarOverride: Bool?

    var body: some View {
        let separate = store.usesSeparateMenuBarItems
        let isDark = darkBarOverride ?? previewAppearance.map { $0 == .dark } ?? MenuBarAppearanceMonitor.shared.isDarkMenuBar
        let palette = MenuBarPalette(isDarkMenuBar: isDark, increasedContrast: contrast == .increased,
                                     paceColors: store.paceColors)
        let renderer = MenuBarGaugeRenderer(palette: palette, tuning: tuning)
        let artwork = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: presentation,
                                           date: date, highlighting: highlightedAccount)
        let meters = artwork.meters
        let strip = artwork.image
        let specimen = presentation == .compactHidden || (separate && meters.isEmpty) ? nil : strip
        let mayHide = !separate && presentation == .full && strip.size.width > 180
        let caption: String = switch (separate, presentation) {
        case (true, _): "macOS hides items that don’t fit"
        case (false, .full):
            "\(meters.count) \(meters.count == 1 ? "meter" : "meters") · \(Double(strip.size.width).formatted(.number.grouping(.never).precision(.fractionLength(0))))\u{00A0}pt\(mayHide ? " · may hide behind the notch" : "")"
        case (false, .withoutPercentages): "Percentages hidden · limited space"
        case (false, .compact): "Tightest meter · limited space"
        case (false, .compactHidden): "Meters hidden by macOS"
        }
        SettingsLedgerTile(title: "Preview") {
            Text(caption)
                .font(PopoverLedgerType.sentence.monospacedDigit())
                .foregroundStyle(mayHide || presentation.isLimited
                                 ? PDS.Ink.paceWarning(previewAppearance ?? scheme) : PDS.Ink.inkSecondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        } content: {
            ViewThatFits(in: .horizontal) {
                bar(specimen, apple: true, menus: true)
                bar(specimen, apple: true, menus: false)
                bar(specimen, apple: false, menus: false)
                GeometryReader { proxy in
                    let prefix = fittingPrefix(meters: meters, renderer: presentation.isLimited ? renderer.compact : renderer,
                                               width: proxy.size.width)
                    HStack(spacing: PDS.Space.s) {
                        Spacer(minLength: .zero)
                        if specimen != nil {
                            if prefix.count > 0 { Image(nsImage: prefix.image).fixedSize() }
                            if !separate && prefix.count < meters.count {
                                Self.overflowCount(meters.count - prefix.count)
                            }
                        }
                        if proxy.size.width >= Self.statusWidth { StatusIcons() }
                    }.frame(height: proxy.size.height)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .font(PDS.Typography.rowTitle)
            .foregroundStyle(Color(nsColor: palette.ink.menuBarColor))
            .padding(.horizontal, LedgerMetrics.margin)
            // The preview well allows the tallest supported status item plus the plate inset.
            .frame(height: 44)
            .background(isDark ? Color.black.opacity(0.85) : Color.white.opacity(0.92), in: .rect(cornerRadius: PDS.Radius.chip))
            .accessibilityHidden(true)
            .padding(.bottom, PDS.Space.xs)
            if presentation.isLimited {
                PDSRow {
                    PDSHelpText(overflowHelp)
                        .layoutPriority(1)
                } trailing: {
                    Button("Show Fewer Meters", action: onShowFewerMeters)
                        .buttonStyle(SetupChipButtonStyle(size: .small))
                        .fixedSize()
                        .frame(minHeight: PDS.Metrics.control)
                        .accessibilityIdentifier("menuBar.showFewerMeters")
                }
            }
            PDSPickerRow("Preview appearance") {
                Picker("Preview appearance", selection: Binding(get: { isDark }, set: { darkBarOverride = $0 })) {
                    Text("Dark bar").tag(true)
                    Text("Light bar").tag(false)
                }
                .pdsSegmented()
                .fixedSize()
            }
        }
    }

    private var overflowHelp: String {
        switch presentation {
        case .full: ""
        case .withoutPercentages: "Percentages return when there’s room."
        case .compact: "macOS ran out of room. Showing the tightest meter for now."
        case .compactHidden: "macOS hid the meters. The tightest meter returns when it fits."
        }
    }

    private struct StatusIcons: View {
        var body: some View {
            HStack(spacing: PDS.Space.s) {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("Wed 9:41")
            }
            .fixedSize()
            .font(PDS.Typography.rowTitle)
        }
    }

    private static let statusWidth = NSHostingView(rootView: StatusIcons()).fittingSize.width

    private static func overflowCount(_ count: Int) -> some View {
        Text("+\(count)").font(PDS.Typography.chipNumber)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, PDS.Space.xs)
            .background(.quaternary, in: Capsule())
    }

    private func fittingPrefix(
        meters: [MenuBarMeter], renderer: MenuBarGaugeRenderer, width: CGFloat
    ) -> (count: Int, image: NSImage) {
        // Use the full strip's shared label band and reserve the widest possible
        // overflow count so adding a meter always increases the measured width.
        let layout = renderer.uniformRingLayout(meters: meters)
        let countFont = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.smallControlSize, weight: .semibold))
        let overflow = ceil(countFont.width("+\(meters.count)")) + 2 * PDS.Space.xs
        let status = width >= Self.statusWidth ? Self.statusWidth + PDS.Space.s : 0
        let reserve = overflow + status + 2 * PDS.Space.s
        func image(_ count: Int) -> NSImage {
            renderer.image(meters: Array(meters.prefix(count)), highlighting: highlightedAccount, layout: layout)
        }
        var low = 0, high = max(0, meters.count - 1)
        while low < high {
            let count = (low + high + 1) / 2
            if image(count).size.width + reserve <= width { low = count } else { high = count - 1 }
        }
        return (low, image(low))
    }

    private func bar(_ strip: NSImage?, apple: Bool, menus: Bool) -> some View {
        HStack(spacing: PDS.Space.s) {
            if apple { Image(systemName: "apple.logo").opacity(0.55) }
            if menus { Text("File     Edit     View").fixedSize() }
            Spacer(minLength: .zero)
            if let strip { Image(nsImage: strip) }
            StatusIcons()
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
}
