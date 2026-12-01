import AppKit
import Intents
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

    @Test func groupedBannerWithoutAProjectionUsesTheLeastRemainingQuota() throws {
        let now = NotificationRenderHarness.now
        let claude = AccountKey(providerID: .claude, accountID: .primary)
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        let first = PaceCoachContent.sampleMember(.usingVeryFast, account: claude, now: now)
            .withReading(PaceCoachReading(observedAt: now, remainingTenths: 600, deadline: nil, duration: 86_400))
        let second = PaceCoachContent.sampleMember(.usingVeryFast, account: codex, now: now)
            .withReading(PaceCoachReading(observedAt: now, remainingTenths: 200, deadline: nil, duration: 86_400))
        for members in [[first, second], [second, first]] {
            let meter = try #require(PaceCoachContent.banner(members, now: now)?.meter)
            #expect(meter.provider == .codex)
            #expect(meter.remaining?.percentRemaining == 20)
        }
    }

    @Test func attachmentRendererReadsTheSameTuningAsTheStatusItem() throws {
        let defaults = DemoMemoryDefaults()
        let meter = try #require(sample().meter)
        let palette = MenuBarPalette(isDarkMenuBar: true)
        MenuBarMeterControls.seedMenuBarDemo(defaults: defaults, showNumber: true)
        var tuning = MenuBarMeterControls(defaults: defaults).tuning
        tuning.iconSize = .plus60
        tuning.ringLineWidth = 2.5
        tuning.markScale = 0.85
        tuning.showPaceTick = false
        #expect(tuning.showNumber)
        let customized = try #require(NotificationMeterThumbnail.png(
            for: meter, percentageMode: .remaining, tuning: tuning, palette: palette
        ))
        tuning.showNumber = false
        tuning.iconSize = .base
        #expect(customized == NotificationMeterThumbnail.png(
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
        let center = RecordingNotificationCenter(attachmentError: CocoaError(.fileWriteUnknown))
        let client = UserNotificationClient(center: center, bundleIdentifier: "org.pacemark.tests.host",
                                            renderMeter: { render($0) })
        #expect(await client.post(content))
        #expect(center.attachmentAttempts == 1)
        let request = try #require(center.addedRequests.first)
        #expect(center.addedRequests.count == 1)
        #expect(request.identifier == content.identifier)
        #expect(request.content.attachments.isEmpty)
        let payload = request.content.userInfo[PaceBannerPayload.userInfoKey] as? String
        #expect(payload.flatMap(PaceBannerPayload.init(userInfoValue:)) == content.payload)
    }

    @Test func revokedPermissionSkipsThePlainRetry() async throws {
        let center = RecordingNotificationCenter(attachmentError: UNError(.notificationsNotAllowed))
        let client = UserNotificationClient(center: center, bundleIdentifier: "org.pacemark.tests.host",
                                            renderMeter: { render($0) })
        let accepted = await client.post(try sample())
        #expect(!accepted)
        #expect(center.attachmentAttempts == 1)
        #expect(center.addedRequests.isEmpty)
    }

    @Test(arguments: [44, 64, 128])
    func senderIntentAcceptsEachRasterSize(side: Int) async throws {
        let content = try sample()
        let meter = try #require(content.meter)
        let png = try #require(NotificationMeterThumbnail.png(
            for: meter, percentageMode: .remaining, tuning: .defaults,
            palette: MenuBarPalette(isDarkMenuBar: true), side: CGFloat(side)
        ))
        let bitmap = try #require(NSBitmapImageRep(data: png))
        #expect(bitmap.pixelsWide == side * 2 && bitmap.pixelsHigh == side * 2)

        let center = RecordingNotificationCenter()
        let client = UserNotificationClient(
            center: center, bundleIdentifier: "org.pacemark.tests.host", renderMeter: { _ in png },
            communicationRequest: { content, meter, png in
                let intent = CommunicationNotification.intent(for: content, meter: meter, png: png)
                #expect(intent.sender?.displayName == "Claude Weekly")
                #expect(intent.sender?.image != nil)
                return UserNotificationClient.request(for: content)
            }
        )
        #expect(await client.post(content))
        #expect(center.attachmentAttempts == 0)
        let request = try #require(center.addedRequests.first)
        #expect(request.content.categoryIdentifier == content.categoryIdentifier)
        let payload = request.content.userInfo[PaceBannerPayload.userInfoKey] as? String
        #expect(payload.flatMap(PaceBannerPayload.init(userInfoValue:)) == content.payload)
    }

    @Test func failedIntentPostsPlainContentWithoutAnAttachment() async throws {
        let center = RecordingNotificationCenter()
        let client = UserNotificationClient(
            center: center, bundleIdentifier: "org.pacemark.tests.host", renderMeter: { render($0) },
            communicationRequest: { _, _, _ in throw CocoaError(.featureUnsupported) }
        )
        #expect(await client.post(try sample()))
        #expect(center.attachmentAttempts == 0)
        #expect(center.addedRequests.count == 1)
    }

    @Test func attachmentPrunesOnlyOldFiles() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let old = directory.appendingPathComponent("old.png")
        let recent = directory.appendingPathComponent("recent.png")
        try Data().write(to: old)
        try Data().write(to: recent)
        try files.setAttributes([.modificationDate: Date.now.addingTimeInterval(-90_000)], ofItemAtPath: old.path)

        let meter = try #require(sample().meter)
        let png = try #require(render(meter))
        let attachment = try #require(NotificationMeterAttachment(png: png, directory: directory))
        #expect(!files.fileExists(atPath: old.path))
        #expect(files.fileExists(atPath: recent.path))
        attachment.removeSource()
        #expect(!files.fileExists(atPath: attachment.file.path))
    }

    @Test func symlinkAndUnwritableAttachmentDirectoriesStillPostPlainContent() async throws {
        let files = FileManager.default
        let parent = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: parent) }
        let unwritable = parent.appendingPathComponent("unwritable", isDirectory: true)
        let symlink = parent.appendingPathComponent("symlink", isDirectory: true)
        try files.createDirectory(at: unwritable, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        try files.createSymbolicLink(at: symlink, withDestinationURL: parent)

        for directory in [unwritable, symlink] {
            let center = RecordingNotificationCenter()
            let client = UserNotificationClient(center: center, bundleIdentifier: "org.pacemark.tests.host",
                                                renderMeter: { render($0) }, attachmentDirectory: directory)
            #expect(await client.post(try sample()))
            #expect(center.attachmentAttempts == 0)
            #expect(center.addedRequests.count == 1)
        }
    }

    private func sample() throws -> NotificationContent {
        try #require(NotificationRenderHarness.variants().first { $0.id == "W1-single" }?.content)
    }

    private func render(_ meter: NotificationMeter, dark: Bool = false) -> Data? {
        NotificationMeterThumbnail.png(for: meter, percentageMode: .remaining, tuning: .defaults,
                                       palette: MenuBarPalette(isDarkMenuBar: dark))
    }
}
