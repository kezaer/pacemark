import AppKit
import Foundation
import SwiftUI
import Testing
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
@testable import Pacemark

/// SP1: on macOS 15 the Settings window terminated whenever a swatch row's selection plate
/// slid between swatches with `matchedGeometryEffect` (AppKit's "more Update Constraints in
/// Window passes than there are views in the window"). The fix frames one plate per row from
/// the selected swatch's layout anchor. macOS 26 never showed the crash, so a hosted window
/// test on the build machine can't catch it coming back. These tests pin the two facts the fix
/// stands on instead: the plate is drawn where the selected swatch's anchor says, and no
/// Settings view slides anything with `matchedGeometryEffect`.
/// See `docs/solutions/ui/settings-matched-geometry-crash-macos15.md`.
@MainActor
@Suite(.sharedAppState)
struct SettingsSelectionPlateTests {
    nonisolated private static let swatchCount = 3
    nonisolated private static let swatchWidth: CGFloat = 60
    nonisolated private static let swatchSpacing: CGFloat = 8
    nonisolated private static let inset: CGFloat = 10

    /// A three-swatch row built from the same pieces the Settings pickers use.
    private struct PlateRow: View {
        let selection: Int

        var body: some View {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(SettingsSelectionPlateTests.swatchWidth),
                                        spacing: SettingsSelectionPlateTests.swatchSpacing),
                    count: SettingsSelectionPlateTests.swatchCount
                ),
                alignment: .leading,
                spacing: SettingsSelectionPlateTests.swatchSpacing
            ) {
                ForEach(0..<SettingsSelectionPlateTests.swatchCount, id: \.self) { index in
                    Color.clear
                        .frame(height: 40)
                        .padding(5)
                        .selectionChrome(isSelected: index == selection)
                }
            }
            .settingsSelectionGroup(value: selection)
            .padding(SettingsSelectionPlateTests.inset)
            .frame(width: 2 * SettingsSelectionPlateTests.inset
                + CGFloat(SettingsSelectionPlateTests.swatchCount) * SettingsSelectionPlateTests.swatchWidth
                + CGFloat(SettingsSelectionPlateTests.swatchCount - 1) * SettingsSelectionPlateTests.swatchSpacing,
                   alignment: .leading)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }
    }

    /// Horizontal centre, in points, of the strongly coloured pixels: the accent ring. Every
    /// other mark in the row is a neutral hairline.
    private static func accentCentreX(selection: Int) throws -> CGFloat {
        let scale: CGFloat = 2
        let renderer = ImageRenderer(content: PlateRow(selection: selection))
        renderer.scale = scale
        let image = try #require(renderer.cgImage, "the row did not render")
        let rep = NSBitmapImageRep(cgImage: image)
        var sum: CGFloat = 0
        var count: CGFloat = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let colour = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let channels = [colour.redComponent, colour.greenComponent, colour.blueComponent]
                let chroma = (channels.max() ?? 0) - (channels.min() ?? 0)
                if colour.alphaComponent > 0.5, chroma > 0.3 {
                    sum += CGFloat(x)
                    count += 1
                }
            }
        }
        try #require(count > 0, "no accent ring was drawn for selection \(selection)")
        return sum / count / scale
    }

    private static func swatchCentreX(_ index: Int) -> CGFloat {
        inset + CGFloat(index) * (swatchWidth + swatchSpacing) + swatchWidth / 2
    }

    @Test(arguments: 0..<swatchCount)
    func thePlateIsDrawnOnTheSelectedSwatch(_ selection: Int) throws {
        let centre = try Self.accentCentreX(selection: selection)
        // Within a quarter swatch of the selected column, and nearer it than any neighbour.
        #expect(abs(centre - Self.swatchCentreX(selection)) < Self.swatchWidth / 4,
                "plate centred at \(centre), swatch \(selection) at \(Self.swatchCentreX(selection))")
    }

    /// Settings sources: every file under `PacemarkApp/UI` that builds Settings chrome, plus
    /// the shared Settings tile. Found by content so a new pane is covered without editing this.
    private static func settingsSourceFiles() throws -> [URL] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PacemarkAppTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let markers = ["SettingsTile", "selectionChrome", "settingsSelectionGroup", "SettingsPaneScaffold", "SettingsView"]
        let fileManager = FileManager.default
        var files: [URL] = []
        for directory in ["Sources/PacemarkApp/UI", "Sources/PacemarkSharedUI/Settings"] {
            let url = root.appendingPathComponent(directory)
            for name in try fileManager.contentsOfDirectory(atPath: url.path) where name.hasSuffix(".swift") {
                let file = url.appendingPathComponent(name)
                let text = try String(contentsOf: file, encoding: .utf8)
                if directory.hasSuffix("Settings") || name.contains("Settings") || markers.contains(where: text.contains) {
                    files.append(file)
                }
            }
        }
        return files
    }

    @Test func noSettingsViewSlidesWithMatchedGeometryEffect() throws {
        let files = try Self.settingsSourceFiles()
        #expect(files.contains { $0.lastPathComponent == "SettingsRows.swift" }, "the Settings sources were not found")
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let offending = text.split(separator: "\n").filter { line in
                let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                return code.contains(".matchedGeometryEffect(")
            }
            #expect(offending.isEmpty, """
                \(file.lastPathComponent) uses matchedGeometryEffect. In the Settings window that \
                terminated the app on macOS 15 (SP1); frame the moving view from a layout anchor \
                instead, or re-run the macOS 15 VM matrix in \
                docs/solutions/ui/settings-matched-geometry-crash-macos15.md first.
                """)
        }
    }
}

@MainActor
@Suite(.sharedAppState)
struct SettingsPaneLayoutTests {
    enum CardContent: CaseIterable {
        case text, control, specimen

        var hasTitle: Bool { self != .specimen }
    }

    @Test(arguments: [1.0, 2.0], CardContent.allCases)
    func cardInsetsFollowTheCapBaselineAndBox(scale: CGFloat, content: CardContent) throws {
        let renderer = ImageRenderer(content: PDSCard(content.hasTitle ? "HH" : nil, accessory: { EmptyView() }) {
            switch content {
            case .text:
                Text("HH")
                    .font(PDS.Typography.body)
                    .foregroundStyle(.blue)
            case .control:
                PDSRow {
                    Text("HH").font(PDS.Typography.body)
                } trailing: {
                    Color.blue.frame(width: 20, height: 23).pdsOpticalBox()
                }
            case .specimen:
                Color.blue.frame(height: 31).pdsOpticalBox()
            }
        }
        .frame(width: 200)
        .environment(\.pdsSettingsCardInsets, true)
        .environment(\.displayScale, scale)
        .environment(\.colorScheme, .light)
        .background(.white))
        renderer.scale = scale
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var capTop = image.pixelsHigh
        var blueTop = image.pixelsHigh
        var blueBottom = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if pixel.redComponent < 0.45 && pixel.blueComponent < 0.45 { capTop = min(capTop, y) }
                if pixel.blueComponent - pixel.redComponent > 0.45 {
                    blueTop = min(blueTop, y)
                    blueBottom = max(blueBottom, y + 1)
                }
            }
        }
        try #require(blueBottom > blueTop)
        let inset = PDS.Metrics.cardHorizontalInset * scale
        #expect(abs(CGFloat(content.hasTitle ? capTop : blueTop) - inset) <= 1)
        #expect(abs(CGFloat(image.pixelsHigh - blueBottom) - inset) <= 1)
    }

    @Test(arguments: [1.0, 2.0], [720.0, 800.0])
    func sharedTableRailsFitAtAdjacentDevicePixels(scale: CGFloat, windowWidth: CGFloat) throws {
        let statuses = ["Verification required", "Started Weekly · 11:05 PM",
                        "Failed: Pacemark couldn’t start the warm-up. Verify this account in Settings and try again."]
        let limits = ["5h", "Gemini weekly", "Billing period"]
        for offset in [-1 / scale, 0, 1 / scale] {
            let detailWidth = windowWidth + offset - SettingsView.sidebarWidth - PDS.Metrics.dividerSlot
            let width = SettingsPaneScaffold<EmptyView>.cardContentWidth(in: detailWidth)
            let popover = PopoverSettingsPane.limitTracks(labels: limits, scale: scale).resolve(width: width)
            let warmUp = WarmUpSettingsTile.accountTracks(first: "Gemini 5h", second: "Gemini weekly",
                                                           statuses: statuses, hasTurnOff: true, scale: scale)
                .resolve(width: width)

            let visibility = try #require(popover[.visibility])
            let limit = try #require(popover[.limit])
            let attempt = try #require(warmUp[.attempt])
            let weekly = try #require(warmUp[.weekly])
            #expect(limit.width >= limits.map { SettingsTableText.caption.width($0) }.max() ?? 0)
            #expect(visibility.width >= SettingsTableText.heading.width("Show in popover"))
            #expect(weekly.width >= SettingsTableText.heading.width("Gemini weekly"))
            #expect(attempt.width >= SettingsTableText.heading.width("Last attempt"))
            #expect(attempt.width >= SettingsTableText.number.width("Verification") + PDS.Metrics.compactGlyphTarget)
            #expect(visibility.x + visibility.width <= width)
            #expect(attempt.x + attempt.width <= width)
            #expect(warmUp[.account]?.width ?? 0 >= SettingsTableText.identityMinimum)
        }
    }

    @Test func formPickersUseOnlyTheirNativeChrome() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PacemarkSharedUI/DesignSystem/PDS.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        for (modifier, style) in [("pdsFormPicker", "menu"), ("pdsSegmented", "segmented")] {
            let start = try #require(source.range(of: "func \(modifier)() -> some View {"))
            let end = try #require(source[start.upperBound...].firstIndex(of: "}"))
            let body = source[start.upperBound..<end]
            #expect(body.contains("pickerStyle(.\(style))"))
            #expect(!body.contains(".background"))
            #expect(!body.contains(".overlay"))
        }
    }
}
