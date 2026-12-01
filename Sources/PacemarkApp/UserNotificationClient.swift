import AppKit
import Foundation
import PacemarkCore
import UserNotifications

/// KTD11: the permission states the Notifications pane reads. `authorized` includes
/// provisional; `unavailable` is an unbundled process that must never reach the center.
enum NotificationAuthorization: Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case unavailable

    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .authorized, .provisional: self = .authorized
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        // A state this build does not know posts nothing, the same as a refusal.
        @unknown default: self = .denied
        }
    }
}

/// The permission half of the client, which Settings drives (R17, R18).
protocol NotificationAuthorizing: Sendable {
    func authorizationStatus() async -> NotificationAuthorization
    /// Asks once with alert and sound (KTD11) and returns the state that results.
    func requestAuthorization() async -> NotificationAuthorization
    /// R18: Pacemark's row in System Settings › Notifications.
    @MainActor func openSystemSettings()
}

/// What composition hands the store's coordinator and `SettingsView`: one object that
/// posts (Core's seam, KTD1) and reports permission.
protocol NotificationClient: NotificationPosting, NotificationAuthorizing {
    /// KTD10: `AppDelegate` installs the presentation delegate before launch completes.
    @MainActor func installPresentationDelegate()
    /// §3.9 / R8: the main-actor handler banner actions are routed to.
    @MainActor func setActionHandler(_ handler: @escaping @MainActor @Sendable (PaceBannerActionRequest) -> Void)
}

extension NotificationClient {
    @MainActor func installPresentationDelegate() {}
    @MainActor func setActionHandler(_ handler: @escaping @MainActor @Sendable (PaceBannerActionRequest) -> Void) {}
}

/// R8: what a banner action carries across the delegate boundary. Extracted on the delegate's
/// own thread from the non-Sendable response, so only this value hops to the main actor. The
/// payload is opaque (owner tokens, window ids, cycle numbers).
struct PaceBannerActionRequest: Sendable, Equatable {
    let actionIdentifier: String
    let payload: PaceBannerPayload?
    /// Fix round 4 (M6): macOS's request identifier for the banner that was clicked.
    let requestIdentifier: String?

    init(actionIdentifier: String, payload: PaceBannerPayload?, requestIdentifier: String? = nil) {
        self.actionIdentifier = actionIdentifier
        self.payload = payload
        self.requestIdentifier = requestIdentifier
    }

    init(actionIdentifier: String, userInfo: [AnyHashable: Any], requestIdentifier: String? = nil) {
        self.actionIdentifier = actionIdentifier
        payload = (userInfo[PaceBannerPayload.userInfoKey] as? String).flatMap(PaceBannerPayload.init(userInfoValue:))
        self.requestIdentifier = requestIdentifier
    }
}

/// Holds the main-actor action handler for the nonisolated delegate. A click that arrives
/// before the handler is installed (the app launched by the click) waits for it.
final class NotificationActionRelay: @unchecked Sendable { // guarded by `lock`
    private let lock = NSLock()
    private var handler: (@MainActor @Sendable (PaceBannerActionRequest) -> Void)?
    private var waiting: [PaceBannerActionRequest] = []

    func setHandler(_ handler: @escaping @MainActor @Sendable (PaceBannerActionRequest) -> Void) {
        let queued = lock.withLock {
            self.handler = handler
            defer { waiting = [] }
            return waiting
        }
        guard !queued.isEmpty else { return }
        Task { @MainActor in queued.forEach(handler) }
    }

    func deliver(_ request: PaceBannerActionRequest) {
        let handler: (@MainActor @Sendable (PaceBannerActionRequest) -> Void)? = lock.withLock {
            if self.handler == nil { waiting.append(request) }
            return self.handler
        }
        guard let handler else { return }
        Task { @MainActor in handler(request) }
    }
}

/// The main bundle as KTD9 reads it, injected so tests prove the guard without a launch.
struct NotificationBundleDescriptor: Sendable, Equatable {
    let identifier: String?
    let url: URL

    static var main: NotificationBundleDescriptor {
        NotificationBundleDescriptor(identifier: Bundle.main.bundleIdentifier, url: Bundle.main.bundleURL)
    }

    /// KTD9: `UNUserNotificationCenter.current()` raises an uncatchable Objective-C
    /// exception without a bundle proxy, so only a real `.app` with an identifier may call it.
    var supportsUserNotifications: Bool {
        guard let identifier, !identifier.isEmpty else { return false }
        return url.pathExtension == "app"
    }
}

/// The slice of `UNUserNotificationCenter` the client uses, so tests substitute a
/// recording fake and never touch the real center.
protocol UserNotificationCenterClient: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    @MainActor func setDelegate(_ delegate: NotificationPresentationDelegate)
    /// §3.9: the pace banners' action sets.
    @MainActor func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    /// M6: removes delivered banners.
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
    /// M6 (fix round 4): the delivered banners' identifiers and pace payloads, extracted from
    /// the non-Sendable notifications inside the center.
    func deliveredBanners() async -> [DeliveredBanner]
}

/// The real center. Built only behind the KTD9 guard.
private struct SystemUserNotificationCenter: UserNotificationCenterClient, @unchecked Sendable { // the center is thread-safe
    let center: UNUserNotificationCenter

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await center.requestAuthorization(options: options)
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    @MainActor func setDelegate(_ delegate: NotificationPresentationDelegate) {
        center.delegate = delegate
    }

    @MainActor func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func deliveredBanners() async -> [DeliveredBanner] {
        await center.deliveredNotifications().map { notification in
            let request = notification.request
            let payload = (request.content.userInfo[PaceBannerPayload.userInfoKey] as? String)
                .flatMap(PaceBannerPayload.init(userInfoValue:))
            return DeliveredBanner(identifier: request.identifier, payload: payload)
        }
    }
}

/// KTD10: nonisolated and completion-handler based — a `@MainActor` delegate with async
/// methods fails to compile over the non-Sendable `UNNotification` parameters. KTD8:
/// `willPresent` keeps banners showing while Settings is frontmost. R2: a silent request (no
/// sound, praise) stays silent in the foreground too. §3.9 / R8: `didReceive` extracts a
/// Sendable request and the relay hops it to the main-actor handler; a plain click (the
/// default action) and a dismissal do nothing. `center.delegate` is weak, so the client holds
/// this strongly.
final class NotificationPresentationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let presentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound]
    static let silentPresentationOptions: UNNotificationPresentationOptions = [.banner, .list]

    let relay = NotificationActionRelay()

    static func presentationOptions(playsSound: Bool) -> UNNotificationPresentationOptions {
        playsSound ? presentationOptions : silentPresentationOptions
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentationOptions(playsSound: notification.request.content.sound != nil))
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        receive(actionIdentifier: response.actionIdentifier, userInfo: response.notification.request.content.userInfo,
                requestIdentifier: response.notification.request.identifier)
        completionHandler()
    }

    /// The testable half of `didReceive`. Only registered banner actions reach the handler.
    func receive(actionIdentifier: String, userInfo: [AnyHashable: Any], requestIdentifier: String? = nil) {
        guard Self.routedActions.contains(actionIdentifier) else { return }
        relay.deliver(PaceBannerActionRequest(actionIdentifier: actionIdentifier, userInfo: userInfo,
                                              requestIdentifier: requestIdentifier))
    }

    static let routedActions: Set<String> = [
        PaceBannerCategory.Action.mute, PaceBannerCategory.Action.chooseMute,
        PaceBannerCategory.Action.adjustLimits, PaceBannerCategory.Action.notificationSettings, SignOutBanner.action,
    ]

    /// §3.9: a single-limit banner mutes directly; a grouped one opens the limit chooser. The
    /// two Settings actions bring Pacemark forward.
    static var categories: Set<UNNotificationCategory> {
        let mute = UNNotificationAction(identifier: PaceBannerCategory.Action.mute, title: PaceBannerCategory.muteTitle, options: [])
        let choose = UNNotificationAction(identifier: PaceBannerCategory.Action.chooseMute,
                                          title: PaceBannerCategory.chooseMuteTitle, options: [.foreground])
        let adjust = UNNotificationAction(identifier: PaceBannerCategory.Action.adjustLimits,
                                          title: PaceBannerCategory.adjustLimitsTitle, options: [.foreground])
        let settings = UNNotificationAction(identifier: PaceBannerCategory.Action.notificationSettings,
                                            title: PaceBannerCategory.notificationSettingsTitle, options: [.foreground])
        let signIn = UNNotificationAction(identifier: SignOutBanner.action,
                                          title: ProviderSignInCopy.button, options: [.foreground])
        return [
            UNNotificationCategory(identifier: SignOutBanner.category, actions: [signIn], intentIdentifiers: []),
            UNNotificationCategory(identifier: PaceBannerCategory.single, actions: [mute, adjust, settings], intentIdentifiers: []),
            UNNotificationCategory(identifier: PaceBannerCategory.grouped, actions: [choose, adjust, settings], intentIdentifiers: []),
        ]
    }
}

/// The bundled app's client (U5). Posts through `UNUserNotificationCenter` and reports its
/// permission. Built by `make`, which returns an inert client whenever KTD9's guard fails.
struct UserNotificationClient: NotificationClient {
    typealias CommunicationRequest = @Sendable
        (NotificationContent, NotificationMeter, Data) async throws -> UNNotificationRequest
    /// KTD11: never provisional, because a quiet delivery defeats a reminder.
    static let requestedOptions: UNAuthorizationOptions = [.alert, .sound]
    static let settingsPaneURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!

    private let center: any UserNotificationCenterClient
    private let bundleIdentifier: String?
    private let presentationDelegate = NotificationPresentationDelegate()
    private let renderMeter: @MainActor @Sendable (NotificationMeter) -> Data?
    private let communicationRequest: CommunicationRequest?
    private let clearDonations: @Sendable () -> Void
    private let attachmentDirectory: URL
    private let openURL: @MainActor @Sendable (URL) -> Bool

    init(
        center: any UserNotificationCenterClient,
        bundleIdentifier: String?,
        renderMeter: @escaping @MainActor @Sendable (NotificationMeter) -> Data? = { _ in nil },
        communicationRequest: CommunicationRequest? = nil,
        clearDonations: @escaping @Sendable () -> Void = {},
        attachmentDirectory: URL = NotificationMeterAttachment.defaultDirectory,
        openURL: @escaping @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.center = center
        self.bundleIdentifier = bundleIdentifier
        self.renderMeter = renderMeter
        self.communicationRequest = communicationRequest
        self.clearDonations = clearDonations
        self.attachmentDirectory = attachmentDirectory
        self.openURL = openURL
    }

    /// KTD9: `center` is only evaluated once the bundle guard passes.
    static func make(
        bundle: NotificationBundleDescriptor = .main,
        renderMeter: @escaping @MainActor @Sendable (NotificationMeter) -> Data? = { _ in nil },
        center: () -> any UserNotificationCenterClient = {
            SystemUserNotificationCenter(center: UNUserNotificationCenter.current())
        }
    ) -> any NotificationClient {
        guard bundle.supportsUserNotifications else { return InertNotificationClient() }
        let communication = CommunicationNotification()
        return UserNotificationClient(
            center: center(), bundleIdentifier: bundle.identifier, renderMeter: renderMeter,
            communicationRequest: CommunicationNotification.isEnabled ? communication.request : nil,
            clearDonations: communication.clearDonations
        )
    }

    /// KTD12: the Core identifiers become the request and thread identifiers unchanged, so
    /// a repost replaces its banner. §3.5 revises KTD10 for pace levels only: `.active` with
    /// sound (reminders, banked resets, pace warnings), `.passive` and silent (praise). R8: the
    /// action payload rides in userInfo as one opaque string.
    static func request(
        for content: NotificationContent, attachment: UNNotificationAttachment? = nil
    ) -> UNNotificationRequest {
        let body = notificationBody(for: content)
        if let attachment { body.attachments = [attachment] }
        return UNNotificationRequest(identifier: content.identifier, content: body, trigger: nil)
    }

    static func notificationBody(for content: NotificationContent) -> UNMutableNotificationContent {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.threadIdentifier = content.threadIdentifier
        body.sound = content.level.playsSound ? .default : nil
        body.interruptionLevel = content.level == .active ? .active : .passive
        if let category = content.categoryIdentifier { body.categoryIdentifier = category }
        if let payload = content.payload { body.userInfo = [PaceBannerPayload.userInfoKey: payload.userInfoValue] }
        return body
    }

    /// Deep link to Pacemark's own row; the bare pane when there is no identifier or the
    /// deep link cannot be opened. `?id=` is community-documented, not Apple API.
    static func systemSettingsURLs(bundleIdentifier: String?) -> [URL] {
        var urls: [URL] = []
        if let bundleIdentifier, !bundleIdentifier.isEmpty,
           let deepLink = URL(string: "\(settingsPaneURL.absoluteString)?id=\(bundleIdentifier)") {
            urls.append(deepLink)
        }
        urls.append(settingsPaneURL)
        return urls
    }

    func authorizationStatus() async -> NotificationAuthorization {
        NotificationAuthorization(await center.authorizationStatus())
    }

    func requestAuthorization() async -> NotificationAuthorization {
        // A thrown request (already denied, or a system error) is read back as the status.
        _ = try? await center.requestAuthorization(options: Self.requestedOptions)
        return await authorizationStatus()
    }

    /// KTD6: accepted only when authorized and the center took the request. macOS accepts
    /// `add` silently while denied, so the status is checked first; otherwise a denied
    /// post would mark rules fired that the user never saw.
    func post(_ content: NotificationContent) async -> Bool {
        guard await authorizationStatus() == .authorized else {
            if communicationRequest != nil { clearCommunicationDonations() }
            return false
        }
        if let meter = content.meter, let png = await renderMeter(meter) {
            let imageRequest: UNNotificationRequest?
            var source: NotificationMeterAttachment?
            defer { source?.removeSource() }
            if let communicationRequest {
                imageRequest = try? await communicationRequest(content, meter, png)
                guard await authorizationStatus() == .authorized else {
                    clearCommunicationDonations()
                    return false
                }
            } else {
                source = NotificationMeterAttachment(png: png, directory: attachmentDirectory)
                imageRequest = source.map { Self.request(for: content, attachment: $0.attachment) }
            }
            if let imageRequest {
                do {
                    try await center.add(imageRequest)
                    return true
                } catch {
                    // Retry the same request identifier with plain content unless permission was revoked.
                    if (error as? UNError)?.code == .notificationsNotAllowed {
                        if communicationRequest != nil { clearCommunicationDonations() }
                        return false
                    }
                    if communicationRequest != nil, await authorizationStatus() != .authorized {
                        clearCommunicationDonations()
                        return false
                    }
                }
            }
        }
        do {
            try await center.add(Self.request(for: content))
            return true
        } catch {
            return false
        }
    }

    /// M6 (fix round 4): the withdrawal sweep reads Notification Center through the client.
    func deliveredBanners() async -> [DeliveredBanner] {
        await center.deliveredBanners()
    }

    /// Fire and forget; the next sweep's read confirms it.
    func remove(identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func clearCommunicationDonations() { clearDonations() }

    @MainActor func openSystemSettings() {
        for url in Self.systemSettingsURLs(bundleIdentifier: bundleIdentifier) where openURL(url) {
            return
        }
    }

    @MainActor func installPresentationDelegate() {
        center.setDelegate(presentationDelegate)
        center.setNotificationCategories(NotificationPresentationDelegate.categories)
    }

    @MainActor func setActionHandler(_ handler: @escaping @MainActor @Sendable (PaceBannerActionRequest) -> Void) {
        presentationDelegate.relay.setHandler(handler)
    }
}

/// KTD9: the client for `swift run`, `--demo`, `--render-popover`, and hosted tests. It
/// never touches the center: nothing posts and permission reads `unavailable`.
struct InertNotificationClient: NotificationClient {
    func post(_ content: NotificationContent) async -> Bool { false }
    func authorizationStatus() async -> NotificationAuthorization { .unavailable }
    func requestAuthorization() async -> NotificationAuthorization { .unavailable }
    @MainActor func openSystemSettings() {}
}

/// A scripted client for app tests and the render harness (U6): a fixed status, the
/// state a request resolves to, and a record of what was asked.
final class ScriptedNotificationClient: NotificationClient, @unchecked Sendable { // state is lock-guarded
    private let lock = NSLock()
    private var _status: NotificationAuthorization
    private var _requestOutcome: NotificationAuthorization
    private var _requestCount = 0
    private var _openSettingsCount = 0
    private var _posted: [NotificationContent] = []

    init(status: NotificationAuthorization, requestOutcome: NotificationAuthorization? = nil) {
        _status = status
        _requestOutcome = requestOutcome ?? status
    }

    var status: NotificationAuthorization {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }

    var requestOutcome: NotificationAuthorization {
        get { lock.withLock { _requestOutcome } }
        set { lock.withLock { _requestOutcome = newValue } }
    }

    var requestCount: Int { lock.withLock { _requestCount } }
    var openSettingsCount: Int { lock.withLock { _openSettingsCount } }
    var posted: [NotificationContent] { lock.withLock { _posted } }

    func authorizationStatus() async -> NotificationAuthorization { status }

    func requestAuthorization() async -> NotificationAuthorization {
        lock.withLock {
            _requestCount += 1
            // Only an undecided prompt changes anything, as with the real center.
            if _status == .notDetermined { _status = _requestOutcome }
            return _status
        }
    }

    func post(_ content: NotificationContent) async -> Bool {
        lock.withLock {
            _posted.append(content)
            return _status == .authorized
        }
    }

    @MainActor func openSystemSettings() {
        lock.withLock { _openSettingsCount += 1 }
    }
}
