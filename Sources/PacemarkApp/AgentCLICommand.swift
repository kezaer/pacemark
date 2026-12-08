import Foundation
import PacemarkCore

enum AgentCLICommand {
    /// Takes the arguments after `pace`. Call before starting the app.
    static func run(arguments: [String]) async -> Int32 {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let output = await AgentCLIClient.run(
            arguments: arguments, runtimeFile: AgentAccessRuntimeFile(), clientVersion: version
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
