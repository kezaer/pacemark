import Foundation
import PacemarkCore

enum AgentCLICommand {
    static func isIsolated(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        AppComposition.usesIsolatedServices(arguments: arguments, environment: environment)
            || arguments.contains("--qa-display")
            || arguments.contains(LiveSmoke.flag)
            || bundleID?.hasPrefix("org.pacemark.qa.") == true
            || bundleID?.hasPrefix("org.pacemark.demo.") == true
    }

    /// Call before starting the app.
    static func run(command: AgentCLIClient.Command, arguments: [String]) async -> Int32 {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let output = await AgentCLIClient.run(
            command: command, arguments: arguments, runtimeFile: AgentAccessRuntimeFile(), clientVersion: version,
            isolated: isIsolated()
        )
        if let stdout = output.stdout {
            FileHandle.standardOutput.write(stdout)
        }
        if let stderr = output.stderr {
            FileHandle.standardError.write(Data((stderr + "\n").utf8))
        }
        return output.exitCode
    }
}
