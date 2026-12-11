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
        let state = GrokUsageProbeState.shared
        guard !Task.isCancelled else { return transient }
        return await CLIProcessThread.run {
            guard state.begin() else { return transient }
            defer { state.end() }
            guard let executable = cli.configuration.grokPath,
                  let workspace, prepareWorkspace(workspace) else { return setup }

            var environment = cli.commandEnvironment()
            environment["PWD"] = workspace.path
            guard !state.isStopping else { return transient }
            let localCLI = GrokCLIUsageSource(configuration: GrokACPUsageSource(
                grokPath: executable, workingDirectory: workspace.path,
                environmentOverrides: cli.configuration.environmentOverrides, timeout: cli.configuration.timeout
            ))
            // Do not pass interactive flags or commands to an unrelated "agent".
            guard let help = localCLI.run(executable, ["--help"], environment: environment),
                  help.exitCode == 0 else { return transient }
            guard supportsSessions(help.data, requireProbeFlags: true) else { return .methodUnavailable }

            let id = UUID()
            let session = GrokUsageProbeState.Session(executable: executable, grokHome: environment["GROK_HOME"])
            guard let record = state.register(id, session: session) else { return transient }
            return run(
                id: id,
                launch: { arguments in
                    guard !state.isStopping,
                          case .success(let terminal) = PTYChildProcess.spawn(
                            path: executable, arguments: [executable] + arguments,
                            environment: environment, workingDirectory: workspace.path,
                            shouldStop: { state.isStopping }
                          ) else { return nil }
                    return terminal
                },
                mayTrust: { isEmptyPrivateDirectory(workspace) },
                delete: { arguments in
                    let deleted = deleteSession(id, command: arguments, cli: localCLI, environment: environment)
                    state.finish(id, handle: record, deleted: deleted)
                    return deleted
                }
            )
        }
    }

    static func recoverPendingSessions() async {
        await CLIProcessThread.run {
            let state = GrokUsageProbeState.shared
            state.recover { id, session in
                guard let workspace, prepareWorkspace(workspace) else { return false }
                let cli = GrokCLIUsageSource(configuration: GrokACPUsageSource(
                    grokPath: session.executable, workingDirectory: workspace.path,
                    environmentOverrides: session.grokHome.map { ["GROK_HOME": $0] } ?? [:], timeout: 2
                ))
                var environment = cli.commandEnvironment()
                environment["PWD"] = workspace.path
                guard !state.isStopping,
                      let help = cli.run(session.executable, ["--help"], environment: environment),
                      help.exitCode == 0, supportsSessions(help.data, requireProbeFlags: false) else { return false }
                return deleteSession(
                    id, command: ["sessions", "delete", id.uuidString], cli: cli, environment: environment
                )
            }
        }
    }

    private static func supportsSessions(_ data: Data, requireProbeFlags: Bool) -> Bool {
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        let words = lines.map { $0.split(whereSeparator: \.isWhitespace) }
        guard words.contains(where: { $0.first == "sessions" }) else { return false }
        let flags = Set(words.joined())
        return !requireProbeFlags || (flags.contains("--session-id") && flags.contains("--no-memory"))
    }

    private static func deleteSession(
        _ id: UUID, command: [String], cli: GrokCLIUsageSource, environment: [String: String]
    ) -> Bool {
        guard let executable = cli.configuration.grokPath,
              let result = cli.run(executable, command, environment: environment, within: 1, watchError: true)
        else { return false }
        return result.exitCode == 0 || (!result.diagnosticTruncated
            && [result.data, result.diagnostic].contains { sessionIsMissing($0, id: id) })
    }

    static func sessionIsMissing(_ data: Data, id: UUID) -> Bool {
        let message = ANSI.strip(String(decoding: data, as: UTF8.self)).lowercased()
            .filter { !"\"'`".contains($0) }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let body = message.hasPrefix("error: ") ? String(message.dropFirst(7)) : message
        let uuid = id.uuidString.lowercased()
        return ["session not found", "session \(uuid) not found", "session not found: \(uuid)",
                "session does not exist", "session \(uuid) does not exist", "session does not exist: \(uuid)",
                "no session found with id: \(uuid)"].contains(body)
    }

    static func run(
        id: UUID = UUID(),
        launch: ([String]) -> (any PTYSession)?,
        mayTrust: () -> Bool,
        delete: ([String]) -> Bool
    ) -> GrokUsageSourceResult {
        defer {
            if !delete(["sessions", "delete", id.uuidString]) {
                logger.warning("Couldn’t remove the Grok usage probe session")
            }
        }
        guard let terminal = launch(["--session-id", id.uuidString, "--no-memory"]) else { return transient }
        defer { terminal.terminate() }

        let startup = ContinuousClock.now + .seconds(8)
        var screen = GrokTerminalScreen()
        guard let first = captureScreen(terminal, screen: &screen, until: startup, ready: {
            isTrustPrompt($0) || isReady($0)
        }) else { return screen.text == "" ? transient : setup }

        if isTrustPrompt(first) {
            guard mayTrust(), terminal.send("y"),
                  captureScreen(terminal, screen: &screen, until: startup, ready: isReady) != nil else { return setup }
        }

        guard terminal.send("/usage") else { return transient }
        guard captureScreen(terminal, screen: &screen, until: .now + .seconds(2), ready: {
            hasCompletion("usage", in: $0)
        }) != nil else { return format }
        guard terminal.send("\r") else { return transient }

        guard let panel = captureScreen(terminal, screen: &screen, until: .now + .seconds(6), ready: {
            isPanel($0) && GrokUsagePanelParser.parse($0, observedAt: Date()) != nil
        })
        else { return format }
        let reading = GrokUsagePanelParser.parse(panel, observedAt: Date())

        if terminal.send("\u{1B}"),
           captureScreen(terminal, screen: &screen, until: .now + .seconds(1.5), ready: isReady) != nil,
           terminal.send("/exit"),
           captureScreen(terminal, screen: &screen, until: .now + .seconds(1), ready: {
               hasCompletion("exit", in: $0)
           }) != nil,
           terminal.send("\r") {
            terminal.waitForExit(until: .now + .seconds(0.5))
        }
        return reading.map(GrokUsageSourceResult.panel) ?? format
    }

    private static func captureScreen(
        _ terminal: any PTYSession, screen: inout GrokTerminalScreen, until deadline: ContinuousClock.Instant,
        ready: (String) -> Bool
    ) -> String? {
        var bytes = 0
        var sawOutput = false
        while ContinuousClock.now < deadline {
            let rendered = sawOutput ? screen.text : nil
            let confirmed = rendered.flatMap { ready($0) ? $0 : nil }
            let settledDeadline = ContinuousClock.now + .seconds(0.45)
            let readDeadline = confirmed == nil ? deadline : min(deadline, settledDeadline)
            switch terminal.read(until: readDeadline) {
            case .quiet:
                return settledDeadline <= deadline ? confirmed : nil
            case .closed:
                return nil
            case .bytes(let chunk):
                bytes += chunk.count
                guard bytes <= 262_144 else { return nil }
                sawOutput = true
                screen.append(chunk)
            }
        }
        return nil
    }

    static func isReady(_ text: String) -> Bool {
        composer(in: text, input: "")
    }

    static func isTrustPrompt(_ text: String) -> Bool {
        let rows = rows(in: text).filter { !isChrome($0) }
        guard rows.count == 3 else { return false }
        return rows[0].wholeMatch(of: /Do\s+you\s+trust\s+the\s+contents\s+of\s+this\s+directory\?/) != nil
            && rows[1].wholeMatch(of: /(?:Yes,\s+proceed\s+y|y\s+Yes,\s+proceed)/) != nil
            && rows[2].wholeMatch(of: /(?:No,\s+quit\s+n|n\s+No,\s+quit)/) != nil
    }

    private static func hasCompletion(_ command: String, in text: String) -> Bool {
        let usage = /(?:❯\s*)?\/usage(?:\s+\[show\|manage\])?\s+(?:[-–]\s*)?(?i:(?:view|show|check|display)\s+(?:your\s+)?(?:credit\s+|plan\s+|current\s+|billing\s+)?usage|(?:manage|view)\s+billing)/
        let exit = /(?:❯\s*)?\/(?:exit|quit)\s+(?:[-–]\s*)?(?i:(?:exit|quit|close)\s+(?:the\s+)?(?:app|application|session|grok))/
        return composer(in: text, input: "/" + command) {
            command == "usage" ? $0.wholeMatch(of: usage) != nil : $0.wholeMatch(of: exit) != nil
        }
    }

    private static func composer(
        in text: String, input: String, completion: ((String) -> Bool)? = nil
    ) -> Bool {
        let boxedComposer = text.split(whereSeparator: \.isNewline).contains { row in
            row.wholeMatch(of: /\s*│\s*❯[^│]*│\s*/) != nil
        }
        guard boxedComposer else { return false }
        let rows = rows(in: text).filter { !isChrome($0) }
        let isInput: (String) -> Bool = { row in
            row.first == "❯" && row.dropFirst().trimmingCharacters(in: .whitespaces) == input
        }
        let shortcuts = /(?i:(?:Shift\+Tab\s*:\s*mode\s*[│|]\s*)?(?:Ctrl\+[x.]\s*[:·]?\s*shortcuts|shortcuts\s*[:·]?\s*Ctrl\+[x.]))/
        let hints = rows.filter { $0.wholeMatch(of: shortcuts) != nil }
        guard hints.count == 1, rows.filter(isInput).count == 1 else { return false }
        return if let completion {
            rows.count == 3 && rows.filter(completion).count == 1
        } else {
            rows.count == 2
        }
    }

    private static func isPanel(_ text: String) -> Bool {
        guard GrokUsagePanelParser.isOpen(text) else { return false }
        return rows(in: text).allSatisfy { row in
            isChrome(row) || GrokUsagePanelParser.isPanelRow(row)
        }
    }

    private static func rows(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { row in
            let stripped = row.trimmingCharacters(in: .whitespaces)
            let content = stripped.trimmingCharacters(in: CharacterSet(charactersIn: "│"))
                .trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : content
        }
    }

    private static func isChrome(_ row: String) -> Bool {
        row.wholeMatch(of: /[─│┌┐└┘├┤┬┴┼╭╮╰╯═╔╗╚╝║ ]+/) != nil
            || row.wholeMatch(of: /Grok Build [0-9]+(?:\.[0-9]+){1,3}/) != nil
            || row.wholeMatch(of: /╰─+\s*Grok [0-9]+(?:\.[0-9]+)*\s*─+╯/) != nil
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
