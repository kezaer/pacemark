import AppKit
import ApplicationServices
import PacemarkSharedUI

struct AccountLayoutNode {
    let id: String
    let role: String
    let title: String
    let value: String
    let frame: CGRect
    let parent: Int?
    let truncated: Bool
}

struct AccountTextMeasurement {
    let text: String
    let cell: String
    let frame: CGRect
    let bounds: CGRect?
    let inSheet: Bool
    let problem: String?

    var json: [String: Any] {
        ["text": text, "cell": cell, "inSheet": inSheet, "fits": problem == nil,
         "width": frame.width, "height": frame.height,
         "cellWidth": bounds?.width ?? 0, "cellHeight": bounds?.height ?? 0]
    }
}

func measureAccountLayout(_ nodes: [AccountLayoutNode]) -> [AccountTextMeasurement] {
    guard let window = nodes.first else { return [] }
    func ancestors(of index: Int) -> [Int] {
        var chain: [Int] = []
        var parent = nodes[index].parent
        while let index = parent {
            chain.append(index)
            parent = nodes[index].parent
        }
        return chain
    }
    let markers = Dictionary(grouping: nodes.indices.filter {
        nodes[$0].id.hasPrefix("accounts.bounds.") || nodes[$0].id == "accounts.displayName"
    }, by: { nodes[$0].id })
    func marker(_ id: String, inside group: Int) -> CGRect? {
        markers[id]?.first { ancestors(of: $0).contains(group) }.map { nodes[$0].frame }
    }
    func isVisible(_ frame: CGRect, inside chain: [Int]) -> Bool {
        let viewport = chain.reduce(window.frame) { bounds, ancestor in
            let container = nodes[ancestor]
            return [kAXScrollAreaRole, kAXSheetRole].contains(container.role) ? bounds.intersection(container.frame) : bounds
        }
        // Partially scrolled rows are measured when their full frame enters the viewport.
        return frame.minY >= viewport.minY - 1 && frame.maxY <= viewport.maxY + 1
    }
    let measurements: [AccountTextMeasurement] = nodes.indices.compactMap { index in
        let node = nodes[index]
        let style: AccountTextStyle
        let text: String
        var frame = node.frame
        var truncated = node.truncated
        let chain = ancestors(of: index)
        switch (node.id, node.role) {
        case (_, "AXTextField") where node.title.hasPrefix("Account name for "):
            text = node.value
            style = .name
            if let editor = chain.first(where: { nodes[$0].id == "accounts.cell.nameEditor" }),
               let display = marker("accounts.displayName", inside: editor) {
                frame = display
                // The live editor is single-line. Its AX visible range measures the editing
                // control, while the unfocused name is the separate multiline display above it.
                truncated = false
            }
        case ("accounts.row.name", "AXStaticText"): text = node.title; style = .name
        case ("accounts.row.heading", "AXStaticText"), ("accounts.row.heading", "AXHeading"):
            text = node.title; style = .heading
        case ("accounts.row.secondary", "AXStaticText"): text = node.title; style = .secondary
        case ("accounts.row.source", "AXStaticText"): text = node.title; style = .source
        case ("accounts.row.path", "AXStaticText"), ("accounts.row.receipt", "AXStaticText"):
            text = node.title; style = .receipt
        case ("accounts.row.badge", "AXStaticText"): text = node.title; style = .badge
        case ("accounts.row.sourceChip", "AXStaticText"), ("accounts.row.lastReadChip", "AXStaticText"):
            text = node.title; style = .singleLineChip
        case ("accounts.sheet.title", "AXStaticText"), ("accounts.sheet.choice", "AXUnknown"):
            text = node.title; style = .name
        case ("accounts.sheet.button", _): text = node.title; style = .sheetButton
        case ("accounts.button.chip", _): text = node.title; style = .chipButton
        case ("accounts.button.native", _): text = node.title; style = .nativeButton
        case ("accounts.row.menu", _): text = "Account actions"; style = .glyph
        default: return nil
        }
        let inSheet = chain.contains { nodes[$0].role == kAXSheetRole }
        guard !text.isEmpty, isVisible(frame, inside: chain) else { return nil }

        let column = chain.first {
            nodes[$0].id.hasPrefix("accounts.cell.") && nodes[$0].id != "accounts.cell.nameEditor"
        }
        let cell = column.map { String(nodes[$0].id.dropFirst("accounts.cell.".count)) } ?? ""
        let bounds = column.flatMap { marker("accounts.bounds." + cell, inside: $0) }
        let missingDisplayBounds = node.role == kAXTextFieldRole && chain.contains {
            nodes[$0].id == "accounts.cell.nameEditor" && marker("accounts.displayName", inside: $0) == nil
        }
        let problem = if missingDisplayBounds {
            "missing the wrapped name’s display bounds"
        } else if truncated || !style.fits(text, in: frame) {
            "text does not fit its frame"
        } else if let bounds {
            bounds.insetBy(dx: -1, dy: -1).contains(frame) ? nil as String? : "outside its cell on at least one axis"
        } else {
            "missing its cell bounds"
        }
        return AccountTextMeasurement(text: text, cell: cell, frame: frame, bounds: bounds,
                                      inSheet: inSheet, problem: problem)
    }
    let requiredSourceIDs: Set<String> = [
        "accounts.row.heading", "accounts.row.sourceChip", "accounts.row.source", "accounts.button.chip",
    ]
    let sourceCellsWithLabels = Set(nodes.indices.compactMap { index -> Int? in
        guard requiredSourceIDs.contains(nodes[index].id), !nodes[index].title.isEmpty else { return nil }
        return ancestors(of: index).first { nodes[$0].id == "accounts.cell.source" }
    })
    let missingSources = markers["accounts.bounds.source", default: []].compactMap { index -> AccountTextMeasurement? in
        let chain = ancestors(of: index)
        guard let cell = chain.first(where: { nodes[$0].id == "accounts.cell.source" }),
              !sourceCellsWithLabels.contains(cell) else { return nil }
        let frame = nodes[index].frame
        guard isVisible(frame, inside: chain) else { return nil }
        return AccountTextMeasurement(text: "Source label", cell: "source", frame: frame, bounds: frame,
                                      inSheet: false, problem: "missing or collapsed")
    }
    return measurements + missingSources
}

private enum AccountTextStyle {
    case name, heading, secondary, source, receipt, badge, singleLineChip, chipButton, nativeButton, sheetButton, glyph

    func fits(_ text: String, in frame: CGRect) -> Bool {
        let font: NSFont
        switch self {
        case .name: font = .systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold)
        case .heading: font = .systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        case .secondary: font = .systemFont(ofSize: PDS.Typography.secondarySize)
        case .source: font = .systemFont(ofSize: PDS.Typography.rowTitleSize)
        case .receipt: font = .monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .regular)
        case .badge, .singleLineChip: font = .monospacedDigitSystemFont(ofSize: PDS.Typography.smallControlSize, weight: .semibold)
        case .chipButton: font = .systemFont(ofSize: PDS.SetupChip.fontSize, weight: .semibold)
        case .nativeButton: font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        case .sheetButton: font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        case .glyph: return true
        }
        let label = text as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let intrinsic = label.size(withAttributes: attributes)
        switch self {
        case .heading, .singleLineChip, .chipButton, .nativeButton, .sheetButton:
            // Native small buttons expose their bezel frame, while static text exposes its glyph frame.
            let chrome = self == .chipButton ? 2 * PDS.SetupChip.smallHorizontalPadding : 0
            let verticalChrome = self == .chipButton ? 2 * PDS.SetupChip.smallVerticalPadding : 0
            return intrinsic.width + chrome <= frame.width + 1.5
                && intrinsic.height + verticalChrome <= frame.height + 2
        default:
            let wrapped = label.boundingRect(
                with: CGSize(width: frame.width + 1, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: attributes
            )
            let widthFits = intrinsic.width <= frame.width + 1.5
                || (wrapped.width <= frame.width + 1.5 && wrapped.height > intrinsic.height + 2)
            return widthFits && wrapped.height <= frame.height + 2
        }
    }
}
