import CoreGraphics
import Testing
@testable import PacemarkQA

struct AccountsLayoutTests {
    @Test func rejectsOriginalMinimumWidthClipping() throws {
        // The pre-fix live capture allocated 60×16pt to Fixture Owned and
        // 26×14pt to Signed out at 720pt. Neither frame shows the full string.
        let reading = measureAccountLayout([
            window,
            node("accounts.cell.identity", 310, 100, 90, 50, parent: 0),
            node("accounts.bounds.identity", 310, 100, 90, 50, parent: 1),
            node("", 310, 100, 60, 16, parent: 1, role: "AXTextField", title: "Account name for Fixture Owned",
                 value: "Fixture Owned"),
            node("accounts.row.secondary", 310, 120, 26, 14, parent: 1, role: "AXStaticText", title: "Signed out"),
        ])
        #expect(reading.map(\.text) == ["Fixture Owned", "Signed out"])
        #expect(reading.allSatisfy { $0.problem == "text does not fit its frame" })
    }

    @Test func wrappedNameUsesItsDisplayMarkerInsteadOfTheSingleLineEditor() throws {
        let name = "International Research and Development"
        let reading = try #require(measureAccountLayout([
            window,
            node("accounts.cell.identity", 310, 100, 175, 42, parent: 0),
            node("accounts.bounds.identity", 310, 100, 175, 42, parent: 1),
            node("accounts.cell.nameEditor", 310, 100, 173, 16, parent: 1),
            node("accounts.displayName", 310, 100, 169, 32, parent: 3),
            node("", 310, 100, 173, 16, parent: 3, role: "AXTextField", title: "Account name for \(name)",
                 value: name, truncated: true),
        ]).first)
        #expect(reading.frame.height == 32)
        #expect(reading.problem == nil)
    }

    @Test(arguments: [
        CGRect(x: 310, y: 100, width: 94, height: 22),
        CGRect(x: 310, y: 100, width: 108, height: 18),
    ]) func rejectsMergedSourceOverflowOnEitherAxis(bounds: CGRect) throws {
        let reading = try #require(measureAccountLayout([
            window,
            node("accounts.cell.source", 310, 100, 150, 60, parent: 0),
            node("accounts.bounds.source", bounds.minX, bounds.minY, bounds.width, bounds.height, parent: 1),
            node("accounts.button.chip", 310, 100, 97, 22, parent: 1, title: "Separate + CLI"),
        ]).first)
        #expect(reading.problem == "outside its cell on at least one axis")
    }

    @Test func reportsAVisibleSourceCellWithNoLabel() throws {
        let reading = try #require(measureAccountLayout([
            window,
            node("accounts.cell.source", 310, 100, 108, 22, parent: 0),
            node("accounts.bounds.source", 310, 100, 108, 22, parent: 1),
        ]).first)
        #expect(reading.problem == "missing or collapsed")
    }

    @Test(arguments: [70.0, 50.0]) func measuresNeedsActionInTheLastReadColumn(width: CGFloat) throws {
        let reading = try #require(measureAccountLayout([
            window,
            node("accounts.cell.lastRead", 450, 100, 82, 22, parent: 0),
            node("accounts.bounds.lastRead", 450, 100, 82, 22, parent: 1),
            node("accounts.row.lastReadChip", 450, 100, width, 16, parent: 1,
                 role: "AXStaticText", title: "Needs action"),
        ]).first)
        #expect(reading.text == "Needs action")
        #expect(reading.cell == "lastRead")
        #expect((reading.problem == nil) == (width == 70))
    }

    @Test(arguments: [80.0, 24.0]) func measuresSheetChoiceTitleOutsideItsCombinedButton(width: CGFloat) throws {
        let readings = measureAccountLayout([
            window,
            node("", 150, 100, 420, 360, parent: 0, role: "AXSheet"),
            node("accounts.cell.sheetChoice", 165, 160, 390, 90, parent: 1),
            node("accounts.bounds.sheetChoice", 165, 160, 390, 90, parent: 2),
            node("accounts.sheet.choice", 210, 182, width, 16, parent: 2, title: "Existing CLI"),
            node("accounts.sheet.choice", 175, 170, 370, 44, parent: 2,
                 role: "AXButton", title: "Existing CLI, Default CLI or another folder"),
        ])
        #expect(readings.map(\.text) == ["Existing CLI"])
        let reading = try #require(readings.first)
        #expect(reading.inSheet)
        #expect(reading.cell == "sheetChoice")
        #expect((reading.problem == nil) == (width == 80))
    }

    private var window: AccountLayoutNode { node("", 0, 0, 720, 600, parent: nil, role: "AXWindow") }

    private func node(
        _ id: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
        parent: Int?, role: String = "AXUnknown", title: String = "", value: String = "", truncated: Bool = false
    ) -> AccountLayoutNode {
        .init(id: id, role: role, title: title, value: value,
              frame: CGRect(x: x, y: y, width: width, height: height), parent: parent, truncated: truncated)
    }
}
