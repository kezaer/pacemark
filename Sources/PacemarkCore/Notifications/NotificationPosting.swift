import Foundation

/// A pace banner Notification Center still shows, as Core needs it: its request identifier and
/// the opaque member payload it was posted with (owner, window, cycle and lifetime tokens).
public struct DeliveredBanner: Sendable, Equatable {
    public let identifier: String
    public let payload: PaceBannerPayload?

    public init(identifier: String, payload: PaceBannerPayload?) {
        self.identifier = identifier
        self.payload = payload
    }
}

/// KTD1: the one seam between Core's notification decisions and the system. Core never
/// imports UserNotifications; the app supplies the adapter, tests a recording fake.
public protocol NotificationPosting: Sendable {
    /// Hands one request to the system. True only when it was accepted: a denied,
    /// unavailable, or failed post returns false, so nothing is marked fired (KTD6).
    func post(_ content: NotificationContent) async -> Bool
    /// Fix round 4 (M6): the banners Notification Center shows right now. The withdrawal
    /// sweep reads this every time, so it never depends on Pacemark's own bookkeeping.
    func deliveredBanners() async -> [DeliveredBanner]
    /// Removes delivered banners. Fire and forget: the next sweep's read is the confirmation.
    func remove(identifiers: [String]) async
    /// Clears the OS interaction records associated with communication banners.
    func clearCommunicationDonations()
}

extension NotificationPosting {
    public func deliveredBanners() async -> [DeliveredBanner] { [] }
    public func remove(identifiers: [String]) async {}
    public func clearCommunicationDonations() {}
}

/// KTD9: the poster for every process that must never touch the notification center —
/// `swift run`, `--demo`, `--render-popover`, and hosted tests. It accepts nothing, so
/// the ledgers stay untouched and a later bundled run can still fire.
public struct InertNotificationPoster: NotificationPosting {
    public init() {}

    public func post(_ content: NotificationContent) async -> Bool { false }
}
