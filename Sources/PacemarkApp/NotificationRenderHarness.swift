#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

/// `swift run Pacemark --render-notifications <dir>` (P3/P4 package 2): every pace banner
/// variant (each shipped moment single, grouped across accounts, grouped within one account,
/// labelled, day-only precision), reminders, banked resets and sign-out, light and dark.
/// `manifest.json` links each banner and attachment PNG and records its copy, level, and actions.
/// The harness uses fixtures with the inert-notification and isolated-services guards.
@MainActor
enum NotificationRenderHarness {
    nonisolated static let flag = "--render-notifications"

    struct Variant {
        let id: String
        let content: NotificationContent
    }

    /// A fixed Tuesday 14:00 UTC, so every run renders the same copy.
    static let now = Date(timeIntervalSince1970: 1_799_071_200)

    static func variants(timeZone: TimeZone = TimeZone(identifier: "UTC")!,
                         locale: Locale = Locale(identifier: "en_US")) -> [Variant] {
        func member(_ moment: PaceCoachMoment, kind: WindowKind = .weekly, provider: ProviderID = .claude,
                    label: String? = nil, account: String = "primary", precision: ResetPrecision = .exact,
                    limited: Bool = true, duration: TimeInterval = 7 * 86_400,
                    direction: MenuBarPace.Direction = .fast) -> PaceCoachMember {
            PaceCoachContent.sampleMember(
                moment, kind: kind, providerName: provider.displayName, accountLabel: label,
                account: AccountKey(providerID: provider, accountID: AccountID(account)), now: now, duration: duration,
                precision: precision, limited: limited, owner: "t:\(provider.raw).\(account)", direction: direction
            )
        }
        func banner(_ members: [PaceCoachMember]) -> NotificationContent {
            PaceCoachContent.banner(members, now: now, timeZone: timeZone, locale: locale)!
        }
        let monthly = WindowKind.billingPeriod(label: "Included", duration: 30 * 86_400)
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        let codexWeekly = UsageWindow(kind: .weekly, utilization: 45, resetsAt: now.addingTimeInterval(3 * 86_400))
        return [
            Variant(id: "W1-single", content: banner([member(.usingVeryFast)])),
            Variant(id: "W1-labelled", content: banner([member(.usingVeryFast, label: "Work")])),
            Variant(id: "W1-five-hour", content: banner([member(.usingVeryFast, kind: .fiveHour, duration: 5 * 3_600)])),
            Variant(id: "W1-grouped-accounts", content: banner([
                member(.usingVeryFast, label: "Work", account: "work"),
                member(.usingVeryFast, label: "Personal", account: "personal"),
                member(.usingVeryFast, provider: .codex),
            ])),
            Variant(id: "W3-limit-reached", content: banner([member(.outOfQuotaEarly)])),
            Variant(id: "W3-reports-zero", content: banner([member(.outOfQuotaEarly, limited: false)])),
            Variant(id: "W3-day-precision", content: banner([
                member(.outOfQuotaEarly, kind: monthly, provider: .cursor, precision: .day, limited: false, duration: 30 * 86_400),
            ])),
            Variant(id: "W3-grouped-one-account", content: banner([
                member(.outOfQuotaEarly, kind: .fiveHour, duration: 5 * 3_600),
                member(.outOfQuotaEarly),
            ])),
            Variant(id: "warnings-mixed", content: banner([
                member(.usingVeryFast, provider: .codex),
                member(.outOfQuotaEarly, kind: .fiveHour, limited: false, duration: 5 * 3_600),
            ])),
            Variant(id: "warnings-mixed-labelled", content: banner([
                member(.usingVeryFast, label: "Work", account: "work"),
                member(.outOfQuotaEarly, kind: .fiveHour, label: "Personal", account: "personal", duration: 5 * 3_600),
            ])),
            Variant(id: "W3-mixed-authority", content: banner([
                member(.outOfQuotaEarly),
                member(.outOfQuotaEarly, provider: .codex, limited: false),
            ])),
            // VN3 (fix round 3): the longest grouped body: a labelled account with two windows,
            // another account and "and 2 more".
            Variant(id: "W1-grouped-worst-case", content: banner([
                member(.usingVeryFast, label: "Work", account: "work"),
                member(.usingVeryFast, kind: .fiveHour, label: "Work", account: "work", duration: 5 * 3_600),
                member(.usingVeryFast, provider: .codex, label: "Personal", account: "personal"),
                member(.usingVeryFast, provider: .grok),
                member(.usingVeryFast, kind: monthly, provider: .copilot, duration: 30 * 86_400),
            ])),
            Variant(id: "P2-single", content: banner([member(.backOnPace)])),
            Variant(id: "P2-from-slow", content: banner([member(.backOnPace, direction: .slow)])),
            Variant(id: "P2-grouped-many", content: banner([
                member(.backOnPace, label: "Work", account: "work"),
                member(.backOnPace, label: "Personal", account: "personal"),
                member(.backOnPace, provider: .codex),
                member(.backOnPace, provider: .grok),
                member(.backOnPace, kind: monthly, provider: .copilot, duration: 30 * 86_400),
            ])),
            Variant(id: "before-reset", content: .reminderSample(
                rule: ReminderRule(amount: 1, unit: .days, threshold: 50), kind: .weekly, account: codex, now: now
            )),
            Variant(id: "banked-reset", content: .bankedReset(
                BankedResetProposal(account: codex, count: 2, previousCount: 1), accountLabel: nil,
                meter: NotificationMeter(provider: .codex, window: codexWeekly, now: now)
            )),
            Variant(id: "signed-out", content: SignOutBanner.content(
                for: AccountKey(providerID: .antigravity, accountID: .primary),
                accountLabel: ProviderAccount.builtInDefaultLabel, outcome: .antigravitySignedOut,
                episode: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            )),
        ]
    }

    static func run(outputDirectory: String) {
        let directory = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var manifest: [[String: Any]] = []
            for variant in variants() {
                var files: [String: String] = [:]
                var attachments: [String: String] = [:]
                for dark in [false, true] {
                    let appearance = dark ? "dark" : "light"
                    let name = "\(variant.id)-\(appearance).png"
                    try render(variant.content, dark: dark, to: directory.appendingPathComponent(name))
                    files[appearance] = name
                    if let meter = variant.content.meter {
                        guard let data = NotificationMeterThumbnail.png(
                            for: meter, percentageMode: .remaining, tuning: .defaults,
                            palette: MenuBarPalette(isDarkMenuBar: dark)
                        ) else { throw CocoaError(.fileWriteUnknown) }
                        let attachment = "\(variant.id)-\(appearance)-meter.png"
                        try data.write(to: directory.appendingPathComponent(attachment))
                        attachments[appearance] = attachment
                    }
                }
                let content = variant.content
                let actions: [String] = switch content.categoryIdentifier {
                case PaceBannerCategory.grouped:
                    [PaceBannerCategory.chooseMuteTitle, PaceBannerCategory.adjustLimitsTitle, PaceBannerCategory.notificationSettingsTitle]
                case PaceBannerCategory.single:
                    [PaceBannerCategory.muteTitle, PaceBannerCategory.adjustLimitsTitle, PaceBannerCategory.notificationSettingsTitle]
                case SignOutBanner.category: [ProviderSignInCopy.button]
                default: []
                }
                manifest.append([
                    "id": variant.id, "identifier": content.identifier, "thread": content.threadIdentifier,
                    "title": content.title, "body": content.body, "level": content.level.rawValue,
                    "sound": content.level.playsSound, "category": content.categoryIdentifier ?? "",
                    "actions": actions, "files": files, "attachments": attachments,
                ])
            }
            let data = try JSONSerialization.data(withJSONObject: ["variants": manifest], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appendingPathComponent("manifest.json"))
            print("Wrote \(manifest.count * 2) banners with meter PNGs and manifest.json to \(directory.path)")
            exit(EXIT_SUCCESS)
        } catch {
            FileHandle.standardError.write(Data("Could not render notifications: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func render(_ content: NotificationContent, dark: Bool, to url: URL) throws {
        let scheme: ColorScheme = dark ? .dark : .light
        let view = NotificationBannerView(content: content)
            .frame(width: 360)
            .padding(PDS.Space.m)
            .background(Color(nsColor: dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.94, alpha: 1)))
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
