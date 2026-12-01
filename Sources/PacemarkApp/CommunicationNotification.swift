import Foundation
import Intents
import PacemarkCore
import Security
import UserNotifications

enum CommunicationNotification {
    static let isEnabled: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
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
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: content.body,
            speakableGroupName: nil, conversationIdentifier: content.threadIdentifier,
            serviceName: nil, sender: sender, attachments: nil
        )
    }

    static func request(
        for content: NotificationContent, meter: NotificationMeter, png: Data
    ) async throws -> UNNotificationRequest {
        let intent = intent(for: content, meter: meter, png: png)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try await interaction.donate()
        let body = UserNotificationClient.notificationBody(for: content)
        let provided = try body.updating(from: intent)
        guard let updated = provided.mutableCopy() as? UNMutableNotificationContent else {
            throw CocoaError(.featureUnsupported)
        }
        // Keep the quota notice's routing, actions, and delivery level when adding sender metadata.
        updated.threadIdentifier = body.threadIdentifier
        updated.categoryIdentifier = body.categoryIdentifier
        updated.userInfo = body.userInfo
        updated.sound = body.sound
        updated.interruptionLevel = body.interruptionLevel
        return UNNotificationRequest(identifier: content.identifier, content: updated, trigger: nil)
    }
}
