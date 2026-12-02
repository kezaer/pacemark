import AppKit
import SwiftUI

/// A bordered native pop-up for a single form choice.
struct SettingsPopUpMenu: NSViewRepresentable {
    struct Item: Equatable {
        let id: String
        let title: String
    }

    let items: [Item]
    let selected: String
    let accessibilityLabel: String
    var identifier: String?
    let onChoose: (String) -> Void

    final class Button: NSPopUpButton {
        var choose: ((String) -> Void)?

        @objc func didChoose() {
            guard let id = selectedItem?.representedObject as? String else { return }
            choose?(id)
        }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button(frame: .zero, pullsDown: false)
        // VL2 (fix round 2): regular size, the 24 pt of the numeric fields and steppers beside it.
        button.controlSize = .regular
        // Tabular figures, like the SwiftUI text around it.
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: .regular)
        button.target = button
        button.action = #selector(Button.didChoose)
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.menu = Self.makeMenu(items: items)
        if let index = items.firstIndex(where: { $0.id == selected }) {
            button.selectItem(at: index)
        }
        button.choose = onChoose
        button.setAccessibilityLabel(accessibilityLabel)
        if let identifier { button.setAccessibilityIdentifier(identifier) }
        button.isEnabled = context.environment.isEnabled
        button.sizeToFit()
    }

    /// M7 (fix round 2): menu items built directly, so equal titles stay separate items
    /// (`addItem(withTitle:)` collapses duplicates).
    static func makeMenu(items: [Item]) -> NSMenu {
        let menu = NSMenu()
        for item in items {
            let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            entry.representedObject = item.id
            menu.addItem(entry)
        }
        return menu
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}
