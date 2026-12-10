import Foundation
import PacemarkCore

final class DemoLaunchAtLogin: LaunchAtLoginControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    var status: LaunchAtLoginStatus { lock.withLock { enabled ? .enabled : .notRegistered } }
    func setEnabled(_ enabled: Bool) throws { lock.withLock { self.enabled = enabled } }
}

/// Exercises update controls in a fixture without starting Sparkle.
@MainActor
final class DemoSoftwareUpdateController: SoftwareUpdateControlling {
    let canCheckForUpdates = true
    let allowsAutomaticUpdates = true
    let presentation = SoftwareUpdatePresentation()
    let lastUpdateCheckDate: Date?

    init(availability: SoftwareUpdatePresentation.Availability = .none, lastUpdateCheckDate: Date? = nil) {
        self.lastUpdateCheckDate = lastUpdateCheckDate
        presentation.availability = availability
        presentation.canCheckForUpdates = true
        presentation.automaticChecks = true
    }

    var automaticallyChecksForUpdates: Bool {
        get { presentation.automaticChecks }
        set { presentation.automaticChecks = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { presentation.automaticDownloads }
        set { presentation.automaticDownloads = newValue }
    }

    func checkForUpdates() {}
}

extension AppComposition {
    @MainActor
    static func makeAgentAccess(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        live: () -> AgentAccessController
    ) -> AgentAccessController {
        if usesIsolatedServices(arguments: arguments, environment: environment) || arguments.contains("--qa-display") {
            return AgentAccessController(demo: DemoAgentAccess.Pose(arguments: arguments))
        }
        return live()
    }

    static func makeSettingsCredentialStore(isDemo: Bool, apiKeyStore: (any APIKeyStoring)? = nil) -> CredentialStore {
        CredentialStore(apiKeyStore: isDemo ? DemoAPIKeyStore() : apiKeyStore ?? KeychainAPIKeyStore())
    }

    static func makeSettingsDuplicateDetector(isDemo: Bool,
        readIdentity: @escaping @Sendable (AccountID) -> AccountIdentity? = {
            ClaudeAccountEmailFileReader.forAccount($0).readAccountIdentity().identity
        }) -> ClaudeDuplicateLoginDetector {
        if isDemo { return ClaudeDuplicateLoginDetector(readIdentity: { _ in nil }) }
        return ClaudeDuplicateLoginDetector(readIdentity: readIdentity)
    }

    /// Default-login plan U11: like the duplicate detector, a demo or hosted-test launch
    /// gets an in-memory record store and never reads or writes `defaultLoginRecords.v1`.
    static func makeDefaultLoginRecordStore(isDemo: Bool,
        defaults: UserDefaults = launchDefaults) -> any DefaultLoginRecordStoring {
        if isDemo { return DemoDefaultLoginRecordStore() }
        return DefaultLoginRecordStore(defaults: defaults)
    }

    static let settingsDuplicateDetector = makeSettingsDuplicateDetector(isDemo: usesIsolatedServices())
    static let settingsLaunchControl: any LaunchAtLoginControlling = usesIsolatedServices() ? DemoLaunchAtLogin() : LaunchAtLogin()
}
