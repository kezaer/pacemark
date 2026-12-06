import AppKit
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

@MainActor
struct MenuBarFittedColumnsTests {
    // The rendered pane measures a 289 pt sidebar, scroll and card budget.
    private let settingsRails = [SettingsView.minimumWindowWidth, SettingsView.windowWidth].map { $0 - 289 }

    // P1
    // P3
    @Test func emptyLabelUsesNativePlaceholderInsteadOfAnAccountName() throws {
        func field(in view: NSView) -> NSTextField? {
            (view as? NSTextField) ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let host = NSHostingView(rootView: MenuBarMeterLabelField(value: "", accountLabel: "Studio account") { _ in
            Issue.record("Displaying an empty label must not write a preference.")
        })
        host.frame = NSRect(x: 0, y: 0, width: 180, height: 40)
        host.layoutSubtreeIfNeeded()
        let editor = try #require(field(in: host))
        #expect(editor.stringValue.isEmpty)
        let prompt = try #require(editor.placeholderAttributedString)
        #expect(prompt.string == "Add label")
        let ink = try #require(prompt.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(ink.alphaComponent < 1)
    }

    @Test(arguments: [CGFloat(1), 2], [false, true])
    func formattedSettingsColumnsFitBothWindowWidths(scale: CGFloat, stress: Bool) throws {
        let snapshots = [
            DemoFixture.claudeSnapshot, DemoFixture.codexSnapshot, DemoFixture.grokSnapshot,
            DemoFixture.cursorSnapshot, DemoFixture.copilotSnapshot, DemoFixture.antigravitySnapshot,
            DemoFixture.opencodeSnapshot
        ]
        let names = snapshots.flatMap(\.windows).map { $0.displayLabel ?? $0.kind.compactName } + [
            "Billing period", "GPT-5.3-Codex-Spark · Weekly",
            "Other Models (unavailable)", "Billing period (not reported)"
        ]
        let accounts = ["Personal", "Personal workspace", "platform-operations@example.com",
                        "תפעול חשבונות", "财务运营账户", "👩🏾‍💻 Engineering operations"]
        let namesByRow = names.indices.map {
            let account = accounts[$0 % accounts.count]
            return stress ? longer(account, font: MenuBarMeterColumns.name) : account
        }
        let labels = ["WWWWWWWW", "gypqjç🌏★", String(repeating: "🧑🏽‍💻", count: 8)]
        let rows = names.enumerated().map { index, name in
            let name = stress ? longer(name, font: MenuBarMeterColumns.sentence) : name
            let limit = index.isMultiple(of: 2) ? MenuBarMeterColumns.Limit(automaticName: name) : .init(name)
            return MenuBarMeterColumns.Content(
                limit: limit, label: index.isMultiple(of: 4) ? nil : labels[index % labels.count],
                left: "100%", resets: stress ? "1234d 23h" : "4h 59m")
        }
        let pixel = 1 / scale
        for showLabels in [false, true] {
            let columns = MenuBarMeterColumns(rows: rows, showLabels: showLabels, scale: scale).columns
            let breakpoints = Set(PDSFittedColumns<MenuBarMeterColumns.Column>.Mode.allCases.map {
                columns.minimumWidth(for: $0)
            }).filter { columns.resolve(width: $0 - pixel).mode != columns.resolve(width: $0 + pixel).mode }
            let probes = breakpoints.flatMap { [$0 - pixel, $0, $0 + pixel] }
            for available in Set(settingsRails + probes) {
                let plan = columns.resolve(width: available)
                #expect(plan.width <= available)
                let account = try #require(plan[.account])
                let limit = try #require(plan[.limit])
                let left = try #require(plan[.left])
                let resets = try #require(plan[.resets])
                let action = try #require(plan[.action])
                let headingWidth = naturalTextWidth("Account", font: PDS.Typography.sectionLabel)
                #expect(account.width - LedgerMetrics.accountNameInset + pixel >= headingWidth)
                #expect(action.x + action.width <= available)
                #expect(account.width >= MenuBarMeterColumns.accountMinimum)
                #expect(limit.x - (account.x + account.width) == PDS.Space.s)
                #expect(action.x > resets.x && resets.x > left.x)
                #expect((plan[.label] != nil) == showLabels)
                if let label = plan[.label] {
                    let cell = NSTextFieldCell(textCell: "")
                    cell.controlSize = .small
                    cell.isBezeled = true
                    cell.bezelStyle = .roundedBezel
                    let bounds = CGRect(x: 0, y: 0, width: label.width, height: PDS.Metrics.control)
                    let textWidth = cell.drawingRect(forBounds: bounds).width
                    let samples = label.isStacked ? labels : []
                    for text in samples + [MenuBarMeterLabelField.placeholder] {
                        #expect(naturalTextWidth(text, font: PDS.Typography.smallControl) <= textWidth + pixel)
                    }
                    if label.isStacked {
                        #expect(label.x == account.x + LedgerMetrics.accountNameInset)
                    }
                }
                for (row, name) in zip(rows, namesByRow) {
                    let nameWidth = account.width - LedgerMetrics.accountNameInset
                    let shownName = MenuBarMeterColumns.visibleAccountName(name, width: account.width)
                    #expect(shownName != "…")
                    #expect(naturalTextWidth(shownName, font: PopoverLedgerType.name) <= nameWidth + pixel)
                    if name == "Personal" { #expect(shownName == name) }
                    let choice = try #require(row.limit)
                    let shownLimit = choice.visible(width: limit.width)
                    #expect(shownLimit == choice.full || shownLimit == choice.compact)
                    let labelWidth = limit.width - PDSFittedMenuMetrics.horizontalChrome
                    if plan.mode == .wrapped {
                        for word in shownLimit.split(whereSeparator: \.isWhitespace) {
                            #expect(naturalTextWidth(String(word), font: PopoverLedgerType.sentence) <= labelWidth + pixel)
                        }
                    } else {
                        #expect(naturalTextWidth(shownLimit, font: PopoverLedgerType.sentence) <= labelWidth + pixel)
                    }
                    #expect(naturalTextWidth(try #require(row.left), font: PopoverLedgerType.value) <= left.width + pixel)
                    #expect(naturalTextWidth(try #require(row.resets), font: PopoverLedgerType.countdown) <= resets.width + pixel)
                }
            }
        }
    }

    @Test(arguments: [CGFloat(1), 2])
    func defaultWidthKeepsLabelsInlineEvenWhenAWideLabelIsSaved(scale: CGFloat) throws {
        let rows = [
            MenuBarMeterColumns.Content(limit: .init(automaticName: "Weekly"),
                                        label: String(repeating: "🧑🏽‍💻", count: 8), left: "38%", resets: "4d"),
            MenuBarMeterColumns.Content(limit: .init(automaticName: "5h"), label: "", left: "29%", resets: "3h 12m")
        ]
        let columns = MenuBarMeterColumns(rows: rows, showLabels: true, scale: scale).columns
        let narrow = columns.resolve(width: settingsRails[0])
        let standard = columns.resolve(width: settingsRails[1])
        let legacyScrollbarWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let standardWithScrollbar = settingsRails[1] - legacyScrollbarWidth
        // Leave room for different system control and font metrics on the hosted runner.
        #expect(columns.minimumWidth(for: .compactInline) <= standardWithScrollbar - 16)
        let insetStandard = columns.resolve(width: standardWithScrollbar)
        let insetAccount = try #require(insetStandard[.account])
        #expect(!insetStandard.hasStackedTracks)
        #expect(MenuBarMeterColumns.visibleAccountName("Claude account 1", width: insetAccount.width) == "Claude account 1")
        let narrowLabel = try #require(narrow[.label])
        let standardLabel = try #require(standard[.label])
        #expect(narrowLabel.isStacked)
        #expect(!standardLabel.isStacked)
        #expect(narrow.hasStackedTracks)
        #expect(!standard.hasStackedTracks)
        let narrowAccount = try #require(narrow[.account])
        let standardAccount = try #require(standard[.account])
        #expect(MenuBarMeterColumns.visibleAccountName("Claude account 1", width: narrowAccount.width) == "Claude account 1")
        #expect(MenuBarMeterColumns.visibleAccountName("Personal workspace", width: narrowAccount.width) != "Personal workspace")
        #expect(standardAccount.width >= MenuBarMeterColumns.inlineAccountMinimum)
        #expect(MenuBarMeterColumns.visibleAccountName("Claude account 1", width: standardAccount.width) == "Claude account 1")
    }

    @Test func longMenuBarNameUsesTheLongestPrefixThatFits() {
        let name = "Personal workspace"
        let prefix = "Personal work…"
        let text = MenuBarMeterColumns.name
        let width = LedgerMetrics.accountNameInset + (text.width(prefix) + text.width("Personal works…")) / 2
        #expect(MenuBarMeterColumns.visibleAccountName(name, width: width) == prefix)
        #expect(MenuBarMeterColumns.visibleAccountName(name, width: LedgerMetrics.accountNameInset + text.width(name) + 1) == name)
    }

    @Test(arguments: [CGFloat(1), 2])
    func allBreakpointsAtBothBackingScales(scale: CGFloat) throws {
        typealias Columns = PDSFittedColumns<String>
        let columns = Columns(columns: [
            .init("account", .elideWithReveal(minimum: 74.3)),
            .init("limit", .compactable(full: 164.3, compact: 94.3, wrapped: 49.3)),
            .init("label", .stack(99.3)),
            .init("left", .required(39.3), alignment: .trailing)
        ], spacing: PDS.Space.xs, scale: scale, expanding: "account", stackInset: PDS.Space.l)
        let pixel = 1 / scale
        for (mode, next) in zip(Columns.Mode.allCases, Columns.Mode.allCases.dropFirst()) {
            let breakpoint = columns.minimumWidth(for: mode)
            #expect(columns.resolve(width: breakpoint - pixel).mode == next)
            for width in [breakpoint, breakpoint + pixel] {
                let plan = columns.resolve(width: width)
                let left = try #require(plan["left"])
                let label = try #require(plan["label"])
                #expect(plan.mode == mode)
                #expect(left.x + left.width == width)
                #expect(label.isStacked == plan.hasStackedTracks)
            }
        }
    }

    @Test
    func namesKeepWholeWordsBeforeTheReveal() {
        let text = MenuBarMeterColumns.name
        #expect(text.elided("Personal finance", to: text.width("Personal fina…")) == "Personal…")
        #expect(text.elided("platform-operations@example.com", to: text.width("platform…")) == "platform…")
        #expect(text.elided("Personal", to: text.width("Personal")) == "Personal")
    }

    @Test(arguments: [1, 2], [false, true])
    func mixedEightCharacterLabelKeepsTwoPointsBelowPaint(scale: Int, dark: Bool) throws {
        let tuning = MenuBarMeterTuning(showNumber: true, labelWeight: .bold, showPaceTick: true,
                                       ringLineWidth: 2.5, markScale: 0.85, iconSize: .plus60, textSize: .xl)
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark), tuning: tuning, heightLimit: 30)
        let summary = MenuBarSummary(text: "37%", providerID: .claude, detail: nil, isNeutral: false)
        let mixed = "gypqjç🌏★"
        #expect(MenuBarMeterSelection.Item.trimmedLabel(mixed) == mixed)
        let image = renderer.image(meters: [
            MenuBarMeter(summary: summary, fill: 0.37, badge: "WWWWWWWW"),
            MenuBarMeter(summary: summary, fill: 0.37, badge: mixed),
            MenuBarMeter(summary: summary, fill: 0.37)
        ])
        let raster = try rasterize(image, scale: scale)
        // Ignore very faint antialiasing, as in the Phase 1 painted-ink measurement.
        let lastInk = try #require((0..<raster.pixelsHigh).reversed().first { row in
            (0..<raster.pixelsWide).contains { raster.colorAt(x: $0, y: row)?.alphaComponent ?? 0 >= 28.0 / 255 }
        })
        let clearance = CGFloat(raster.pixelsHigh - 1 - lastInk) / CGFloat(scale)
        #expect(clearance >= 2)
    }

    private func rasterize(_ image: NSImage, scale: Int) throws -> NSBitmapImageRep {
        let pixelsWide = Int(image.size.width) * scale
        let pixelsHigh = Int(image.size.height) * scale
        let context = try #require(CGContext(data: nil, width: pixelsWide, height: pixelsHigh,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    }

    private func naturalTextWidth(_ text: String, font: Font) -> CGFloat {
        NSHostingView(rootView: Text(verbatim: text).font(font).fixedSize()).fittingSize.width
    }

    private func longer(_ text: String, font: PDSFittedText) -> String {
        var expanded = text
        while font.width(expanded) < 1.30 * font.width(text) { expanded += " allowance" }
        return expanded
    }
}
