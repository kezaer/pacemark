#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

/// §3.7 / R13 item 2: the moments the preview picker offers, the shipped pace moments and the
/// existing reminder.
enum NotificationPreviewMoment: String, CaseIterable, Identifiable {
    case usingVeryFast
    case outOfQuotaEarly
    case backOnPace
    case beforeReset
    case signedOut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .usingVeryFast: "Using very fast"
        case .outOfQuotaEarly: "Out of quota early"
        case .backOnPace: "Back on pace"
        case .beforeReset: "Before reset"
        case .signedOut: "Signed out"
        }
    }

    var paceMoment: PaceCoachMoment? {
        switch self {
        case .usingVeryFast: .usingVeryFast
        case .outOfQuotaEarly: .outOfQuotaEarly
        case .backOnPace: .backOnPace
        case .beforeReset, .signedOut: nil
        }
    }

    /// How the banner arrives and what its Options menu offers, under the preview.
    var deliveryNote: String {
        switch self {
        case .usingVeryFast, .outOfQuotaEarly:
            "With sound. Options: \(PaceBannerCategory.muteTitle), \(PaceBannerCategory.adjustLimitsTitle), \(PaceBannerCategory.notificationSettingsTitle)"
        case .backOnPace:
            "Silent. Options: \(PaceBannerCategory.muteTitle), \(PaceBannerCategory.adjustLimitsTitle), \(PaceBannerCategory.notificationSettingsTitle)"
        case .beforeReset:
            "With sound. Fires once per reset for each reminder."
        case .signedOut:
            "With sound. Options: \(ProviderSignInCopy.button)"
        }
    }

    static func initial(arguments: [String] = ProcessInfo.processInfo.arguments) -> Self {
        guard let index = arguments.firstIndex(of: "--qa-preview-moment"), arguments.indices.contains(index + 1),
              let moment = Self(rawValue: arguments[index + 1]) else { return .usingVeryFast }
        return moment
    }
}

struct NotificationBannerPreview: View {
    let store: UsageStore
    @State private var moment = NotificationPreviewMoment.initial()
    private var controls = MenuBarMeterControls()

    var body: some View {
        let fixture = SettingsPreviewFixtures()
        SettingsLedgerTile("Banner preview") {
            PDSPickerRow("Moment") {
                SettingsPopUpMenu(
                    items: NotificationPreviewMoment.allCases.map { .init(id: $0.rawValue, title: $0.title) },
                    selected: moment.rawValue, accessibilityLabel: "Moment", identifier: "notifications.previewMoment"
                ) { id in
                    if let chosen = NotificationPreviewMoment(rawValue: id) { moment = chosen }
                }
                .fixedSize()
            }
            if let content = content(for: moment, fixture: fixture) {
                NotificationBannerView(content: content, percentageMode: store.usagePercentageMode, tuning: controls.tuning)
                SettingsLedgerHelp(moment.deliveryNote)
                    .padding(.bottom, PDS.Space.xs)
            } else if store.reminderRules.isEmpty {
                SettingsLedgerHelp("Add a reminder to see an example.")
                    .padding(.bottom, PDS.Space.xs)
            } else {
                SettingsLedgerHelp("Under Applies to, choose limits that last longer than the reminder’s lead time.")
                    .padding(.bottom, PDS.Space.xs)
            }
        }
    }

    func content(for moment: NotificationPreviewMoment, fixture: SettingsPreviewFixtures = .init()) -> NotificationContent? {
        if moment == .signedOut {
            return SignOutBanner.content(
                for: AccountKey(providerID: .antigravity, accountID: .primary),
                accountLabel: ProviderAccount.builtInDefaultLabel, outcome: .antigravitySignedOut,
                episode: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            )
        }
        let candidates = store.summaryCandidates(at: fixture.now)
        let sampleCandidates = candidates.isEmpty ? fixture.candidates(paceTolerance: store.paceTolerance) : candidates
        // L3/VM2: one limit for every moment, named the same way: a scheduled weekly limit of
        // the first account the user tracks (never a rolling window), else the fixture's.
        let scheduled = sampleCandidates.filter { $0.window.behavior == .scheduled }
        let candidate = scheduled.first { $0.window.kind == .weekly } ?? scheduled.first
        let key = candidate?.key ?? AccountKey(providerID: .claude, accountID: .primary)
        guard let paceMoment = moment.paceMoment else {
            // L1 (fix round 3): the first rule at exactly its threshold, on the same limit and
            // with the same naming as the pace previews ("50% of Claude Weekly is still unused").
            guard let rule = store.reminderRules.first else { return nil }
            return NotificationContent.reminderSample(
                rule: rule, kind: candidate?.window.kind ?? .weekly, account: key, now: fixture.now,
                paceTolerance: store.paceTolerance
            )
        }
        let member = PaceCoachContent.sampleMember(
            paceMoment, kind: candidate?.window.kind ?? .weekly, providerName: key.providerID.displayName,
            accountLabel: nil, account: key, now: fixture.now
        )
        return PaceCoachContent.banner([member], now: fixture.now, paceTolerance: store.paceTolerance)
    }
}

/// The two system layouts, selected by the running app's signing entitlement.
struct NotificationBannerView: View {
    let content: NotificationContent
    var percentageMode: UsagePercentageMode = .remaining
    var tuning: MenuBarMeterTuning = .defaults
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: MenuBarPalette {
        MenuBarPalette(isDarkMenuBar: scheme == .dark, increasedContrast: contrast == .increased)
    }

    var body: some View {
        let sender = CommunicationNotification.isEnabled ? content.meter : nil
        let senderImage = sender.flatMap {
            NotificationMeterThumbnail.image(for: $0, percentageMode: percentageMode, tuning: tuning,
                                             palette: palette, side: NotificationMeterThumbnail.senderSide)
        }
        // L3: the icon centres on the text block, as macOS draws a banner.
        HStack(alignment: .center, spacing: PDS.Space.s) {
            if let senderImage {
                Image(decorative: senderImage, scale: NotificationMeterThumbnail.scale)
                    .resizable()
                    .frame(width: NotificationMeterThumbnail.side, height: NotificationMeterThumbnail.side)
                    .clipShape(Circle())
                    .overlay(alignment: .bottomTrailing) {
                        // Keep the badge subordinate to the 44-point sender image.
                        SettingsAppIcon(size: 14)
                    }
            } else {
                SettingsAppIcon(size: 28)
            }
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                HStack {
                    Text(senderImage == nil ? "Pacemark" : sender?.senderName ?? "Pacemark")
                        .font(PopoverLedgerType.name)
                    Spacer()
                    Text("now").font(PopoverLedgerType.sentence).foregroundStyle(PDS.Ink.inkTertiary)
                }
                Text(content.title).font(PopoverLedgerType.name)
                    .fixedSize(horizontal: false, vertical: true)
                Text(content.body).font(PopoverLedgerType.sentence)
                    .foregroundStyle(PDS.Ink.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !CommunicationNotification.isEnabled, let meter = content.meter,
               let image = NotificationMeterThumbnail.image(
                   for: meter, percentageMode: percentageMode, tuning: tuning,
                   palette: palette
               ) {
                Image(decorative: image, scale: NotificationMeterThumbnail.scale)
                    .frame(width: NotificationMeterThumbnail.side, height: NotificationMeterThumbnail.side)
                    .clipShape(RoundedRectangle(cornerRadius: PDS.Radius.control))
            }
        }
        .padding(PDS.Space.s)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: PDS.Radius.card))
        .padding(.bottom, PDS.Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notifications.bannerPreview")
    }
}
