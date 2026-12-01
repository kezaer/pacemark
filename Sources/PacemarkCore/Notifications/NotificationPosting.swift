import Foundation

/// An active or waiting callout and the data needed to withdraw it when its reading is stale.
public struct QueuedCallout: Sendable, Equatable {
    public let identifier: String
    public let payload: PaceBannerPayload?
    public let calloutMoment: PaceCoachMoment?

    public init(identifier: String, payload: PaceBannerPayload?, calloutMoment: PaceCoachMoment? = nil) {
        self.identifier = identifier
        self.payload = payload
        self.calloutMoment = calloutMoment
    }
}

/// The boundary between Core's alert decisions and the menu bar.
public protocol NotificationPosting: Sendable {
    /// True when the presenter accepts the callout. A rejected alert leaves the ledgers unchanged.
    func post(_ content: NotificationContent) async -> Bool
    /// Accepts a batch of individual pace callouts under one cap reservation.
    func postPace(_ batch: NotificationContent, individual: [NotificationContent]) async -> Bool
    func queuedCallouts() async -> [QueuedCallout]
    func remove(identifiers: [String]) async
}

extension NotificationPosting {
    public func postPace(_ batch: NotificationContent, individual: [NotificationContent]) async -> Bool {
        await post(batch)
    }
    public func queuedCallouts() async -> [QueuedCallout] { [] }
    public func remove(identifiers: [String]) async {}
}

/// Used by diagnostic and fixture launches to keep alert ledgers untouched.
public struct InertNotificationPoster: NotificationPosting {
    public init() {}

    public func post(_ content: NotificationContent) async -> Bool { false }
}
