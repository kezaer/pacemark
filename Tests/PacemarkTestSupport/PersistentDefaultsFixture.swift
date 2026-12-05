import CoreFoundation
import Darwin
import Foundation
import Testing

/// For tests that exercise actual Foundation or third-party preference persistence.
public enum PersistentDefaultsFixture: String {
    case paceTolerance = "org.pacemark.tests.pace-tolerance"
    case update = "org.pacemark.tests.update"
    case warmUp = "org.pacemark.tests.warm-up"

    private static let runID = (ProcessInfo.processInfo.environment["PACEMARK_TEST_PREFERENCES_RUN_ID"]
        .flatMap(UUID.init(uuidString:)) ?? UUID()).uuidString.lowercased()

    public func run(_ body: (UserDefaults, String) throws -> Void) throws {
        let domain = "\(rawValue).run-\(Self.runID)"
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
        // A test host can reuse a suite within one run. Keep teardown serialized
        // across processes without creating a persistent lock file.
        let lock = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }

        let defaults = try #require(UserDefaults(suiteName: domain))
        let plist = directory.appendingPathComponent(domain).appendingPathExtension("plist")
        let failure = CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: plist.path])
        func synchronize() throws {
            guard defaults.synchronize(),
                  CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
                throw failure
            }
        }
        func clearDomain() throws {
            defaults.removePersistentDomain(forName: domain)
            try synchronize()
        }
        func removePlist() throws {
            do {
                try FileManager.default.removeItem(at: plist)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {}
        }
        func waitForPlist(_ matches: ([String: Any]?) -> Bool) throws {
            let clock = ContinuousClock()
            // The macOS preference daemon can batch disk writes about 10 seconds apart.
            let deadline = clock.now + .seconds(20)
            repeat {
                do {
                    let data = try Data(contentsOf: plist)
                    let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                    if let values, matches(values) { return }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    if matches(nil) { return }
                }
                Thread.sleep(forTimeInterval: 0.05)
            } while clock.now < deadline
            throw failure
        }

        try clearDomain()
        try removePlist()
        defer {
            do {
                // cfprefsd can return from synchronize while writes are pending.
                // Observe a checkpoint on disk, then wait for its removal to land
                // before unlinking the empty plist.
                let key = "PacemarkTestTeardownCheckpoint"
                let checkpoint = UUID().uuidString
                defaults.set(checkpoint, forKey: key)
                try synchronize()
                try waitForPlist { $0?[key] as? String == checkpoint }
            } catch {
                Issue.record(error, "Could not confirm the \(domain) test preference write")
            }
            do {
                try clearDomain()
                try waitForPlist { $0?.isEmpty ?? true }
                try removePlist()
            } catch {
                Issue.record(error, "Could not remove the \(domain) test preference domain")
            }
        }
        try body(defaults, domain)
    }
}
