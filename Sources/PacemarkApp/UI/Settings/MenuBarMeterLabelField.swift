#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct MenuBarMeterLabelField: View {
    let value: String
    let accountLabel: String
    var settingsCell: String?
    static let placeholder = "Add label"
    // AppKit counterpart of PDS.Typography.smallControl for sizing the native field.
    private static let font = NSFont.systemFont(ofSize: PDS.Typography.smallControlSize, weight: .semibold)
    private static let widestDraftSample = String(repeating: "🧑🏽‍💻", count: 8)
    // Keep the placeholder visible while reserving the inline space for the
    // account and its plan. Wider drafts scroll in the native editor.
    static let inlineWidth = width(sample: placeholder, saved: [])
    let onCommit: (String?) -> Void
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField("Label", text: $draft, prompt: Text(Self.placeholder).foregroundStyle(PDS.Ink.inkTertiary))
            .font(PDS.Typography.smallControl)
            .multilineTextAlignment(.leading)
            .pdsSettingsTableCellColumn(settingsCell)
            .frame(maxWidth: .infinity)
            .controlSize(.small)
            .focused($editing)
            .help(value.isEmpty ? "Menu bar label. Up to eight characters." : value)
            .accessibilityLabel("Menu bar label for \(accountLabel)")
            .onAppear { draft = value }
            .onChange(of: value) { _, value in if !editing { draft = value } }
            .onChange(of: editing) { _, editing in if !editing { commit() } }
            .onSubmit { editing = false }
            .onDisappear { if editing { commit() } }
    }

    static func width(saved: [String]) -> CGFloat {
        width(sample: widestDraftSample, saved: saved)
    }

    private static func width(sample: String, saved: [String]) -> CGFloat {
        let fit = PDSFittedText(font: font)
        let cell = NSTextFieldCell(textCell: Self.placeholder)
        cell.font = font
        cell.controlSize = .small
        cell.isBezeled = true
        cell.bezelStyle = .roundedBezel
        let chrome = max(0, cell.cellSize.width - fit.width(Self.placeholder))
        // Give normal drafts room from the first keystroke. Unbounded combining
        // marks can scroll in the native editor and the saved value is in its help.
        let draftWidth = fit.width(sample)
        let savedWidth = saved.map(fit.width).max() ?? 0
        return chrome + min(max(draftWidth, savedWidth), 2 * draftWidth)
    }

    private func commit() {
        let edited = MenuBarMeterSelection.Item.trimmedLabel(draft)
        if edited != value { onCommit(edited) }
        draft = edited
    }
}
