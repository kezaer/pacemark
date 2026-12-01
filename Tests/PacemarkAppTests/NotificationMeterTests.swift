import AppKit
import PacemarkCore
import Testing
import UserNotifications
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct NotificationMeterTests {
    @Test func everyBannerKindRendersAReadableSquareInBothAppearances() throws {
        let variants = NotificationRenderHarness.variants()
        for dark in [false, true] {
            for variant in variants {
                let meter = try #require(variant.content.meter, "\(variant.id)")
                let png = try #require(render(meter, dark: dark), "\(variant.id)")
                let bitmap = try #require(NSBitmapImageRep(data: png))
                #expect(bitmap.pixelsWide == 88)
                #expect(bitmap.pixelsHigh == 88)
                // The provider mark appears even inside the empty dotted ring.
                let plate = try #require(bitmap.colorAt(x: 0, y: 0))
                let hasMark = (34...54).contains { x in
                    (34...54).contains { y in bitmap.colorAt(x: x, y: y) != plate }
                }
                #expect(hasMark, "\(variant.id)")
            }
        }
    }

    @Test func groupedBannerSelectsExhaustionThenEarliestProjectedRunOut() throws {
        let now = NotificationRenderHarness.now
        let claude = AccountKey(providerID: .claude, accountID: .primary)
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        let weekly = PaceCoachContent.sampleMember(.usingVeryFast, account: claude, now: now)
        let short = PaceCoachContent.sampleMember(.usingVeryFast, kind: .fiveHour, account: codex, now: now, duration: 18_000)
        let fast = try #require(PaceCoachContent.banner([weekly, short], now: now)?.meter)
        #expect(fast.provider == .codex)
        #expect(fast.remaining?.percentRemaining == 48)
        let deadline = try #require(short.reading.deadline)
        #expect(fast.pace?.expectedRemaining == deadline.timeIntervalSince(now) / short.reading.duration)

        let exhausted = PaceCoachContent.sampleMember(.outOfQuotaEarly, account: claude, now: now)
        let mixed = try #require(PaceCoachContent.banner([short, exhausted], now: now)?.meter)
        #expect(mixed.provider == .claude)
        #expect(mixed.gauge(percentageMode: .remaining).fill == 0)
        #expect(mixed.gauge(percentageMode: .used).fill == 1)
    }

    @Test func attachmentRendererReadsTheSameTuningAsTheStatusItem() throws {
        let defaults = DemoMemoryDefaults()
        let meter = try #require(sample().meter)
        let palette = MenuBarPalette(isDarkMenuBar: true)
        MenuBarMeterControls.seedMenuBarDemo(defaults: defaults, showNumber: true)
        let tuning = MenuBarMeterControls(defaults: defaults).tuning
        #expect(tuning.showNumber)
        #expect(tuning.ringLineWidth == 1)
        let customized = try #require(NotificationMeterThumbnail.png(
            for: meter, percentageMode: .remaining, tuning: tuning, palette: palette
        ))
        #expect(customized != render(meter, dark: true))
    }

    @Test func successfulPostCarriesOneAttachmentAndCleansUpItsSource() async throws {
        let content = try sample()
        let center = RecordingNotificationCenter()
        let client = UserNotificationClient(center: center, bundleIdentifier: "org.pacemark.tests.host",
                                            renderMeter: { render($0) })
        #expect(await client.post(content))
        let request = try #require(center.addedRequests.first)
        let attachment = try #require(request.content.attachments.first)
        #expect(request.content.attachments.count == 1)
        #expect(request.identifier == content.identifier)
        #expect(!FileManager.default.fileExists(atPath: attachment.url.path))
    }

    @Test func failedRenderStillPostsOnce() async throws {
        let content = try sample()
        let center = RecordingNotificationCenter()
        let client = UserNotificationClient(center: center, bundleIdentifier: "org.pacemark.tests.host",
                                            renderMeter: { _ in nil })
        #expect(await client.post(content))
        #expect(center.addedRequests.count == 1)
        #expect(center.addedRequests.first?.content.attachments.isEmpty == true)
    }

    @Test func systemAttachmentRejectionRetriesTheSameBannerWithoutAnImage() async throws {
        let content = try sample()
        let center = RecordingNotificationCenter(rejectsAttachments: true)
        let client = UserNotificationClient(center: center, bundleIdentifier: "org.pacemark.tests.host",
                                            renderMeter: { render($0) })
        #expect(await client.post(content))
        #expect(center.attachmentAttempts == 1)
        let request = try #require(center.addedRequests.first)
        #expect(center.addedRequests.count == 1)
        #expect(request.identifier == content.identifier)
        #expect(request.content.attachments.isEmpty)
        #expect(request.content.userInfo[PaceBannerPayload.userInfoKey] as? String == content.payload?.userInfoValue)
    }

    private func sample() throws -> NotificationContent {
        try #require(NotificationRenderHarness.variants().first { $0.id == "W1-single" }?.content)
    }

    private func render(_ meter: NotificationMeter, dark: Bool = false) -> Data? {
        NotificationMeterThumbnail.png(for: meter, percentageMode: .remaining, tuning: .defaults,
                                       palette: MenuBarPalette(isDarkMenuBar: dark))
    }
}
