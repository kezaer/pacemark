import Darwin
import Foundation
import OSLog

struct GrokUsageCLIProbe {
    static var workspace: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Pacemark/GrokUsageProbe", isDirectory: true)
    }

    private static let logger = Logger(subsystem: "com.kezaer.pacemark", category: "GrokUsage")
    private static let transient = GrokUsageSourceResult.failure(.providerSetup(.grokTransientCapture))
    private static let setup = GrokUsageSourceResult.failure(.providerSetup(.grokUsageSetupRequired))
    private static let format = GrokUsageSourceResult.failure(.providerSetup(.grokUsageFormatChanged))

    static func capture(using cli: GrokCLIUsageSource) async -> GrokUsageSourceResult {
        await CLIProcessThread.run {
            guard let executable = cli.configuration.grokPath,
                  let workspace, prepareWorkspace(workspace) else { return setup }

            var environment = cli.commandEnvironment()
            environment["PWD"] = workspace.path
            let localCLI = GrokCLIUsageSource(configuration: GrokACPUsageSource(
                grokPath: executable, workingDirectory: workspace.path,
                environmentOverrides: cli.configuration.environmentOverrides, timeout: cli.configuration.timeout
            ))
            // Check the installed client before passing any interactive flags or cleanup
            // commands. A different executable named "agent" must never start this probe.
            guard let help = localCLI.run(executable, ["--help"], environment: environment),
                  help.exitCode == 0 else { return transient }
            let helpLines = String(decoding: help.data, as: UTF8.self).split(whereSeparator: \.isNewline)
            let firstWords = Set(helpLines.compactMap { $0.split(whereSeparator: \.isWhitespace).first })
            let flags = Set(helpLines.flatMap { $0.split(whereSeparator: \.isWhitespace) })
            guard flags.contains("--session-id"), flags.contains("--no-memory"),
                  firstWords.contains("sessions") else { return .methodUnavailable }

            return run(
                launch: { arguments in
                    guard case .success(let terminal) = PTYChildProcess.spawn(
                        path: executable, arguments: [executable] + arguments,
                        environment: environment, workingDirectory: workspace.path
                    ) else { return nil }
                    return terminal
                },
                mayTrust: { isEmptyPrivateDirectory(workspace) },
                delete: { arguments in
                    guard let cleanup = StdioChildProcess.spawn(
                        path: executable, arguments: [executable] + arguments,
                        environment: environment, workingDirectory: workspace.path,
                        stdin: .nullDevice, stdout: .discard
                    ) else { return false }
                    defer { cleanup.terminate() }
                    return cleanup.exitCode(within: 5) == 0
                }
            )
        }
    }

    static func run(
        launch: ([String]) -> (any PTYSession)?,
        mayTrust: () -> Bool,
        delete: ([String]) -> Bool
    ) -> GrokUsageSourceResult {
        let id = UUID().uuidString
        defer {
            if !delete(["sessions", "delete", id]) {
                logger.warning("Couldn’t remove the Grok usage probe session")
            }
        }
        guard let terminal = launch(["--session-id", id, "--no-memory"]) else { return transient }
        defer { terminal.terminate() }

        let startup = ContinuousClock.now + .seconds(8)
        var screen = captureScreen(terminal, until: startup) { isTrustPrompt($0) || isReady($0) || isBlocking($0) }
        if isTrustPrompt(screen), !isBlocking(screen) {
            guard mayTrust(), terminal.send("y") else { return setup }
            screen = captureScreen(terminal, until: startup) { isReady($0) || isBlocking($0) }
        }
        guard isReady(screen) else { return screen.isEmpty ? transient : setup }

        guard terminal.send("/usage") else { return transient }
        let completion = captureScreen(terminal, until: .now + .seconds(2)) {
            hasCompletion("usage", in: $0) || isBlocking($0)
        }
        guard !isBlocking(completion) else { return setup }
        // The text in the composer alone proves only that the PTY echoed our bytes.
        // Send Enter only after the CLI has offered the built-in command.
        guard hasCompletion("usage", in: completion) else { return format }
        guard terminal.send("\r") else { return transient }

        let panel = captureScreen(terminal, until: .now + .seconds(6)) {
            isBlocking($0) || GrokUsagePanelParser.parse($0, observedAt: Date())?.window.resetSchedule.deadline != nil
        }
        guard !isBlocking(panel) else { return setup }
        guard GrokUsagePanelParser.isOpen(panel) else { return format }
        let reading = GrokUsagePanelParser.parse(panel, observedAt: Date())

        if terminal.send("\u{1B}") {
            let closed = captureScreen(terminal, until: .now + .seconds(1.5)) { isReady($0) || isBlocking($0) }
            if isReady(closed), terminal.send("/exit") {
                let exit = captureScreen(terminal, until: .now + .seconds(1)) {
                    hasCompletion("exit", in: $0) || isBlocking($0)
                }
                if !isBlocking(exit), hasCompletion("exit", in: exit), terminal.send("\r") {
                    terminal.waitForExit(until: .now + .seconds(0.5))
                }
            }
        }
        return reading.map(GrokUsageSourceResult.panel) ?? format
    }

    private static func captureScreen(
        _ terminal: any PTYSession, until deadline: ContinuousClock.Instant,
        ready: (String) -> Bool
    ) -> String {
        var buffer = Data()
        var text = ""
        let clearScreen = Data("\u{1B}[2J".utf8)
        let maximumBytes = 262_144
        while ContinuousClock.now < deadline {
            let settledDeadline = ContinuousClock.now + .seconds(0.45)
            let readDeadline = ready(text) ? min(deadline, settledDeadline) : deadline
            switch terminal.read(until: readDeadline) {
            case .quiet:
                return text
            case .closed:
                return text
            case .bytes(let chunk):
                guard chunk.count <= maximumBytes - buffer.count else { return "" }
                buffer.append(chunk)
                if let cleared = buffer.range(of: clearScreen, options: .backwards) {
                    buffer.removeSubrange(..<cleared.upperBound)
                }
                text = ANSI.strip(String(decoding: buffer, as: UTF8.self))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    static func isReady(_ text: String) -> Bool {
        let shortcutHint = /(?:Ctrl\+[x.]\s*[:·]?\s*shortcuts|shortcuts\s*[:·]?\s*Ctrl\+[x.])/.ignoresCase()
        return !isBlocking(text) && !isTrustPrompt(text) && !GrokUsagePanelParser.isOpen(text)
            && text.contains(/│\s*❯\s*│/)
            && text.contains(shortcutHint)
    }

    static func isTrustPrompt(_ text: String) -> Bool {
        text.contains(/Do\s+you\s+trust\s+the\s+contents\s+of\s+this\s+directory\?/)
            && text.contains(/(?:Yes,\s+proceed\s+y\b|\by\s+Yes,\s+proceed)/)
            && text.contains(/(?:No,\s+quit\s+n\b|\bn\s+No,\s+quit)/)
    }

    private static func isBlocking(_ text: String) -> Bool {
        text.contains(/(?i:(?:sign|log)\s+in\s+(?:to\s+(?:continue|grok)|required)|not\s+logged\s+in|press\s+any\s+key\s+to\s+log\s+in|update\s+(?:required|now\?)|welcome\s+to\s+grok.{0,40}choose|resume\s+session\s*[│|]\s*quit|paste\s+or\s+type\s+your\s+api\s+key)/)
    }

    private static func hasCompletion(_ command: String, in text: String) -> Bool {
        // The command description distinguishes a palette row from the typed input.
        switch command {
        case "usage":
            text.contains(/\/usage(?:\s+\[show\|manage\])?\s+(?:[-–]\s*)?(?i:(?:view|show|check|display)\s+(?:your\s+)?(?:credit\s+|plan\s+|current\s+|billing\s+)?usage|(?:manage|view)\s+billing)\b/)
        case "exit":
            text.contains(/\/(?:exit|quit)\s+(?:[-–]\s*)?(?i:(?:exit|quit|close)\s+(?:the\s+)?(?:app|application|session|grok))\b/)
        default:
            false
        }
    }

    private static func prepareWorkspace(_ workspace: URL) -> Bool {
        // Reject redirected parents before creating anything. Never chmod an existing
        // directory or trust a directory that contains anything.
        guard workspace.resolvingSymlinksInPath().path == workspace.standardizedFileURL.path else { return false }
        do {
            try FileManager.default.createDirectory(
                at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch { return false }
        return isEmptyPrivateDirectory(workspace)
    }

    private static func isEmptyPrivateDirectory(_ workspace: URL) -> Bool {
        var info = stat()
        return workspace.resolvingSymlinksInPath().path == workspace.standardizedFileURL.path
            && lstat(workspace.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
            && (try? FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty) == true
    }
}
