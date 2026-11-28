import Foundation
import PacemarkCore

/// `swift run Pacemark --replay-pace <scenario>` (P3/P4 R13.1): prints the pace coach's
/// decision timeline for one synthetic scenario. Never reads the user's history, posts a
/// notification or starts a provider CLI.
enum PaceReplayCommand {
    static let flag = "--replay-pace"

    static func run(scenario token: String?) {
        guard let token, let scenario = PaceReplayScenario(rawValue: token) else {
            let valid = PaceReplayScenario.allCases.map(\.rawValue).joined(separator: ", ")
            FileHandle.standardError.write(Data("Expected \(flag) <scenario>. Valid scenarios: \(valid)\n".utf8))
            exit(EXIT_FAILURE)
        }
        Task { @MainActor in
            let timeline = await PaceReplay.run(scenario)
            print(timeline.text)
            exit(EXIT_SUCCESS)
        }
        RunLoop.main.run()
    }
}
