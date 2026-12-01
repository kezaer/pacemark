import Foundation
import Testing
import UserNotifications
import PacemarkCore
@testable import Pacemark

/// U5: the UserNotifications adapter and its composition (KTD9–KTD12). Every test runs
/// against injected bundle, environment, and center seams; none reaches the real center.
@MainActor
@Suite(.sharedAppState)
struct NotificationClientTests {
    private let appBundle = NotificationBundleDescriptor(
        identifier: "org.pacemark",
        url: URL(fileURLWithPath: "/Applications/Pacemark.app")
    )
    private let sampleContent = NotificationContent(
        identifier: "use-it-up.codex.primary.weekly.29839260",
        threadIdentifier: "codex.primary",
        title: "27% of Codex Weekly is still unused",
        body: "Resets in 5h, today at 4:00 PM."
    )

    // MARK: KTD9 bundle guard

    @Test func unbundledProcessGetsTheInertClientWithoutTouchingTheCenter() async {
        let unbundled = [
            NotificationBundleDescriptor(identifier: nil, url: URL(fileURLWithPath: "/Users/me/pacemark/.build/debug")),
            NotificationBundleDescriptor(identifier: "org.pacemark", url: URL(fileURLWithPath: "/Users/me/.build/debug/Pacemark")),
            NotificationBundleDescriptor(identifier: nil, url: URL(fileURLWithPath: "/Applications/Pacemark.app")),
            NotificationBundleDescriptor(identifier: "", url: URL(fileURLWithPath: "/Applications/Pacemark.app")),
        ]
        for bundle in unbundled {
            var centerBuilt = false
            let client = UserNotificationClient.make(bundle: bundle, center: {
                centerBuilt = true
                return RecordingNotificationCenter()
            })
            #expect(!bundle.supportsUserNotifications)
            #expect(client is InertNotificationClient)
            #expect(!centerBuilt)
            #expect(await client.authorizationStatus() == .unavailable)
        }
    }

    @Test func bundledAppBuildsTheRealClientOnce() {
        var builds = 0
        let client = UserNotificationClient.make(bundle: appBundle, center: {
            builds += 1
            return RecordingNotificationCenter()
        })
        #expect(appBundle.supportsUserNotifications)
        #expect(client is UserNotificationClient)
        #expect(builds == 1)
    }

    // MARK: KTD11 authorization

    @Test func authorizationStatusesMapToTheFourPaneStates() {
        #expect(NotificationAuthorization(.authorized) == .authorized)
        #expect(NotificationAuthorization(.provisional) == .authorized)
        #expect(NotificationAuthorization(.denied) == .denied)
        #expect(NotificationAuthorization(.notDetermined) == .notDetermined)
    }

    @Test func requestAsksForAlertAndSoundOnlyAndReturnsTheResultingState() async {
        let center = RecordingNotificationCenter(status: .notDetermined, statusAfterRequest: .denied)
        let client = UserNotificationClient(center: center, bundleIdentifier: appBundle.identifier)
        #expect(await client.authorizationStatus() == .notDetermined)
        #expect(await client.requestAuthorization() == .denied)
        #expect(center.requestedOptions == [[.alert, .sound]])
        #expect(!UserNotificationClient.requestedOptions.contains(.provisional))
    }

    @Test func aThrowingRequestReadsBackTheStatus() async {
        let center = RecordingNotificationCenter(status: .denied, requestThrows: true)
        let client = UserNotificationClient(center: center, bundleIdentifier: appBundle.identifier)
        #expect(await client.requestAuthorization() == .denied)
    }

    // MARK: KTD6 / KTD12 posting

    @Test func authorizedPostAddsARequestWithTheCoreIdentifiers() async throws {
        let center = RecordingNotificationCenter(status: .authorized)
        let client = UserNotificationClient(center: center, bundleIdentifier: appBundle.identifier)
        #expect(await client.post(sampleContent))

        let request = try #require(center.addedRequests.first)
        #expect(center.addedRequests.count == 1)
        #expect(request.identifier == sampleContent.identifier)
        #expect(request.content.threadIdentifier == sampleContent.threadIdentifier)
        #expect(request.content.title == sampleContent.title)
        #expect(request.content.body == sampleContent.body)
        #expect(request.trigger == nil)
    }

    /// M6 (fix round 4): the sweep's two seams pass straight through to the center.
    @Test func theSweepReadsAndRemovesThroughTheCenter() async {
        let center = RecordingNotificationCenter(status: .authorized)
        let client = UserNotificationClient(center: center, bundleIdentifier: appBundle.identifier)
        let payload = PaceBannerPayload(limits: [.init(owner: "t:a", windowID: "weekly", cycleIndex: 0)])
        center.setDelivered([DeliveredBanner(identifier: "pace.warning.1", payload: payload),
                             DeliveredBanner(identifier: "use-it-up.1", payload: nil)])
        #expect(await client.deliveredBanners().map(\.identifier) == ["pace.warning.1", "use-it-up.1"])
        await client.remove(identifiers: [])
        #expect(center.removed.isEmpty)
        await client.remove(identifiers: ["pace.warning.1"])
        #expect(center.removed == ["pace.warning.1"])
    }

    @Test func deniedOrFailedPostReportsFailure() async {
        let denied = RecordingNotificationCenter(status: .denied)
        #expect(!(await UserNotificationClient(center: denied, bundleIdentifier: appBundle.identifier).post(sampleContent)))
        #expect(denied.addedRequests.isEmpty)

        let undecided = RecordingNotificationCenter(status: .notDetermined)
        #expect(!(await UserNotificationClient(center: undecided, bundleIdentifier: appBundle.identifier).post(sampleContent)))
        #expect(undecided.addedRequests.isEmpty)

        let failing = RecordingNotificationCenter(status: .authorized, addThrows: true)
        #expect(!(await UserNotificationClient(center: failing, bundleIdentifier: appBundle.identifier).post(sampleContent)))
    }

    @Test func inertClientPostsNothingAndReportsUnavailable() async {
        let client = InertNotificationClient()
        #expect(!(await client.post(sampleContent)))
        #expect(await client.authorizationStatus() == .unavailable)
        #expect(await client.requestAuthorization() == .unavailable)
    }

    // MARK: KTD10 delegate

    @Test func delegateIsInstalledAndPresentsBannerListAndSound() {
        let center = RecordingNotificationCenter()
        let client = UserNotificationClient(center: center, bundleIdentifier: appBundle.identifier)
        client.installPresentationDelegate()
        #expect(center.delegate != nil)
        #expect(NotificationPresentationDelegate.presentationOptions == [.banner, .list, .sound])
    }

    // MARK: R18 System Settings link

    @Test func openSystemSettingsTriesTheDeepLinkThenTheBarePane() {
        let opened = OpenedURLs()
        let deepLinkFails = UserNotificationClient(
            center: RecordingNotificationCenter(),
            bundleIdentifier: "org.pacemark",
            openURL: { url in
                opened.urls.append(url)
                return !url.absoluteString.contains("?id=")
            }
        )
        deepLinkFails.openSystemSettings()
        #expect(opened.urls.map(\.absoluteString) == [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=org.pacemark",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
        ])

        opened.urls.removeAll()
        let deepLinkOpens = UserNotificationClient(
            center: RecordingNotificationCenter(),
            bundleIdentifier: "org.pacemark",
            openURL: { url in
                opened.urls.append(url)
                return true
            }
        )
        deepLinkOpens.openSystemSettings()
        #expect(opened.urls.count == 1)

        #expect(UserNotificationClient.systemSettingsURLs(bundleIdentifier: nil) == [UserNotificationClient.settingsPaneURL])
    }

    // MARK: Composition

    @Test func compositionPicksTheInertClientWhereverTheCenterIsOffLimits() {
        let hosted = ["XCTestConfigurationFilePath": "/tmp/PacemarkAppTests.xctestconfiguration"]
        #expect(AppComposition.usesInertNotificationClient(arguments: ["Pacemark"], environment: hosted, bundle: appBundle))
        #expect(AppComposition.usesInertNotificationClient(arguments: ["Pacemark", "--demo"], environment: [:], bundle: appBundle))
        #expect(AppComposition.usesInertNotificationClient(arguments: ["Pacemark", "--demo", "multi-2"], environment: [:], bundle: appBundle))
        #expect(AppComposition.usesInertNotificationClient(
            arguments: ["Pacemark", "--render-popover", "/tmp/shots"], environment: [:], bundle: appBundle
        ))
        #expect(AppComposition.usesInertNotificationClient(
            arguments: ["Pacemark", "--bench-ui", "popover"], environment: [:], bundle: appBundle
        ))
        #expect(AppComposition.usesInertNotificationClient(
            arguments: ["Pacemark"],
            environment: [:],
            bundle: NotificationBundleDescriptor(identifier: nil, url: URL(fileURLWithPath: "/tmp/.build/debug"))
        ))
        #expect(!AppComposition.usesInertNotificationClient(arguments: ["Pacemark"], environment: [:], bundle: appBundle))

        #expect(AppComposition.makeNotificationClient(arguments: ["Pacemark"], environment: hosted, bundle: appBundle)
            is InertNotificationClient)
        // This process is the XCTest host: no system prompt or real banner during `xcodebuild test`.
        #expect(AppComposition.usesInertNotificationClient())
        #expect(AppComposition.notificationClient is InertNotificationClient)
    }

    // MARK: Scripted client (U6 fake)

    @Test func scriptedClientResolvesOnlyAnUndecidedPrompt() async {
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: .denied)
        #expect(await client.requestAuthorization() == .denied)
        #expect(await client.requestAuthorization() == .denied)
        #expect(client.requestCount == 2)
        client.status = .authorized
        #expect(await client.authorizationStatus() == .authorized)
        #expect(await client.post(sampleContent))
    }
}

@MainActor
private final class OpenedURLs {
    var urls: [URL] = []
}

/// `UNUserNotificationCenter` double: scripted status and failures, and a record of the
/// requests and options it was handed.
final class RecordingNotificationCenter: UserNotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    private var status: UNAuthorizationStatus
    private let statusAfterRequest: UNAuthorizationStatus?
    private let requestThrows: Bool
    private let addThrows: Bool
    private var firstAddError: (any Error)?
    private let attachmentError: (any Error)?
    private var _requestedOptions: [UNAuthorizationOptions] = []
    private var _addedRequests: [UNNotificationRequest] = []
    private var _attachmentAttempts = 0
    private var _addAttempts = 0
    private(set) var delegate: NotificationPresentationDelegate?

    init(
        status: UNAuthorizationStatus = .authorized,
        statusAfterRequest: UNAuthorizationStatus? = nil,
        requestThrows: Bool = false,
        addThrows: Bool = false,
        attachmentError: (any Error)? = nil,
        firstAddError: (any Error)? = nil
    ) {
        self.status = status
        self.statusAfterRequest = statusAfterRequest
        self.requestThrows = requestThrows
        self.addThrows = addThrows
        self.attachmentError = attachmentError
        self.firstAddError = firstAddError
    }

    var requestedOptions: [UNAuthorizationOptions] { lock.withLock { _requestedOptions } }
    var addedRequests: [UNNotificationRequest] { lock.withLock { _addedRequests } }
    var attachmentAttempts: Int { lock.withLock { _attachmentAttempts } }
    var addAttempts: Int { lock.withLock { _addAttempts } }

    func authorizationStatus() async -> UNAuthorizationStatus { lock.withLock { status } }
    func setAuthorizationStatus(_ status: UNAuthorizationStatus) { lock.withLock { self.status = status } }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try lock.withLock {
            _requestedOptions.append(options)
            if let statusAfterRequest { status = statusAfterRequest }
            if requestThrows { throw CenterFailure() }
            return status == .authorized
        }
    }

    func add(_ request: UNNotificationRequest) async throws {
        try lock.withLock {
            _addAttempts += 1
            if let firstAddError {
                self.firstAddError = nil
                throw firstAddError
            }
            if !request.content.attachments.isEmpty {
                _attachmentAttempts += 1
                if let attachmentError { throw attachmentError }
            }
            if addThrows { throw CenterFailure() }
            _addedRequests.append(request)
        }
    }

    @MainActor func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        lock.withLock { _categories = categories }
    }

    var categories: Set<UNNotificationCategory> { lock.withLock { _categories } }
    private var _removed: [String] = []
    var removed: [String] { lock.withLock { _removed } }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        lock.withLock { _removed += identifiers }
    }

    private var _delivered: [DeliveredBanner] = []
    func setDelivered(_ banners: [DeliveredBanner]) { lock.withLock { _delivered = banners } }
    func deliveredBanners() async -> [DeliveredBanner] { lock.withLock { _delivered } }
    private var _categories: Set<UNNotificationCategory> = []

    @MainActor func setDelegate(_ delegate: NotificationPresentationDelegate) {
        self.delegate = delegate
    }

    private struct CenterFailure: Error {}
}
