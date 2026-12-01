import Foundation
import Intents
import PacemarkCore
import Security
import Synchronization
import UserNotifications

final class CommunicationNotification: Sendable {
    typealias Donor = @Sendable (INInteraction, @escaping @Sendable ((any Error)?) -> Void) -> Void
    typealias Delete = @Sendable ([String]?, @escaping @Sendable () -> Void) -> Void

    private struct DonationState {
        var generation: UInt64 = 0
        var pendingClears = 0
    }

    private enum DonationError: Error { case timedOut, cleared }

    private let state = Mutex(DonationState())
    private let timeout: Duration
    private let donate: Donor
    private let delete: Delete

    init(
        timeout: Duration = .milliseconds(1_500),
        donate: @escaping Donor = { $0.donate(completion: $1) },
        delete: @escaping Delete = { identifiers, completion in
            if let identifiers {
                INInteraction.delete(with: identifiers) { _ in completion() }
            } else {
                INInteraction.deleteAll { _ in completion() }
            }
        }
    ) {
        self.timeout = timeout
        self.donate = donate
        self.delete = delete
    }

    // The native macOS banner drops the meter image and replaces the quota title with the sender.
    // Keep the standard banner until the communication presentation passes native QA.
    static let isEnabled = false

    static let isProvisioned: Bool = {
        guard let types = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String],
              types.contains("INSendMessageIntent"), let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.usernotifications.communication" as CFString, nil
        ) as? Bool == true
    }()

    static func intent(for content: NotificationContent, meter: NotificationMeter, png: Data) -> INSendMessageIntent {
        let sender = INPerson(
            personHandle: INPersonHandle(value: meter.senderName, type: .unknown),
            nameComponents: nil, displayName: meter.senderName, image: INImage(imageData: png),
            contactIdentifier: nil, customIdentifier: nil
        )
        return INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
            speakableGroupName: nil, conversationIdentifier: content.threadIdentifier,
            serviceName: nil, sender: sender, attachments: nil
        )
    }

    func request(
        for content: NotificationContent, meter: NotificationMeter, png: Data
    ) async throws -> UNNotificationRequest {
        guard let generation = state.withLock({ $0.pendingClears == 0 ? $0.generation : nil }) else {
            throw DonationError.cleared
        }
        let intent = Self.intent(for: content, meter: meter, png: png)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.identifier = meter.senderName
        interaction.groupIdentifier = content.threadIdentifier

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let completion = DonationCompletion(continuation)
            let timer = Task {
                do { try await Task.sleep(for: timeout) } catch { return }
                completion.finish(DonationError.timedOut)
            }
            donate(interaction) { [self, identifier = meter.senderName] error in
                let finished = completion.finish(error)
                if finished { timer.cancel() }
                if error == nil, !finished || state.withLock({ $0.generation != generation }) {
                    // The system can complete a donation after the timeout or a privacy erase.
                    delete([identifier]) {}
                }
            }
        }
        guard state.withLock({ $0.generation == generation }) else { throw DonationError.cleared }
        return try Self.updatedRequest(for: content) { try $0.updating(from: intent) }
    }

    func clearDonations() {
        state.withLock {
            $0.generation &+= 1
            $0.pendingClears += 1
        }
        delete(nil) { [self] in
            state.withLock { $0.pendingClears -= 1 }
        }
    }

    static func updatedRequest(
        for content: NotificationContent,
        updating: (UNNotificationContent) throws -> UNNotificationContent
    ) throws -> UNNotificationRequest {
        let body = UserNotificationClient.notificationBody(for: content)
        let provided = try updating(body)
        guard let updated = provided.mutableCopy() as? UNMutableNotificationContent else {
            throw CocoaError(.featureUnsupported)
        }
        // Preserve the quota notice, including its routing and delivery level, around the sender metadata.
        updated.title = body.title
        updated.body = body.body
        updated.threadIdentifier = body.threadIdentifier
        updated.categoryIdentifier = body.categoryIdentifier
        updated.userInfo = body.userInfo
        updated.sound = body.sound
        updated.interruptionLevel = body.interruptionLevel
        return UNNotificationRequest(identifier: content.identifier, content: updated, trigger: nil)
    }

    private final class DonationCompletion: Sendable {
        private let pending: Mutex<CheckedContinuation<Void, any Error>?>

        init(_ continuation: CheckedContinuation<Void, any Error>) { pending = Mutex(continuation) }

        @discardableResult
        func finish(_ error: (any Error)?) -> Bool {
            let continuation = pending.withLock {
                let continuation = $0
                $0 = nil
                return continuation
            }
            guard let continuation else { return false }
            if let error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume()
            }
            return true
        }
    }
}
