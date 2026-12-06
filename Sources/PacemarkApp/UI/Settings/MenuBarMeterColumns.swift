#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI

@MainActor
struct MenuBarMeterColumns {
    enum Column: Hashable, Sendable {
        case grip, meter, account, limit, label, left, resets, action

        var title: String {
            switch self {
            case .account: "Account"
            case .limit: "Limit"
            case .label: "Label"
            case .left: "Left"
            case .resets: "Resets"
            case .grip, .meter, .action: ""
            }
        }
    }

    @MainActor
    struct Limit {
        static let automatic = "Runs out first"

        let full: String
        let compact: String

        init(_ full: String, compact: String? = nil) {
            self.full = full
            self.compact = compact ?? full
        }

        init(automaticName: String?) {
            self.init(automaticName.map { "\(Self.automatic) · \($0)" } ?? Self.automatic, compact: Self.automatic)
        }

        func visible(width: CGFloat) -> String {
            Self.fits(full, width: width) ? full : compact
        }

        static func fits(_ title: String, width: CGFloat) -> Bool {
            sentence.width(title) + PDSFittedMenuMetrics.horizontalChrome <= width
        }
    }

    struct Content {
        let account: String
        let limit: Limit?
        let label: String?
        let left: String?
        let resets: String?
    }

    typealias Plan = PDSFittedColumns<Column>.Plan

    static let grip = PDS.Metrics.providerMark
    static let meter = PDS.Space.xl
    static let action = PDS.Metrics.control
    static let primaryHeight = PDS.Metrics.control + 2 * PDS.Space.s
    // Keep each row's Label editor in its small native control band when stacked.
    static let secondaryHeight = PDS.Metrics.control + PDS.Space.m
    static let headingHeight = PDS.Metrics.row + PDS.Space.xs
    static let spacing = PDS.Space.s
    static let name = PDSFittedText(font: PopoverLedgerType.nameFont)
    static let sentence = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.secondarySize))
    static let heading = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold))
    static let percentage = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold))
    static let time = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .regular))
    private static let minimumNameCharacters = 8

    let columns: PDSFittedColumns<Column>

    init(rows: [Content], showLabels: Bool, scale: CGFloat) {
        func title(_ column: Column) -> CGFloat { Self.heading.width(column.title) }
        func maximum(_ values: [String], in font: PDSFittedText) -> CGFloat { values.map(font.width).max() ?? 0 }
        let inset = LedgerMetrics.accountNameInset
        // Keep a short account name whole, or leave room for the first eight graphemes
        // and the ellipsis for arbitrary names and email addresses.
        let names = rows.map(\.account).map { name in
            name.count <= Self.minimumNameCharacters ? name : String(name.prefix(Self.minimumNameCharacters)) + "…"
        }
        let account = max(SettingsTableText.identityMinimum, inset + max(title(.account), maximum(names, in: Self.name)))
        let limits = rows.compactMap(\.limit)
        let chrome = PDSFittedMenuMetrics.horizontalChrome
        let full = max(title(.limit), chrome + maximum(limits.map(\.full), in: Self.sentence))
        let compact = max(title(.limit), chrome + maximum(limits.map(\.compact), in: Self.sentence))
        let words = limits.flatMap { $0.compact.split(whereSeparator: \.isWhitespace).map(String.init) }
        let wrapped = max(title(.limit), chrome + maximum(words, in: Self.sentence))
        let left = max(title(.left), maximum(rows.compactMap(\.left) + ["100%"], in: Self.percentage))
        let resets = max(LedgerMetrics.resetWidth, title(.resets), maximum(rows.compactMap(\.resets), in: Self.time))
        var tracks: [PDSFittedColumns<Column>.Column] = [
            .init(.grip, .required(Self.grip)),
            .init(.meter, .required(Self.meter)),
            .init(.account, .elideWithReveal(minimum: account)),
            .init(.limit, .compactable(full: full, compact: compact, wrapped: wrapped))
        ]
        if showLabels {
            tracks.append(.init(.label, .stack(max(title(.label), MenuBarMeterLabelField.width(saved: rows.compactMap(\.label))))))
        }
        tracks += [
            .init(.left, .required(left), alignment: .trailing),
            .init(.resets, .required(resets), alignment: .trailing),
            .init(.action, .required(Self.action), alignment: .trailing)
        ]
        columns = PDSFittedColumns(columns: tracks, spacing: Self.spacing, scale: scale, expanding: .account,
                                  stackInset: Self.grip + Self.meter + 2 * Self.spacing + inset)
    }
}
