import Foundation
import UserNotifications

struct NotificationMeterAttachment {
    let file: URL
    let attachment: UNNotificationAttachment

    init?(png: Data) {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("org.pacemark.notification-meters", isDirectory: true)
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            Self.removeStaleFiles(in: directory, files: files)
            try png.write(to: file, options: .atomic)
            attachment = try UNNotificationAttachment(identifier: "quota-meter", url: file)
            self.file = file
        } catch {
            try? files.removeItem(at: file)
            return nil
        }
    }

    func removeSource() {
        // The system has usually moved the file once add finishes.
        try? FileManager.default.removeItem(at: file)
    }

    private static func removeStaleFiles(in directory: URL, files: FileManager) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        else { return }
        // A different app instance can still be submitting its own file in this directory.
        let cutoff = Date.now.addingTimeInterval(-86_400)
        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            try? files.removeItem(at: entry)
        }
    }

    static func wasRejected(_ error: any Error) -> Bool {
        guard let error = error as? UNError else { return false }
        switch error.code {
        case .attachmentInvalidURL, .attachmentUnrecognizedType, .attachmentInvalidFileSize,
             .attachmentNotInDataStore, .attachmentMoveIntoDataStoreFailed, .attachmentCorrupt:
            return true
        default:
            return false
        }
    }
}
