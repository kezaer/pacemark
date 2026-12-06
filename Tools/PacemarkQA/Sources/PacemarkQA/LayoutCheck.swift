import AppKit
import ApplicationServices
import CoreText
import PacemarkSharedUI

private struct Element {
    let role: String
    let id: String
    let title: String
    let frame: CGRect
    var isCard: Bool { id == "pds.card" || id.hasPrefix("popover.card.") }
    var description: String { "\(role) \(title) \(frame)" }
    let truncated: Bool
    let visibleRange: [Int]?

    var isLedgerName: Bool { id == "ledger.account.name" }
    var isFooterStatus: Bool { id == "popover.footer.status" }

    var hasOpticalLeadingInk: Bool {
        isLedgerName || isFooterStatus || id == "ledger.account.identity"
            || id == "ledger.account.helpLine" || id == "ledger.resetError"
    }

    var leadingInk: CGFloat {
        guard hasOpticalLeadingInk, let first = title.first else { return frame.minX }
        let font: NSFont = if isLedgerName || id == "ledger.account.identity" {
            .systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold)
        } else if isFooterStatus {
            .monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .regular)
        } else {
            .systemFont(ofSize: PDS.Typography.secondarySize)
        }
        let glyph = NSAttributedString(string: String(first), attributes: [.font: font])
        let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(glyph), .useGlyphPathBounds)
        return frame.minX + ink.minX
    }

    var hasOpticalTrailingInk: Bool { id.hasPrefix("ledger.trailing.") }

    var trailingInk: CGFloat {
        guard hasOpticalTrailingInk, let last = title.last else { return frame.maxX }
        let size = id == "ledger.trailing.value" ? PDS.Typography.rowTitleSize : PDS.Typography.secondarySize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let glyph = NSAttributedString(string: String(last), attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(glyph)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return frame.maxX - (CTLineGetTypographicBounds(line, nil, nil, nil) - ink.maxX)
    }
}

private func element(_ node: AXUIElement) -> Element? {
    var point = CGPoint.zero, size = CGSize.zero
    guard let position = value(node, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
          let dimensions = value(node, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
          AXValueGetValue(position as! AXValue, .cgPoint, &point),
          AXValueGetValue(dimensions as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
    let role = string(node, kAXRoleAttribute)
    let text = role == "AXStaticText" ? string(node, kAXValueAttribute) : string(node, kAXTitleAttribute)
    let title = text.isEmpty ? string(node, kAXDescriptionAttribute) : text
    var visible = CFRange()
    let range = value(node, kAXVisibleCharacterRangeAttribute)
    let hasRange = !title.isEmpty && title == (value(node, kAXValueAttribute) as? String) && range.map {
        CFGetTypeID($0) == AXValueGetTypeID() && AXValueGetValue($0 as! AXValue, .cfRange, &visible)
    } ?? false
    let truncated = hasRange && (visible.location != 0 || visible.length < title.utf16.count)
    return Element(role: role, id: string(node, kAXIdentifierAttribute), title: title,
                   frame: CGRect(origin: point, size: size), truncated: truncated,
                   visibleRange: hasRange ? [visible.location, visible.length] : nil)
}

private func fixturePID(_ root: AXUIElement) throws -> pid_t {
    var pid: pid_t = 0
    guard AXUIElementGetPid(root, &pid) == .success else { throw Failure("Cannot identify fixture window") }
    return pid
}

private func textLabelFrame(_ node: AXUIElement, control: Element) -> CGRect? {
    guard !control.title.isEmpty,
          let title = value(node, kAXTitleUIElementAttribute), CFGetTypeID(title) == AXUIElementGetTypeID(),
          let label = element(title as! AXUIElement), label.role == kAXStaticTextRole,
          label.title == control.title, label.frame != control.frame else { return nil }
    return label.frame
}

func checkLayout(_ root: AXUIElement, statusItem: Bool, expectNoCards: Bool, accounts: Bool,
                 geometryOnly: Bool = false) throws {
    var violations: [String] = []
    let windowActive = NSRunningApplication(processIdentifier: try fixturePID(root))?.isActive == true
    if windowActive {
        violations.append("Fixture is active; QA captures require an inactive window")
    }
    var contrastText: [[Double]] = []
    var guidePairs = 0
    var cards = 0
    let controls = ["AXLink", "AXHeading", "AXStaticText", "AXButton", "AXPopUpButton", "AXCheckBox", "AXSwitch",
                    "AXRadioButton", "AXTextField", "AXDateTimeArea", "AXSlider"]
    let labeledControls: Set = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXSwitch",
                                "AXDisclosureTriangle"]
    func inspect(_ node: AXUIElement, _ card: Element) {
        cards += 1
        var guides: [Element] = [], items: [Element] = [], leaves: [Element] = [], dividers: [Element] = [], rows: [(Element, [Element])] = []
        var disabledText: [Element] = []
        var formFrames: [CGRect] = []
        func collect(_ parent: AXUIElement, row: Int?, disabled: Bool) {
            for child in value(parent, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                let isDisabled = disabled || (value(child, kAXEnabledAttribute) as? NSNumber)?.boolValue == false
                let item = element(child)
                var owner = row
                if let item {
                    if item.id == "pds.form.bounds" { formFrames.append(item.frame) }
                    if item.id.hasPrefix("pds.heading.") || item.id.hasPrefix("pds.cell.") { guides.append(item); continue }
                    if item.id == "pds.item" { items.append(item); continue }
                    if item.isCard { continue }
                    if item.id == "pds.divider" { dividers.append(item); continue }
                    if item.id == "pds.row" { owner = rows.count; rows.append((item, [])) }
                    // Measure the native segmented control’s outer frame for row padding.
                    // Its individual buttons have asymmetric bezel insets.
                    if item.role == "AXRadioGroup", let owner { rows[owner].1.append(item) }
                    if controls.contains(item.role) {
                        leaves.append(item)
                        if isDisabled && item.role == "AXStaticText" && !item.title.isEmpty { disabledText.append(item) }
                        if let owner { rows[owner].1.append(item) }
                        continue
                    }
                }
                collect(child, row: owner, disabled: isDisabled)
            }
        }
        collect(node, row: nil, disabled: false)
        // Offscreen AX descendants can be available before SwiftUI lays them out.
        // Only the content currently painted inside the captured scroll viewport is evidence.
        var viewport = element(root)?.frame ?? card.frame
        var ancestor = node
        while let parent = value(ancestor, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() {
            ancestor = parent as! AXUIElement
            if string(ancestor, kAXRoleAttribute) == "AXScrollArea", let scroll = element(ancestor) {
                viewport = viewport.intersection(scroll.frame)
            }
            if CFEqual(ancestor, root) { break }
        }
        let layoutItems = (dividers + leaves + items).sorted { $0.frame.midY < $1.frame.midY }
        // The compatibility popover propagates the fragment ID to individual account
        // rows. Those frames sit inside the card padding already.
        let measuresCardInsets = card.id == "pds.card" || !items.isEmpty
        leaves = leaves.filter { viewport.intersects($0.frame) }
        dividers = dividers.filter { viewport.intersects($0.frame) }
        if let window = element(root)?.frame {
            for item in disabledText where viewport.contains(item.frame) {
                let f = item.frame
                contrastText.append([(f.minX - window.minX) / window.width, (f.minY - window.minY) / window.height,
                                     f.width / window.width, f.height / window.height])
            }
        }
        for (i, item) in leaves.enumerated() {
            let f = item.frame
            let inset = PDS.Metrics.cardHorizontalInset
            let leading = item.leadingInk - card.frame.minX
            let leadingTolerance = item.hasOpticalLeadingInk ? 0.5 : 0
            let trailing = card.frame.maxX - item.trailingInk
            let trailingTolerance = item.hasOpticalTrailingInk ? 0.5 : 0
            if measuresCardInsets && (leading < inset - leadingTolerance || trailing < inset - trailingTolerance) {
                violations.append("Card inset below 12pt: \(item.description) in \(card.frame)")
            }
            if item.truncated { violations.append("Truncated: \(item.title)") }
            for divider in dividers where divider.frame.maxX > f.minX && divider.frame.minX < f.maxX {
                let gap = max(divider.frame.minY - f.maxY, f.minY - divider.frame.maxY)
                if (gap * 2).rounded() / 2 < 8 { violations.append("Divider clearance \(gap)pt: \(item.title)") }
            }
            for other in leaves.dropFirst(i + 1) {
                let overlap = f.intersection(other.frame)
                if overlap.width > 0 && overlap.height > 0 {
                    violations.append("Overlap: \(item.description) / \(other.description)")
                }
            }
        }
        for (row, contents) in rows where !contents.isEmpty && viewport.contains(row.frame) {
            let bounds = contents.reduce(CGRect.null) { $0.union($1.frame) }
            // AXGroup hugs its descendants and can omit outer padding entirely. The
            // PDS marker covers the rendered row, including the top and bottom gutters.
            let frame = formFrames.filter { $0.contains(row.frame) }.min { $0.height < $1.height } ?? row.frame
            let above = bounds.minY - frame.minY
            let below = frame.maxY - bounds.maxY
            if abs(above - below) > 1 {
                violations.append("Unequal row padding: \(contents.first?.title ?? "") (\(above)/\(below) pt)")
            }
        }
        for (index, item) in layoutItems.enumerated() where item.id == "pds.divider" && viewport.contains(item.frame) {
            if index == 0 || index == layoutItems.count - 1 || layoutItems[index - 1].id == item.id {
                violations.append("Leading, trailing or consecutive divider at y=\(item.frame.midY)")
            }
        }
        for header in guides where header.id.hasPrefix("pds.heading.") {
            let column = String(header.id.dropFirst("pds.heading.".count))
            for cell in guides where cell.id == "pds.cell." + column {
                guidePairs += 1
                let trailing = column.hasPrefix("number.")
                let delta = trailing ? header.frame.maxX - cell.frame.maxX : header.frame.minX - cell.frame.minX
                if abs(delta) > 1 { violations.append("Column \(column) misaligned by \(delta)pt: \(header.description) / \(cell.description)") }
            }
        }
    }
    if !geometryOnly && statusItem {
        var images: [Element] = []
        walk(root) { node, _ in
            if let image = element(node), image.role == kAXImageRole { images.append(image) }
        }
        if images.count != 1 { violations.append("Expected one accessible status item image") }
        for image in images {
            if image.title.isEmpty { violations.append("Status item has no accessible reading") }
            if element(root)?.frame.contains(image.frame) != true {
                violations.append("Status item artwork extends outside its panel")
            }
        }
    } else if !geometryOnly {
        walk(root) { node, _ in
            let id = string(node, kAXIdentifierAttribute)
            if (id == "pds.card" || id.hasPrefix("popover.card.")), let card = element(node) { inspect(node, card) }
        }
        if expectNoCards {
            if cards != 0 { violations.append("Expected no cards, found \(cards)") }
        } else if cards == 0 {
            violations.append("No measurable cards")
        }
    }
    var geometry: [[String: Any]] = []
    var origin: [CGFloat] = []
    var accountNodes: [AccountLayoutNode] = []
    if let window = element(root)?.frame {
        origin = [window.minX, window.minY]
        let ledgerNameMetrics = PDSOpticalLayout.TextMetrics(
            font: .systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold)
        )
        let ledgerHeadingMetrics = PDSOpticalLayout.TextMetrics(
            font: .systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        )
        let footerMetrics = PDSOpticalLayout.TextMetrics(font: .systemFont(ofSize: PDS.Typography.secondarySize))
        func record(_ node: AXUIElement, parent: Int, enabled: Bool) {
            var owner = parent
            let active = enabled && (value(node, kAXEnabledAttribute) as? NSNumber)?.boolValue != false
            if let e = element(node) {
                owner = geometry.count
                let textValue = (value(node, kAXValueAttribute) as? String) ?? ""
                if accounts {
                    accountNodes.append(.init(id: e.id, role: e.role, title: e.title, value: textValue,
                                              frame: e.frame, parent: parent >= 0 ? parent : nil, truncated: e.truncated))
                }
                let top = e.frame.minY - window.minY
                var item: [String: Any] = ["role": e.role, "id": e.id, "title": e.title, "parent": parent,
                                           "enabled": active, "value": textValue, "x": e.frame.minX - window.minX, "y": top,
                                           "placeholder": string(node, kAXPlaceholderValueAttribute),
                                           "subrole": string(node, kAXSubroleAttribute),
                                           "w": e.frame.width, "h": e.frame.height, "inkX": e.leadingInk - window.minX]
                let textMetrics: PDSOpticalLayout.TextMetrics? = if e.isLedgerName {
                    ledgerNameMetrics
                } else if e.id == "pds.card.title" {
                    ledgerHeadingMetrics
                } else if e.id == "ledger.account.detailLabel" {
                    PDSOpticalLayout.TextMetrics(font: .systemFont(ofSize: PDS.Typography.secondarySize))
                } else if e.isFooterStatus {
                    footerMetrics
                } else {
                    nil
                }
                if let textMetrics {
                    let baseline = top + textMetrics.baseline(in: e.frame.height)
                    let capCenter = top + textMetrics.capCenter(in: e.frame.height)
                    item["baselineY"] = baseline
                    item["capCenterY"] = capCenter
                    item["capTopY"] = 2 * capCenter - baseline
                }
                if let range = e.visibleRange { item["visibleCharacterRange"] = range }
                if labeledControls.contains(e.role), let label = textLabelFrame(node, control: e) {
                    item["labelFrame"] = [label.minX - window.minX, label.minY - window.minY, label.width, label.height]
                }
                geometry.append(item)
            }
            for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                record(child, parent: owner, enabled: active)
            }
        }
        record(root, parent: -1, enabled: true)
    }
    let accountsText = measureAccountLayout(accountNodes)
    if accounts {
        violations.append(contentsOf: accountsText.compactMap { item in
            item.problem.map { "Accounts \(item.cell) / \(item.text): \($0)" }
        })
        if accountsText.isEmpty { violations.append("No measurable account row text") }
    }
    let report: [String: Any] = ["windowActive": windowActive, "origin": origin, "geometry": geometry, "cards": cards, "columnPairs": guidePairs,
                                 "disabledTextFrames": contrastText, "violations": violations,
                                 "accountsText": accountsText.map(\.json)]
    let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}
