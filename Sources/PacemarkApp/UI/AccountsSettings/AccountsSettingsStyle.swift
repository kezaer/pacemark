#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

@MainActor
enum AccountsSettingsMetrics {
    enum Track: String, Sendable { case identity, source, lastRead, actions }

    static let accountHeading = "Account"
    static let sourceHeading = "Source and plan"
    static let readHeading = "Last read"
    static let productionWidths = widths()

    struct Widths: Sendable {
        let identity: CGFloat
        let source: CGFloat
        let preferredSource: CGFloat
        let read: CGFloat

        func columns(scale: CGFloat) -> PDSFittedColumns<Track> {
            PDSFittedColumns(columns: [
                .init(.identity, .elideWithReveal(minimum: identity)),
                .init(.source, .compactable(full: preferredSource, compact: source, wrapped: source)),
                .init(.lastRead, .required(read), alignment: .trailing),
                .init(.actions, .required(PDS.Metrics.sectionHeader)),
            ], spacing: PDS.Space.s, scale: scale, expanding: .identity)
        }
    }

    static func widths(textScale: CGFloat = 1) -> Widths {
        let heading = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold))
        let action = PDSFittedText(font: .systemFont(ofSize: PDS.SetupChip.fontSize, weight: .semibold))
        let metadata = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.smallControlSize, weight: .semibold))
        let age = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .regular))
        let identityInset = MenuBarMeterGlyph.defaultSize + PDS.Space.xs
        let chipInset = 2 * PDS.Space.xs
        let sourceInset = 2 * PDS.SetupChip.smallHorizontalPadding
        let identity = max(heading.width(accountHeading), metadata.width("Remembered") + chipInset)
        let count = "\(AccountRegistry.testedEnvelope) sources"
        let source = max(heading.width(sourceHeading) * textScale, action.width(count) * textScale + sourceInset)
        let preferredSource = action.width("T3 Code + Folder") * textScale + sourceInset
        let read = max(heading.width(readHeading) * textScale,
                       age.width("999d ago") * textScale,
                       metadata.width(AccountHealth.needsAction(.setupOpen).shortLabel) * textScale + chipInset)
        return Widths(identity: identity * textScale + identityInset,
                      source: source, preferredSource: max(source, preferredSource), read: read)
    }
}

struct AccountsColumns<Identity: View, Source: View, LastRead: View, Actions: View>: View {
    var isHeading = false
    @ViewBuilder let identity: () -> Identity
    @ViewBuilder let source: () -> Source
    @ViewBuilder let lastRead: () -> LastRead
    @ViewBuilder let actions: () -> Actions
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        PDSSettingsTableRow(columns: AccountsSettingsMetrics.productionWidths.columns(scale: displayScale)) {
            cell(.identity, content: identity)
            cell(.source, minHeight: PDS.Metrics.control, content: source)
            cell(.lastRead, alignment: .trailing, content: lastRead)
            cell(.actions, alignment: .center, content: actions)
        }
    }

    @ViewBuilder private func cell<Content: View>(
        _ track: AccountsSettingsMetrics.Track, minHeight: CGFloat? = nil, alignment: Alignment = .leading,
        content: () -> Content
    ) -> some View {
        // The stack holds the column open when the builder supplies no view.
        let view = ZStack(content: content).frame(maxWidth: .infinity, minHeight: minHeight, alignment: alignment)
            .accountsCell(track.rawValue)
        if isHeading {
            view.pdsSettingsTableHeadingColumn(track.rawValue)
        } else {
            view.pdsSettingsTableCellColumn(track.rawValue)
        }
    }
}

func accountNamePrompt(visible: Bool) -> Text {
    Text("Account name").foregroundStyle(visible ? PDS.Ink.inkTertiary : Color.clear)
}

/// Shared chrome for click-to-rename account names.
enum AccountNameEditorChrome {
    static let radius: CGFloat = 4
    static let highlight = 0.06

    static func tooltip(_ name: String) -> String { "\(name)\nClick to rename this account" }
}

/// Click-to-rename account name outside the Accounts pane (Menu Bar › Meters). It commits
/// through `AccountsSettingsInteractions.commitLabel`, the same rule the Accounts pane
/// uses, so a rename made in either place shows in both.
struct InlineAccountNameField<Label: View>: View {
    let store: UsageStore
    let row: DisplayAccount
    /// The name as shown, for help and accessibility.
    let name: String
    let width: CGFloat
    @ViewBuilder let label: () -> Label
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var editing: Bool

    var body: some View {
        let tooltip = AccountNameEditorChrome.tooltip(name)
        label()
            .opacity(editing ? 0 : 1)
            .frame(width: width, alignment: .leading)
            .overlay(alignment: .leading) {
                TextField("Account name", text: $draft, prompt: accountNamePrompt(visible: editing))
                    .textFieldStyle(.plain)
                    .font(PopoverLedgerType.name)
                    .foregroundStyle(editing ? PDS.Ink.ink : Color.clear)
                    .focused($editing)
                    .onSubmit { editing = false }
                    .onExitCommand {
                        draft = savedName
                        editing = false
                    }
                    .help(tooltip)
                    .accessibilityLabel("Account name for \(name)")
            }
            .background(Color.primary.opacity(editing || hovering ? AccountNameEditorChrome.highlight : 0),
                        in: RoundedRectangle(cornerRadius: AccountNameEditorChrome.radius))
            .onHover { hovering = $0 }
            .onAppear { draft = savedName }
            .onChange(of: savedName) { _, saved in if !editing { draft = saved } }
            .onChange(of: editing) { _, editing in
                if editing { draft = savedName } else { commit() }
            }
            .onDisappear { if editing { commit() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                if editing { commit() }
            }
    }

    private var savedName: String { store.accountNameForEditing(row.account) }

    private func commit() {
        AccountsSettingsInteractions.commitLabel(draft, for: row, in: store)
        draft = savedName
    }
}

struct AccountsRowName: View {
    let name: String
    let tooltip: String?
    let isPlaceholder: Bool

    init(_ name: String, tooltip: String? = nil, isPlaceholder: Bool = false) {
        self.name = name
        self.tooltip = tooltip
        self.isPlaceholder = isPlaceholder
    }

    var body: some View {
        (isPlaceholder ? accountNamePrompt(visible: true) : Text(name))
            .font(PopoverLedgerType.name)
            .fixedSize(horizontal: false, vertical: true)
            .help(tooltip ?? name)
            .accessibilityIdentifier("accounts.row.name")
    }
}

struct AccountRecoveryLine<Status: View, Actions: View>: View {
    @ViewBuilder let status: () -> Status
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        RecoveryLayout {
            status()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("accounts.row.secondary")
                .frame(maxWidth: .infinity, alignment: .leading)
                .accountsCell("status")
            HStack(spacing: PDS.Space.xs, content: actions)
                .fixedSize()
                .accountsCell("recoveryActions")
        }
    }
}

/// Give the status the full measure when it and its recovery actions do not fit side by side.
private struct RecoveryLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let status = subviews[0].sizeThatFits(.unspecified)
        let actions = subviews[1].sizeThatFits(.unspecified)
        let idealWidth = status.width + actions.width + PDS.Space.s
        let proposedWidth = proposal.width ?? idealWidth
        let width = proposedWidth.isFinite ? proposedWidth : idealWidth
        if idealWidth <= width || actions.width == 0 || status.width == 0 {
            let gap = actions.width == 0 || status.width == 0 ? 0 : PDS.Space.s
            let statusHeight = subviews[0].sizeThatFits(.init(width: max(0, width - actions.width - gap), height: nil)).height
            return CGSize(width: width, height: max(statusHeight, actions.height))
        }
        let statusHeight = subviews[0].sizeThatFits(.init(width: width, height: nil)).height
        return CGSize(width: width, height: statusHeight + PDS.Space.xs + actions.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let status = subviews[0].sizeThatFits(.unspecified)
        let actions = subviews[1].sizeThatFits(.unspecified)
        let gap = actions.width == 0 || status.width == 0 ? 0 : PDS.Space.s
        let stacked = gap > 0 && status.width + actions.width + gap > bounds.width
        let statusWidth = stacked ? bounds.width : max(0, bounds.width - actions.width - gap)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: stacked ? bounds.minY : bounds.midY),
                          anchor: stacked ? .topLeading : .leading, proposal: .init(width: statusWidth, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: stacked ? bounds.maxY : bounds.midY),
                          anchor: stacked ? .bottomTrailing : .trailing, proposal: .unspecified)
    }
}

extension View {
    @ViewBuilder func accountsCell(_ name: String) -> some View {
        if ProcessInfo.processInfo.arguments.contains("--qa-display") {
            self.pdsColumnGuide("accounts.bounds.\(name)")
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("accounts.cell.\(name)")
        } else {
            self
        }
    }

    func accountsActionGuide(_ title: String, native: Bool = false) -> some View {
        pdsColumnGuide(native ? "accounts.button.native" : "accounts.button.chip", label: title)
    }

    func accountSettingsInset(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(Color.primary.opacity(0.035), in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.13), lineWidth: 1).allowsHitTesting(false) }
    }
}
