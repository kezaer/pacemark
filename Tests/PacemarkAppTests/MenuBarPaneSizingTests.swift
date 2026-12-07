import AppKit
import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

/// AppKit pins the Settings detail column's minimum height to the pane's size at a
/// zero-width proposal. The Menu Bar pane's pinned preview tile sits outside a scroll view,
/// so its text wrapped a word per line there and demanded ~1,000pt: the split view outgrew
/// the window, which centred it and clipped both columns' tops under the title bar.
@MainActor
@Suite(.sharedAppState)
struct MenuBarPaneSizingTests {
    @Test func iconSizeResolvesFromTheDefaultsDomain() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/settings-meter-defaults.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sizes = try #require(json["iconSizes"] as? [[String: Int]])
        let key = "t3.menuBar.iconSize"
        for values in sizes {
            let defaults = DemoMemoryDefaults()
            let savedSize = values[key]
            if let savedSize { defaults.set(savedSize, forKey: key) }
            let style = MenuBarMeterStyle(defaults: defaults)
            let host = NSHostingController(rootView: IconSizeProbe().environment(\.menuBarMeterStyle, style))
            let size = host.sizeThatFits(in: CGSize(width: 200, height: 100))

            #expect(size.width == CGFloat(savedSize ?? MenuBarMeterTuning.IconSize.base.rawValue))
            #expect(defaults.object(forKey: key) as? Int == savedSize)
        }
    }

    @Test func menuBarDemoDoesNotSeedIconSize() {
        let defaults = DemoMemoryDefaults()
        MenuBarMeterStyle.seedMenuBarDemo(defaults: defaults)
        #expect(defaults.object(forKey: "t3.menuBar.iconSize") == nil)
    }

    @Test(arguments: [false, true])
    func percentageEditsNotifyOtherViewsAndPersist(enabled: Bool) async {
        let defaults = DemoMemoryDefaults()
        MenuBarMeterStyle.seedMenuBarDemo(defaults: defaults, showNumber: !enabled)
        let style = MenuBarMeterStyle(defaults: defaults)
        let previous = style.tuning
        var edited = previous
        edited.showNumber = enabled

        await confirmation("Menu bar style changed") { changed in
            withObservationTracking { _ = style.tuning.showNumber } onChange: { changed() }
            style.saveChanges(from: previous, to: edited)
        }
        #expect(style.tuning == edited)
        #expect(MenuBarMeterStyle(defaults: defaults).tuning == edited)
    }

    private struct IconSizeProbe: View {
        private var controls = MenuBarMeterControls()

        var body: some View {
            Color.clear.frame(width: CGFloat(controls.tuning.iconSize.rawValue), height: 1)
        }
    }

    @Test func preferredIconSizeReturnsWhenTheMenuBarGrows() {
        var tuning = MenuBarMeterTuning.defaults
        tuning.iconSize = .plus30
        var renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: true), tuning: tuning, heightLimit: 22)
        let fitting = MenuBarMeterTuning.IconSize.allCases.filter(renderer.supports)
        #expect(renderer.effectiveIconSize == fitting.last)
        #expect(!fitting.contains(.plus30))
        renderer.heightLimit = 39
        #expect(renderer.effectiveIconSize == .plus30)
    }

    @Test func aSliderAtItsClampedUpperBoundDoesNotOverwriteTheSavedIconSize() {
        var saved = MenuBarMeterTuning.IconSize.plus30
        let slider = PDSSliderRow("Icon size", identifier: "menuBar.iconSize", selection: Binding(
            get: { saved.rawValue > MenuBarMeterTuning.IconSize.plus10.rawValue ? .plus10 : saved },
            set: { saved = $0 }
        ), values: [.base, .plus10], displayedValue: \.title)
        slider.select(1)
        slider.select(2)
        #expect(saved == .plus30)
        slider.select(0)
        #expect(saved == .base)
    }

    @Test func captionWidthIncludesHalfAMeterGapAtEachEnd() {
        let meter = MenuBarMeter(summary: .init(text: "75%", providerID: .claude, detail: nil, isNeutral: false), fill: 0.75)
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: false), tuning: .defaults, heightLimit: 39)
        for count in 1...3 {
            let meters = Array(repeating: meter, count: count)
            let gauge = renderer.uniformRingLayout(meters: meters).geometry.artworkWidth
            let expectedWidth = ceil(CGFloat(count) * (gauge + MenuBarGaugeRenderer.meterGap))
            let width = renderer.image(meters: meters).size.width
            #expect(abs(width - expectedWidth) < 0.001)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func defaultOnPaceGaugeHasOpaqueNeutralFillAndAMutedTrack(dark: Bool, increasedContrast: Bool) throws {
        let palette = MenuBarPalette(isDarkMenuBar: dark, increasedContrast: increasedContrast)
        let renderer = MenuBarGaugeRenderer(palette: palette, tuning: .defaults, heightLimit: 24)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let pace = try #require(MenuBarPace(usedFraction: 0.5, duration: 100,
                                            reset: date.addingTimeInterval(50), now: date))
        let summary = MenuBarSummary(text: "50%", providerID: .claude, detail: nil, isNeutral: false)
        let meter = MenuBarMeter(summary: summary, fill: pace.remaining, isLiveReading: true, pace: pace)
        let layout = renderer.uniformRingLayout(meters: [meter])
        let image = renderer.image(meters: [meter], layout: layout)
        let scale = 8
        let bitmap = try MenuBarRenderHarness.rasterize(image, scale: scale)

        func arcColor(at fraction: Double) throws -> NSColor {
            let geometry = layout.geometry
            let radius = (geometry.diameter - geometry.stroke) / 2
            let angle = geometry.angle(at: fraction)
            let x = image.size.width / 2 + radius * sin(angle)
            let y = image.size.height - (geometry.center + radius * cos(angle))
            return try #require(bitmap.colorAt(x: Int(x * CGFloat(scale)), y: Int(y * CGFloat(scale)))?
                .usingColorSpace(.sRGB))
        }

        let fill = try arcColor(at: 0.25)
        let track = try arcColor(at: 0.75)
        #expect(fill.alphaComponent > 0.95)
        #expect(abs(fill.redComponent - fill.greenComponent) < 0.03)
        #expect(abs(fill.redComponent - fill.blueComponent) < 0.03)
        #expect(dark ? fill.redComponent > 0.90 : fill.redComponent < 0.20)
        #expect(track.alphaComponent > 0.08 && track.alphaComponent < 0.20)

        // The native label is composited over the menu bar's wallpaper tint.
        let tint = dark ? NSColor(srgbRed: 0.23, green: 0.29, blue: 0.39, alpha: 1)
            : NSColor(srgbRed: 0.86, green: 0.78, blue: 0.68, alpha: 1)
        for (fillChannel, trackChannel, tintChannel) in [
            (fill.redComponent, track.redComponent, tint.redComponent),
            (fill.greenComponent, track.greenComponent, tint.greenComponent),
            (fill.blueComponent, track.blueComponent, tint.blueComponent),
        ] {
            let visibleFill = fillChannel * fill.alphaComponent + tintChannel * (1 - fill.alphaComponent)
            let visibleTrack = trackChannel * track.alphaComponent + tintChannel * (1 - track.alphaComponent)
            #expect(abs(visibleFill - visibleTrack) > 0.44)
        }
    }

    @Test(arguments: [false, true], [MenuBarPace.Direction.fast, .slow])
    func gaugeUsesCustomOnPaceFillForPacedAndHealthyUnpacedReadings(dark: Bool, direction: MenuBarPace.Direction) throws {
        let below = try #require(PaceColors.Swatch(hex: "#FF00FF"))
        let above = try #require(PaceColors.Swatch(hex: "#00FFFF"))
        var colors = PaceColors()
        colors[.onPaceBelow] = below
        colors[.onPaceAbove] = above
        let expected = (direction == .fast ? below : above).rgb
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark, paceColors: colors),
                                            tuning: .defaults, heightLimit: 24)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let pace = try #require(MenuBarPace(usedFraction: direction == .fast ? 0.54 : 0.46, duration: 100,
                                            reset: date.addingTimeInterval(50), now: date))
        let summary = MenuBarSummary(text: "50%", providerID: .claude, detail: nil, isNeutral: false)
        let livePace = MenuBarMeter(summary: summary, fill: 0.5, isLiveReading: true, pace: pace)
        let grokWindow = UsageWindow(kind: .unspecifiedBillingPeriod, utilization: 25,
                                     resetsAt: date.addingTimeInterval(86_400))
        let grokSummary = MenuBarSummary(text: "75%", providerID: .grok, detail: nil, isNeutral: false)
        let usageOnly = MenuBarMeter(summary: grokSummary, fill: 0.75, isLiveReading: true,
                                     pace: MenuBarPace(window: grokWindow, now: date))
        let stale = MenuBarMeter(summary: summary, fill: 0.5, isLiveReading: false, pace: pace)

        func hasFill(_ expected: PacemarkRGBColor, in meter: MenuBarMeter) throws -> Bool {
            let bitmap = try MenuBarRenderHarness.rasterize(renderer.image(meters: [meter]), scale: 4)
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.alphaComponent > 0.95 else { continue }
                    if abs(color.redComponent - expected.red) < 0.05,
                       abs(color.greenComponent - expected.green) < 0.05,
                       abs(color.blueComponent - expected.blue) < 0.05 {
                        return true
                    }
                }
            }
            return false
        }

        #expect(try hasFill(expected, in: livePace))
        #expect(try hasFill(below.rgb, in: usageOnly))
        #expect(try !hasFill(expected, in: stale))
    }

    @Test(arguments: [false, true])
    func selectedGaugePlateUsesTheConfiguredPaceFillAndFades(dark: Bool) throws {
        let custom = try #require(PaceColors.Swatch(hex: "#FF00FF"))
        var colors = PaceColors()
        colors[.onPaceBelow] = custom
        let palette = MenuBarPalette(isDarkMenuBar: dark, paceColors: colors)
        let renderer = MenuBarGaugeRenderer(palette: palette, tuning: .defaults, heightLimit: 24)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let pace = try #require(MenuBarPace(usedFraction: 0.5, duration: 100,
                                            reset: date.addingTimeInterval(50), now: date))
        let target = NotificationContent.Target(account: .init(providerID: .claude, accountID: .primary))
        let summary = MenuBarSummary(text: "50%", providerID: .claude, detail: nil, isNeutral: false)
        let live = MenuBarMeter(summary: summary, fill: 0.5, isLiveReading: true,
                                sourceAccountKey: target.account, pace: pace)
        let stale = MenuBarMeter(summary: summary, fill: 0.5, isLiveReading: false,
                                 sourceAccountKey: target.account, pace: pace)

        func plate(_ meter: MenuBarMeter, opacity: CGFloat) throws -> NSColor {
            let image = renderer.strip(meters: [meter], selection: .init(target: target, opacity: opacity)).image
            let bitmap = try MenuBarRenderHarness.rasterize(image, scale: 4)
            // Sample in the selection plate's side inset, beyond the gauge artwork.
            return try #require(bitmap.colorAt(x: 8, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }

        let selected = try plate(live, opacity: 1)
        let fading = try plate(live, opacity: 0.5)
        let neutral = try plate(stale, opacity: 1)
        #expect(abs(selected.redComponent - custom.rgb.red) < 0.05)
        #expect(abs(selected.greenComponent - custom.rgb.green) < 0.05)
        #expect(abs(selected.blueComponent - custom.rgb.blue) < 0.05)
        #expect(selected.alphaComponent > 0.1)
        #expect(abs(fading.alphaComponent - selected.alphaComponent / 2) < 0.01)
        #expect(abs(neutral.redComponent - palette.ink.color.red) < 0.05)
        #expect(abs(neutral.greenComponent - palette.ink.color.green) < 0.05)
        #expect(abs(neutral.blueComponent - palette.ink.color.blue) < 0.05)
    }

    @Test(arguments: [false, true], [MenuBarPace.Direction.fast, .slow])
    func numberedGaugePaintsTheCorrectSideAndKeepsRegularFallbackOpacity(
        dark: Bool, direction: MenuBarPace.Direction
    ) throws {
        let settings = DemoFixture.asymmetricPaceSettings
        let colors = settings.colors
        let band: PaceColors.Band = direction == .fast ? .farBelow : .farAbove
        let custom = try #require(colors[band])
        let palette = MenuBarPalette(isDarkMenuBar: dark, paceColors: colors)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let used = direction == .fast ? 0.75 : 0.20
        let pace = try #require(MenuBarPace(usedFraction: used, duration: 100, reset: date.addingTimeInterval(50),
                                            now: date, paceTolerance: settings.tolerance))
        #expect(pace.colorBand == band)
        let summary = MenuBarSummary(text: direction == .fast ? "25%" : "80%", providerID: .claude,
                                     detail: nil, isNeutral: false)
        let meter = MenuBarMeter(summary: summary, fill: pace.remaining, isLiveReading: true, pace: pace)

        var tuning = MenuBarMeterTuning.defaults
        tuning.showNumber = false
        let ringWidth = MenuBarGaugeRenderer(palette: palette, tuning: tuning, heightLimit: 24).image(meters: [meter]).size.width
        tuning.showNumber = true
        let renderer = MenuBarGaugeRenderer(palette: palette, tuning: tuning, heightLimit: 24)
        let scale = 4
        let bitmap = try MenuBarRenderHarness.rasterize(renderer.image(meters: [meter]), scale: scale)
        let expected = dark ? PacemarkTint(color: custom.rgb, opacity: 1) : palette.ink

        let numberStart = Int(ringWidth) * scale
        try #require(numberStart < bitmap.pixelsWide)
        let ringPaintsCustomColor = (0..<bitmap.pixelsHigh).contains { y in
            (0..<numberStart).contains { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.alphaComponent > 0.95 && abs(color.redComponent - custom.rgb.red) < 0.025
                    && abs(color.greenComponent - custom.rgb.green) < 0.025
                    && abs(color.blueComponent - custom.rgb.blue) < 0.025
            }
        }
        #expect(ringPaintsCustomColor)
        let pixels = (0..<bitmap.pixelsHigh).flatMap { y in
            (numberStart..<bitmap.pixelsWide).compactMap { x in
                bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
            }
        }
        let strongestInk = try #require(pixels.max { $0.alphaComponent < $1.alphaComponent })
        #expect(abs(strongestInk.alphaComponent - expected.opacity) < 0.025)
        #expect(abs(strongestInk.redComponent - expected.color.red) < 0.025)
        #expect(abs(strongestInk.greenComponent - expected.color.green) < 0.025)
        #expect(abs(strongestInk.blueComponent - expected.color.blue) < 0.025)
    }

    @Test(arguments: [false, true], [MenuBarPace.Direction.fast, .slow])
    func ledgerNumeralsUseReadablePaceColorAndRetainUsageInkWithoutATier(
        dark: Bool, direction: MenuBarPace.Direction
    ) throws {
        let settings = DemoFixture.asymmetricPaceSettings
        let colors = settings.colors
        let scheme: ColorScheme = dark ? .dark : .light
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sign = direction == .fast ? 1.0 : -1.0
        func pace(_ deviation: Double) throws -> MenuBarPace {
            try #require(MenuBarPace(usedFraction: 0.5 + sign * deviation, duration: 100,
                                    reset: now.addingTimeInterval(50), now: now, paceTolerance: settings.tolerance))
        }
        let legible = try pace(dark ? 0.35 : 0.15)
        let illegible = try pace(dark ? 0.15 : 0.35)
        let band = try #require(legible.colorBand)
        let swatch = try #require(colors[band])
        var environment = EnvironmentValues()
        environment.colorScheme = scheme

        let custom = LedgerInk.usage(legible, fallback: .healthy, scheme: scheme, paceColors: colors)
        let neutral = LedgerInk.usage(illegible, fallback: .healthy, scheme: scheme, paceColors: colors)
        let usageOnly = LedgerInk.usage(nil, fallback: .low, scheme: scheme, paceColors: colors)
        #expect(custom.resolve(in: environment) == Color(nsColor: swatch.rgb.menuBarColor).resolve(in: environment))
        #expect(neutral.resolve(in: environment) == Color.primary.resolve(in: environment))
        #expect(usageOnly.resolve(in: environment) == PDS.Ink.paceWarning(scheme).resolve(in: environment))
    }

    @Test(arguments: [MenuBarPace.Direction.fast, .slow], [false, true])
    func ledgerBarPaintsThePaceColorForItsSide(direction: MenuBarPace.Direction, onPace: Bool) throws {
        let settings = DemoFixture.asymmetricPaceSettings
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deviation = onPace ? 0.04 : 0.15
        let used = direction == .fast ? 0.5 + deviation : 0.5 - deviation
        let pace = try #require(MenuBarPace(usedFraction: used, duration: 100, reset: now.addingTimeInterval(50),
                                            now: now, paceTolerance: settings.tolerance))
        let band: PaceColors.Band = switch (onPace, direction) {
        case (true, .fast): .onPaceBelow
        case (true, .slow): .onPaceAbove
        case (false, .fast): .below
        case (false, .slow): .above
        }
        #expect(pace.colorBand == band)
        let expected = try #require(settings.colors[band]).rgb
        let bar = LedgerPaceBar(remaining: pace.remaining, pace: pace, severity: .low, width: 100, height: 8)
            .environment(\.paceColors, settings.colors)
        let renderer = ImageRenderer(content: bar)
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let pixel = try #require(bitmap.colorAt(x: 12, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        let swatch = ImageRenderer(content: Color(nsColor: expected.menuBarColor).frame(width: 1, height: 1))
        let reference = NSBitmapImageRep(cgImage: try #require(swatch.cgImage))
        let target = try #require(reference.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        #expect(abs(pixel.redComponent - target.redComponent) < 0.025)
        #expect(abs(pixel.greenComponent - target.greenComponent) < 0.025)
        #expect(abs(pixel.blueComponent - target.blueComponent) < 0.025)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func toleranceDiagramPaintsEachOnPaceColorUpToTheMark(scheme: ColorScheme) throws {
        let settings = DemoFixture.asymmetricPaceSettings
        let diagram = PaceToleranceDiagram(tolerance: settings.tolerance, paceColors: settings.colors)
            .frame(width: 100)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: diagram)
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        for (x, band) in [(47, PaceColors.Band.onPaceBelow), (53, .onPaceAbove)] {
            let swatch = try #require(settings.colors[band])
            // A Canvas reference shares the diagram's color-space conversion.
            let reference = Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: swatch.rgb.menuBarColor)))
            }
            .frame(width: 4, height: 4)
            .environment(\.colorScheme, scheme)
            let referenceBitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: reference).cgImage))
            let expected = try #require(referenceBitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
            let pixel = try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            #expect(abs(pixel.redComponent - expected.redComponent) < 0.025)
            #expect(abs(pixel.greenComponent - expected.greenComponent) < 0.025)
            #expect(abs(pixel.blueComponent - expected.blueComponent) < 0.025)
        }
    }

    @Test(arguments: [ColorScheme.light, .dark], [1, 2])
    func paceToleranceMidpointHasAClearGapOnBothSides(scheme: ColorScheme, scale: Int) throws {
        for colors in [PaceColors.default, DemoFixture.asymmetricPaceSettings.colors] {
            let diagram = PaceToleranceDiagram(tolerance: .default, paceColors: colors)
                .frame(width: 100)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: diagram)
            renderer.scale = CGFloat(scale)
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))

            func alpha(at x: Int) throws -> CGFloat {
                try #require(bitmap.colorAt(x: x * scale, y: bitmap.pixelsHigh / 2)).alphaComponent
            }

            #expect(try alpha(at: 47) > 0.95)
            #expect(try alpha(at: 48) < 0.05)
            #expect(try alpha(at: 50) > 0.8)
            #expect(try alpha(at: 51) < 0.05)
            #expect(try alpha(at: 53) > 0.95)
        }
    }

    @Test func cardHeaderCentresTallControls() throws {
        var controlFrame: CGRect?
        var bodyTop: CGFloat?
        let card = PDSCard("Provider", accessory: {
            Toggle("Track", isOn: .constant(true)).toggleStyle(.switch)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("card")) } action: { controlFrame = $0 }
        }) {
            Text("Account")
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("card")).minY } action: { bodyTop = $0 }
        }
        .coordinateSpace(name: "card")
        .frame(width: 300)
        let host = NSHostingView(rootView: card)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let frame = try #require(controlFrame)
        #expect(frame.height > 0)
        let headerBottom = try #require(bodyTop) - PDS.Space.s
        #expect(frame.minY >= PDS.Space.s)
        #expect(abs(frame.minY - (headerBottom - frame.maxY)) <= 0.5)
    }

    @Test func emptyLabelPromptsForExplicitText() {
        #expect(MenuBarMeterLabelField.placeholder == "Add label")
    }

    @Test(arguments: MenuBarMeterTuning.TextSize.allCases, MenuBarMeterTuning.IconSize.allCases)
    func legendBadgesClearTheArtworkAndEachOther(textSize: MenuBarMeterTuning.TextSize, iconSize: MenuBarMeterTuning.IconSize) {
        var tuning = MenuBarMeterTuning.defaults
        tuning.textSize = textSize
        tuning.iconSize = iconSize
        let renderer = MenuBarGaugeRenderer(palette: MenuBarPalette(isDarkMenuBar: true), tuning: tuning)
        let date = Date()
        let pace = MenuBarPace(usedFraction: 0.45, duration: 100, reset: date.addingTimeInterval(55), now: date)
        let meter = MenuBarMeter(summary: .init(text: "55%", providerID: .claude, detail: nil, isNeutral: false),
                                 fill: 0.55, isLiveReading: true, pace: pace)
        let layout = MeterLegendLayout(renderer: renderer, meter: meter)
        #expect(abs(layout.numberFont.pointSize / layout.ring.diameter - 0.50) < 0.0001)
        #expect(Set(layout.badges.map(\.midY)).count == 1)
        #expect(layout.anchors[2] == CGPoint(x: layout.number.midX, y: layout.number.minY))
        for (index, rect) in layout.badges.enumerated() {
            #expect(rect.maxY < layout.gauge.minY)
            #expect(!rect.intersects(layout.gauge))
            #expect(!rect.intersects(layout.number))
            #expect(layout.badges.dropFirst(index + 1).allSatisfy { !rect.intersects($0) })
        }
    }

    @Test(arguments: [448.0, 488.0, 536.0], [ColorScheme.light, .dark])
    func centeredPaceColumnsAndSeparateReadingStatesFitTheLegendCard(width: Double, scheme: ColorScheme) {
        let legend = MenuBarMeterLegend(tuning: .defaults, date: Date(), tolerance: .default)
            .environment(\.colorScheme, scheme)
        let host = NSHostingController(rootView: legend)
        let size = host.sizeThatFits(in: CGSize(width: width, height: SettingsView.minimumWindowHeight))
        #expect(size.width <= width)
        #expect(size.height > SettingsView.minimumWindowHeight / 2)
        #expect(size.height < SettingsView.minimumWindowHeight - 2 * PDS.Space.xl)
    }

    @Test(arguments: [
        PaceSettings(tolerance: .init(greenLimit: 1, yellowLimit: 2)),
        PaceSettings(tolerance: .init(greenLimit: 3, yellowLimit: 8)), PaceSettings(),
        PaceSettings(tolerance: .init(greenLimit: 30, yellowLimit: 31)),
        PaceSettings(tolerance: .init(greenLimit: 30, yellowLimit: 50)), DemoFixture.asymmetricPaceSettings,
    ], [ColorScheme.light, .dark])
    func pacePaneFitsAtMinimumSettingsSize(settings: PaceSettings, scheme: ColorScheme) {
        let tolerance = settings.tolerance
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.paceSettings = settings
        let store = UsageStore(providers: [], preferences: preferences)
        let controller = NSHostingController(rootView: PaceSettingsPane(store: store)
            .defaultAppStorage(defaults).environment(\.colorScheme, scheme))
        // Reserve the sidebar and its divider in the minimum window proposal.
        let proposal = CGSize(width: SettingsView.minimumWindowWidth - 216 - PDS.Metrics.dividerSlot,
                              height: SettingsView.minimumWindowHeight)
        let size = controller.sizeThatFits(in: proposal)
        #expect(size.width == proposal.width)
        #expect(size.height == proposal.height)
        #expect(controller.sizeThatFits(in: .zero).height < proposal.height / 2)

        let cardProposal = CGSize(width: proposal.width - 2 * PDS.Space.xl, height: proposal.height)
        let legend = NSHostingController(rootView: MenuBarMeterLegend(tuning: .defaults, date: Date(), tolerance: tolerance)
            .environment(\.colorScheme, scheme))
        let legendSize = legend.sizeThatFits(in: cardProposal)
        #expect(legendSize.width == cardProposal.width)
        #expect(legendSize.height < proposal.height - 2 * PDS.Space.xl)
        let staleWidth = (cardProposal.width - 2 * PDS.Space.m - PDS.Space.l) / 2
        let staleProposal = CGSize(width: staleWidth, height: cardProposal.height)
        let staleHelp = PDSHelpText(MenuBarMeterLegend.staleDescription)
        #expect(NSHostingController(rootView: staleHelp).sizeThatFits(in: staleProposal).height
            == NSHostingController(rootView: staleHelp.lineLimit(2)).sizeThatFits(in: staleProposal).height)

        let tile = NSHostingController(rootView: PaceToleranceSettingsTile(settings: .constant(settings)))
        let content = tile.sizeThatFits(in: cardProposal)
        #expect(content.width <= proposal.width - 2 * PDS.Space.xl)
        let height = settings.linked ? proposal.height : SettingsView.windowHeight
        #expect(content.height < height - 2 * PDS.Space.xl)

        let barWidth = content.width - 2 * PDS.Space.m
        let diagram = PaceToleranceDiagram(tolerance: tolerance, paceColors: .default)
        let diagramProposal = CGSize(width: barWidth, height: proposal.height)
        let sizeAtTolerance = NSHostingController(rootView: diagram).sizeThatFits(in: diagramProposal)
        let sizeAtDefault = NSHostingController(rootView: PaceToleranceDiagram(tolerance: .default, paceColors: .default))
            .sizeThatFits(in: diagramProposal)
        #expect(sizeAtTolerance == sizeAtDefault)

        for isAbove in [true, false] {
            let edges = diagram.edges.filter { $0.isAbove == isAbove }
            let below = isAbove ? tolerance.below.greenLimit : tolerance.below.yellowLimit
            let above = isAbove ? tolerance.above.greenLimit : tolerance.above.yellowLimit
            #expect(edges.map(\.percent) == [50 - below, 50 + above])
            let labelRanges = edges.map { edge in
                let label = Text("\(edge.percent)%").font(PDS.Typography.numberSmall)
                let width = NSHostingView(rootView: label).fittingSize.width
                let center = edge.labelCenter(width: barWidth, textWidth: width)
                return (center - width / 2)...(center + width / 2)
            }
            #expect(labelRanges[0].lowerBound >= 0)
            #expect(labelRanges[1].upperBound <= barWidth)
            #expect(labelRanges[0].upperBound + PDS.Space.xs <= labelRanges[1].lowerBound)
        }
    }

    @Test func miniatureTableRingKeepsTheConfiguredStrokeProportion() {
        var tuning = MenuBarMeterTuning.defaults
        tuning.ringLineWidth = 1
        let meter = MenuBarMeter(summary: .neutral, fill: 0.64)
        let table = MenuBarMeterGlyph(meter: meter, tuning: tuning, reservesMinimumLogoSize: false).ring

        #expect(table.artworkWidth <= MenuBarMeterGlyph.defaultSize)
        #expect(table.height <= MenuBarMeterGlyph.defaultSize)
        // The status preview can thin the stroke to make room for its logo.
        let configuredProportion = tuning.ringLineWidth / MenuBarRingLayout.baseDiameter
        #expect(abs(table.stroke / table.diameter - configuredProportion) < 0.001)
    }

    @Test func numberAndLabelBandUseTheRenderedMeters() {
        var tuning = MenuBarMeterTuning.defaults
        let palette = MenuBarPalette(isDarkMenuBar: true)
        let meter = MenuBarMeter(summary: .init(text: "75%", providerID: .claude, detail: nil, isNeutral: false), fill: 0.75)
        let labeled = MenuBarMeter(summary: meter.summary, fill: meter.fill, badge: "Work")
        let plain = MenuBarGaugeRenderer(palette: palette, tuning: tuning)
        let geometry = plain.uniformRingLayout(meters: [meter]).geometry
        #expect(!geometry.showsLabelBand)
        #expect(geometry.center < geometry.height / 2)
        #expect(plain.uniformRingLayout(meters: [meter, labeled]).geometry.showsLabelBand)
        tuning.showNumber = true
        let numbered = MenuBarGaugeRenderer(palette: palette, tuning: tuning)
        #expect(numbered.image(meters: [meter]).size.width > plain.image(meters: [meter]).size.width)
    }

    @Test(arguments: [22.0, 39.0])
    func longLabelOnlyWidensItsOwnMeterWithBeside(limit: Double) {
        var tuning = MenuBarMeterTuning.defaults
        tuning.iconSize = .base
        tuning.showNumber = true
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: true), tuning: tuning, heightLimit: limit)
        let plain = MenuBarMeter(summary: .init(text: "75%", providerID: .claude, detail: nil, isNeutral: false), fill: 0.75)
        let labeled = MenuBarMeter(summary: plain.summary, fill: plain.fill, badge: "WWWWWWWW")
        let mixed = renderer.uniformRingLayout(meters: [plain, labeled]).geometry
        #expect(mixed.diameter <= renderer.uniformRingLayout(meters: [plain]).geometry.diameter)
        let pair = renderer.image(meters: [labeled, plain]).size.width
        let triple = renderer.image(meters: [labeled, plain, plain]).size.width
        let shortLabel = MenuBarMeter(summary: plain.summary, fill: plain.fill, badge: "W")
        let shortPair = renderer.image(meters: [shortLabel, plain]).size.width
        #expect(abs((triple - pair) - (shortPair - renderer.image(meters: [shortLabel]).size.width)) <= 1)
    }

    @Test func theMenuBarPaneDemandsNoMinimumHeight() {
        let defaults = DemoMemoryDefaults()

        let store = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot),
            ],
            preferences: Preferences(defaults: defaults)
        )
        let controller = NSHostingController(rootView: MenuBarSettingsPane(store: store).defaultAppStorage(defaults))
        let minimum = controller.sizeThatFits(in: .zero)
        // The scaffold panes report 0 here; the regression reported ~1,000.
        #expect(minimum.height < SettingsView.minimumWindowHeight / 2)
    }
}
