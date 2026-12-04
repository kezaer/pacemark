#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

@MainActor
enum AccountsSettingsMetrics {
    enum Track: Hashable, Sendable { case identity, source, lastRead, actions }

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
    @ViewBuilder let identity: () -> Identity
    @ViewBuilder let source: () -> Source
    @ViewBuilder let lastRead: () -> LastRead
    @ViewBuilder let actions: () -> Actions
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        AccountsColumnLayout(widths: AccountsSettingsMetrics.productionWidths, scale: displayScale) {
            cell("identity", content: identity)
            cell("source", minHeight: PDS.Metrics.control, content: source)
            cell("lastRead", alignment: .trailing, content: lastRead)
            cell("actions", alignment: .center, content: actions)
        }
    }

    private func cell<Content: View>(
        _ name: String, minHeight: CGFloat? = nil, alignment: Alignment = .leading, content: () -> Content
    ) -> some View {
        // The stack holds the column open when the builder supplies no view.
        ZStack(content: content).frame(maxWidth: .infinity, minHeight: minHeight, alignment: alignment)
            .accountsCell(name)
    }
}

private struct AccountsColumnLayout: Layout {
    let widths: AccountsSettingsMetrics.Widths
    let scale: CGFloat

    private var columns: PDSFittedColumns<AccountsSettingsMetrics.Track> { widths.columns(scale: scale) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let columns = columns
        let idealWidth = columns.minimumWidth(for: .inline)
        let proposedWidth = proposal.width ?? idealWidth
        let plan = columns.resolve(width: proposedWidth.isFinite ? proposedWidth : idealWidth)
        let height = zip(subviews, columns.columns).compactMap { subview, column in
            plan[column.id].map { subview.sizeThatFits(.init(width: $0.width, height: nil)).height }
        }.max() ?? 0
        return CGSize(width: plan.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = columns.resolve(width: bounds.width)
        for (subview, column) in zip(subviews, columns.columns) {
            guard let track = plan[column.id] else { continue }
            subview.place(at: CGPoint(x: bounds.minX + track.x, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: track.width, height: nil))
        }
    }
}

func accountNamePrompt(visible: Bool) -> Text {
    Text("Account name").foregroundStyle(visible ? PDS.Ink.inkTertiary : Color.clear)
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
