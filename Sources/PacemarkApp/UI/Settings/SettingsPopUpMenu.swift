import AppKit
import SwiftUI

/// Fix round 1 (V4): the one dropdown of the Notifications pane, a small bordered native
/// pop-up like the reminder unit picker, so Moment, Accounts and the unit share height, bezel
/// and chevron. Single choice shows the chosen item; `summary` turns it into a checklist whose
/// title stays the summary (Accounts) and whose items toggle.
struct SettingsPopUpMenu: NSViewRepresentable {
    struct Item: Equatable {
        let id: String
        let title: String
        var isOn = false
    }

    let items: [Item]
    var selected: String?
    /// A checklist: this text is the button's title and items show their own state.
    var summary: String?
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
        // Tabular figures, like the SwiftUI text around it ("3 of 5 accounts").
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: .regular)
        button.target = button
        button.action = #selector(Button.didChoose)
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.menu = Self.makeMenu(items: items, summary: summary)
        if summary != nil {
            button.selectItem(at: 0)
        } else if let index = items.firstIndex(where: { $0.id == selected }) {
            button.selectItem(at: index)
        }
        let isChecklist = summary != nil
        // L4: no strong reference from the button's own closure back to it.
        button.choose = { [weak button] id in
            onChoose(id)
            if isChecklist { button?.selectItem(at: 0) }
        }
        button.setAccessibilityLabel(accessibilityLabel)
        if let identifier { button.setAccessibilityIdentifier(identifier) }
        button.isEnabled = context.environment.isEnabled
        button.sizeToFit()
    }

    /// M7 (fix round 2): menu items built directly, so equal titles stay separate items
    /// (`addItem(withTitle:)` collapses duplicates).
    static func makeMenu(items: [Item], summary: String?) -> NSMenu {
        let menu = NSMenu()
        if let summary {
            // The hidden first item carries the title the closed button shows.
            let title = NSMenuItem(title: summary, action: nil, keyEquivalent: "")
            title.isHidden = true
            menu.addItem(title)
        }
        for item in items {
            let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            entry.representedObject = item.id
            if summary != nil { entry.state = item.isOn ? .on : .off }
            menu.addItem(entry)
        }
        return menu
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}
