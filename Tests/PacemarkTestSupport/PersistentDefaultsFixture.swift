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

    /// Each call gets its own domain, `<suite>.run-<run id>.<8 hex>`, so no test can see another's
    /// pending writes and teardown never waits on cfprefsd, which batches disk writes about 10 s
    /// apart. Scripts/check-test-preferences.sh waits one interval after the run and removes this
    /// run's files before its leak check.
    public func run(_ body: (UserDefaults, String) throws -> Void) throws {
        let suffix = UUID().uuidString.lowercased().prefix(8)
        let domain = "\(rawValue).run-\(Self.runID).\(suffix)"
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
            .appendingPathComponent(domain).appendingPathExtension("plist")
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            _ = CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            try? FileManager.default.removeItem(at: plist)
        }
        try body(defaults, domain)
    }
}
