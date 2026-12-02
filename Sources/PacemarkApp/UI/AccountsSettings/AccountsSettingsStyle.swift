#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

enum AccountsSettingsMetrics {
    // Leave room for the merged-source chip and its resting padding.
    static let sourceColumnWidth: CGFloat = 108
    // Leave room for the longest Last read status chip, “Needs action”.
    static let lastReadColumnWidth: CGFloat = 82
}

extension View {
    /// R2C21: one control language in the Accounts action column. The `•••` menus get the
    /// same chrome as the `arrow.clockwise` and `trash` glyphs beside them — `.button` menu
    /// style routed through `HoverButtonStyle`, so one hover pill, one press, and one ~38pt
    /// target serve all three. `.borderlessButton` gave the menus no hover, no press, a bare
    /// 22pt target, and an AppKit `⌄` the glyph set has nowhere else.
    func accountActionsMenuChrome() -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(HoverButtonStyle(horizontalPadding: 2, verticalPadding: 2))
            .foregroundStyle(PDS.Ink.ink)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}

struct AccountsColumns<Identity: View, Source: View, LastRead: View, Actions: View>: View {
    @ViewBuilder let identity: () -> Identity
    @ViewBuilder let source: () -> Source
    @ViewBuilder let lastRead: () -> LastRead
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: PDS.Space.s) {
            identity().frame(maxWidth: .infinity, alignment: .leading).accountsCell("identity")
            cell("source", width: AccountsSettingsMetrics.sourceColumnWidth, minHeight: PDS.Metrics.control,
                 alignment: .leading, content: source)
            cell("lastRead", width: AccountsSettingsMetrics.lastReadColumnWidth, alignment: .trailing, content: lastRead)
            cell("actions", width: PDS.Metrics.sectionHeader, alignment: .center, content: actions)
        }
    }

    private func cell<Content: View>(
        _ name: String, width: CGFloat, minHeight: CGFloat? = nil, alignment: Alignment, content: () -> Content
    ) -> some View {
        // The stack holds the column open when the builder supplies no view.
        ZStack(content: content).frame(width: width, alignment: alignment)
            .frame(minHeight: minHeight).accountsCell(name)
    }
}

struct AccountsRowName: View {
    let name: String
    let tooltip: String?

    init(_ name: String, tooltip: String? = nil) {
        self.name = name
        self.tooltip = tooltip
    }

    var body: some View {
        Text(name)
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
        HStack(spacing: PDS.Space.s) {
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
