import Darwin
import Foundation
import UserNotifications

struct NotificationMeterAttachment {
    let file: URL
    let attachment: UNNotificationAttachment

    init?(png: Data, directory: URL = defaultDirectory) {
        let files = FileManager.default
        let path = directory.path
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { return nil }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == 0o700 else { return nil }
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        do {
            Self.removeStaleFiles(in: directory, files: files)
            try png.write(to: file, options: .atomic)
            attachment = try UNNotificationAttachment(identifier: "quota-meter", url: file)
            self.file = file
        } catch {
            try? files.removeItem(at: file)
            return nil
        }
    }

    static var defaultDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("org.pacemark.notification-meters", isDirectory: true)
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

}
