import SwiftUI

/// Resolves one set of tracks for a header and all of its rows. Widths include
/// cell chrome as well as text. An expanding track receives the remaining space.
public struct PDSFittedColumns<ID: Hashable & Sendable>: Sendable {
    public enum Policy: Sendable {
        case required(CGFloat)
        case compactable(full: CGFloat, compact: CGFloat, wrapped: CGFloat)
        case stack(CGFloat, inline: CGFloat? = nil)
        case elideWithReveal(minimum: CGFloat, preferredInline: CGFloat? = nil)
    }

    public enum Mode: CaseIterable, Sendable {
        case inline, compactInline, stacked, compactStacked, wrapped

        var stacks: Bool { self == .stacked || self == .compactStacked || self == .wrapped }
    }

    public enum Alignment: Sendable {
        case leading, trailing
    }

    public struct Column: Sendable {
        public let id: ID
        public let policy: Policy
        public let alignment: Alignment

        public init(_ id: ID, _ policy: Policy, alignment: Alignment = .leading) {
            self.id = id
            self.policy = policy
            self.alignment = alignment
        }

        fileprivate func width(in mode: Mode) -> CGFloat {
            switch policy {
            case .required(let width):
                width
            case .stack(let width, let inline):
                mode.stacks ? width : inline ?? width
            case .elideWithReveal(let minimum, _):
                minimum
            case .compactable(let full, let compact, let wrapped):
                switch mode {
                case .inline, .stacked: full
                case .compactInline, .compactStacked: min(full, compact)
                case .wrapped: min(full, compact, wrapped)
                }
            }
        }

        fileprivate func isStacked(in mode: Mode) -> Bool {
            if case .stack = policy { return mode.stacks }
            return false
        }
    }

    public struct Track: Sendable {
        public let x: CGFloat
        public let width: CGFloat
        public let isStacked: Bool
        fileprivate let alignment: Alignment
    }

    public struct Plan: Sendable {
        public let mode: Mode
        public let width: CGFloat
        public let hasStackedTracks: Bool
        fileprivate let tracks: [ID: Track]

        public subscript(_ id: ID) -> Track? { tracks[id] }
    }

    public let columns: [Column]
    public let spacing: CGFloat
    public let scale: CGFloat
    public let expanding: ID?
    public let stackInset: CGFloat

    public init(columns: [Column], spacing: CGFloat, scale: CGFloat, expanding: ID? = nil, stackInset: CGFloat = 0) {
        self.columns = columns
        self.spacing = spacing
        self.scale = scale
        self.expanding = expanding
        self.stackInset = stackInset
    }

    public func minimumWidth(for mode: Mode) -> CGFloat {
        let primary = columns.filter { !$0.isStacked(in: mode) }
        let secondary = columns.filter { $0.isStacked(in: mode) }
        return max(lineWidth(primary, mode: mode), secondary.isEmpty ? 0 : stackInset + lineWidth(secondary, mode: mode))
    }

    public func resolve(width: CGFloat) -> Plan {
        // Round requirements up and supply down so a fractional device pixel never clips a cell.
        let available = floor(width * scale) / scale
        let mode = Mode.allCases.first { minimumWidth(for: $0) <= available } ?? .wrapped
        let width = max(minimumWidth(for: mode), available)
        let primary = columns.filter { !$0.isStacked(in: mode) }
        let secondary = columns.filter { $0.isStacked(in: mode) }
        var tracks: [ID: Track] = [:]
        place(primary, mode: mode, from: 0, extra: width - lineWidth(primary, mode: mode), stacked: false, into: &tracks)
        place(secondary, mode: mode, from: stackInset, extra: 0, stacked: true, into: &tracks)
        return Plan(mode: mode, width: width, hasStackedTracks: !secondary.isEmpty, tracks: tracks)
    }

    private func lineWidth(_ columns: [Column], mode: Mode) -> CGFloat {
        columns.reduce(spacing * CGFloat(max(0, columns.count - 1))) { $0 + pixels($1.width(in: mode)) }
    }

    private func pixels(_ width: CGFloat) -> CGFloat { ceil(width * scale) / scale }

    private func place(_ columns: [Column], mode: Mode, from start: CGFloat, extra: CGFloat,
                       stacked: Bool, into tracks: inout [ID: Track]) {
        var remaining = extra
        var widths = columns.map { pixels($0.width(in: mode)) }
        if !mode.stacks, let index = columns.firstIndex(where: { $0.id == expanding }),
           case .elideWithReveal(_, let preferred?) = columns[index].policy {
            let supplement = min(remaining, max(0, pixels(preferred) - widths[index]))
            widths[index] += supplement
            remaining -= supplement
        }
        for (index, column) in columns.enumerated() {
            guard case .compactable = column.policy else { continue }
            let supplement = min(remaining, pixels(column.width(in: .inline)) - widths[index])
            widths[index] += supplement
            remaining -= supplement
        }
        var x = start
        for (column, minimumWidth) in zip(columns, widths) {
            let width = minimumWidth + (column.id == expanding ? remaining : 0)
            tracks[column.id] = Track(x: x, width: width, isStacked: stacked, alignment: column.alignment)
            x += width + spacing
        }
    }
}

private struct PDSFittedColumnKey<ID: Hashable>: LayoutValueKey {
    static var defaultValue: ID? { nil }
}

public extension View {
    func pdsFittedColumn<ID: Hashable>(_ id: ID) -> some View {
        layoutValue(key: PDSFittedColumnKey<ID>.self, value: id)
    }
}

/// A cell keeps its SwiftUI identity when its track moves to the secondary line.
public struct PDSFittedRow<ID: Hashable & Sendable>: Layout {
    public let plan: PDSFittedColumns<ID>.Plan
    public let primaryHeight: CGFloat
    public let secondaryHeight: CGFloat

    public init(plan: PDSFittedColumns<ID>.Plan, primaryHeight: CGFloat, secondaryHeight: CGFloat = 0) {
        self.plan = plan
        self.primaryHeight = primaryHeight
        self.secondaryHeight = secondaryHeight
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: plan.width, height: primaryHeight + (plan.hasStackedTracks ? secondaryHeight : 0))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for cell in subviews {
            guard let id = cell[PDSFittedColumnKey<ID>.self], let track = plan[id] else { continue }
            let trailing = track.alignment == .trailing
            let x = bounds.minX + track.x + (trailing ? track.width : 0)
            let y = bounds.minY + (track.isStacked ? primaryHeight + secondaryHeight / 2 : primaryHeight / 2)
            cell.place(at: CGPoint(x: x, y: y), anchor: trailing ? .trailing : .leading,
                       proposal: ProposedViewSize(width: track.width, height: nil))
        }
    }
}

/// Settings cells share one line of tracks and may grow vertically as their text wraps.
/// Use the same column specification for every provider card on a page.
public struct PDSSettingsTableRow<ID: Hashable & Sendable>: Layout {
    public let columns: PDSFittedColumns<ID>
    /// A single availability cell can cover all remaining time columns.
    public let lastCellSpansRemainingColumns: Bool

    public init(columns: PDSFittedColumns<ID>, lastCellSpansRemainingColumns: Bool = false) {
        self.columns = columns
        self.lastCellSpansRemainingColumns = lastCellSpansRemainingColumns
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealWidth = columns.minimumWidth(for: .inline)
        let width = proposal.width ?? idealWidth
        let plan = columns.resolve(width: width.isFinite ? width : idealWidth)
        let height = cells(in: subviews, plan: plan).map { cell, _, width in
            cell.sizeThatFits(.init(width: width, height: nil)).height
        }.max() ?? 0
        return CGSize(width: plan.width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = columns.resolve(width: bounds.width)
        for (cell, x, width) in cells(in: subviews, plan: plan) {
            cell.place(at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .leading,
                       proposal: .init(width: width, height: nil))
        }
    }

    private func cells(in subviews: Subviews, plan: PDSFittedColumns<ID>.Plan) -> [(LayoutSubview, CGFloat, CGFloat)] {
        let lastTrack = lastCellSpansRemainingColumns ? columns.columns.last.flatMap { plan[$0.id] } : nil
        return zip(subviews.indices, columns.columns).compactMap { index, column in
            guard let track = plan[column.id] else { return nil }
            if index == subviews.count - 1, let lastTrack {
                return (subviews[index], track.x, lastTrack.x + lastTrack.width - track.x)
            }
            return (subviews[index], track.x, track.width)
        }
    }
}

#if os(macOS)
import AppKit
import CoreText

/// Measures the shaped text, including fallback glyphs, with the production font.
public struct PDSFittedText {
    public let font: NSFont

    public init(font: NSFont) { self.font = font }

    public func width(_ text: String) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return max(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), ink.maxX) - min(0, ink.minX)
    }

    /// Prefer complete words by default. Dense columns can use the longest fitting prefix.
    /// Provide the full string in hover help and accessibility.
    public func elided(_ text: String, to width: CGFloat, prefersWholeWords: Bool = true) -> String {
        guard self.width(text) > width else { return text }
        var prefix = ""
        var wordPrefix = ""
        for index in text.indices.dropFirst() {
            let candidate = String(text[..<index])
            guard self.width(candidate + "…") <= width else { break }
            prefix = candidate
            if prefersWholeWords, text[index].isWhitespace { wordPrefix = candidate }
        }
        return (wordPrefix.isEmpty ? prefix : wordPrefix) + "…"
    }
}

/// Borderless menu content. Measuring the painted indicator and laying it out
/// here keeps the header's allocation independent of the native menu's label.
@MainActor
public struct PDSFittedMenuLabel<Label: View>: View {
    private let label: Label

    public init(@ViewBuilder label: () -> Label) { self.label = label() }

    public var body: some View {
        HStack(spacing: PDS.Space.xs) {
            label
            Spacer(minLength: .zero)
            PDSFittedMenuIndicator()
        }
    }
}

@MainActor
public enum PDSFittedMenuMetrics {
    public static let horizontalChrome = NSHostingView(rootView: PDSFittedMenuIndicator()).fittingSize.width + 2 * PDS.Space.xs
}

private struct PDSFittedMenuIndicator: View {
    var body: some View {
        Image(systemName: "chevron.down")
            .font(PDS.Typography.smallControl)
            .fixedSize()
            .accessibilityHidden(true)
    }
}
#endif
