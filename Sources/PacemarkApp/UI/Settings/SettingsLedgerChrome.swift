#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct SettingsLedgerTile<Accessory: View, Content: View>: View {
    let title: String?
    let titleAccessibilityLabel: String?
    let provider: ProviderID?
    let providerGlyph: MenuBarGlyphKind?
    @ViewBuilder let caption: () -> Accessory
    @ViewBuilder let content: () -> Content

    init(title: String?, provider: ProviderID? = nil, providerGlyph: MenuBarGlyphKind? = nil,
         titleAccessibilityLabel: String? = nil,
         @ViewBuilder caption: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.titleAccessibilityLabel = titleAccessibilityLabel
        self.provider = provider
        self.providerGlyph = providerGlyph
        self.caption = caption
        self.content = content
    }

    init(accountsProvider title: String, provider: ProviderID, providerGlyph: MenuBarGlyphKind,
         titleAccessibilityLabel: String,
         @ViewBuilder actions: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, provider: provider, providerGlyph: providerGlyph, titleAccessibilityLabel: titleAccessibilityLabel,
                  caption: actions, content: content)
    }

    var body: some View {
        PDSCard(title, titleAccessibilityLabel: titleAccessibilityLabel, mark: {
            if let provider { ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark, glyph: providerGlyph) }
        }, accessory: caption, content: content)
    }
}

extension SettingsLedgerTile where Accessory == EmptyView {
    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, caption: { EmptyView() }, content: content)
    }
}

typealias SettingsLedgerHelp = PDSHelpText

struct SettingsLedgerControlRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        PDSRow { Text(title).font(PDS.Typography.body) } trailing: { control() }
    }
}

typealias SettingsLedgerSwitch = PDSToggleRow

struct SettingsTableHeading: View {
    @Environment(\.isEnabled) private var enabled
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(PDS.Typography.sectionLabel)
            .foregroundStyle(enabled ? PDS.Ink.inkSecondary : PDS.Ink.disabledText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum SettingsTableColumn: String, Sendable {
    case account, limit, weekly, visibility, paceColor, attempt, expires, remaining
}

typealias SettingsTableTracks = PDSFittedColumns<SettingsTableColumn>

@MainActor enum SettingsTableText {
    static let heading = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold))
    static let caption = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.secondarySize))
    static let number = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .regular))

    // Leave enough room to identify an account even when every fixed track is at its widest.
    static let identityMinimum = PDS.Space.xl * 5

    static func wrapping(_ values: [String], heading title: String, text: PDSFittedText, chrome: CGFloat = 0)
        -> SettingsTableTracks.Policy {
        let headingWidth = heading.width(title)
        let full = max(headingWidth, chrome + (values.map { text.width($0) }.max() ?? 0))
        let longestWord = values.flatMap { $0.split(whereSeparator: \.isWhitespace) }
            .map { text.width(String($0)) }.max() ?? 0
        return .compactable(full: full, compact: full, wrapped: max(headingWidth, longestWord + chrome))
    }
}
