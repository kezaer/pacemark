import Foundation
import Darwin

public enum CursorAuthStatus: Sendable, Equatable {
    case loggedIn
    case loggedOut
    case unsupported
    case transient
}

/// Drives the official Cursor Agent TUI only far enough to open `/usage`. The command
/// is a free status surface: no prompt is submitted and no model request is made.
public struct CursorUsageCLIProbe: CursorUsageSource {
    public let cursorPath: String?
    public let workingDirectory: String
    public let bootTimeout: TimeInterval
    public let panelTimeout: TimeInterval
    private let cursorPathResolver: @Sendable () -> String?
    private let timing: CaptureTiming

    struct CaptureTiming: Sendable {
        var auth: TimeInterval = 5
        var bootSettle: TimeInterval = 1.5
        var autocomplete: TimeInterval = 3
    }

    public init(
        cursorPath: String? = CursorUsageCLIProbe.resolveCursorPath(),
        workingDirectory: String = CursorUsageCLIProbe.defaultWorkspace.path,
        bootTimeout: TimeInterval = 20,
        panelTimeout: TimeInterval = 20
    ) {
        self.cursorPath = cursorPath
        self.workingDirectory = workingDirectory
        self.bootTimeout = bootTimeout
        self.panelTimeout = panelTimeout
        self.cursorPathResolver = { CursorUsageCLIProbe.resolveCursorPath() }
        self.timing = CaptureTiming()
    }

    init(
        cursorPathResolver: @escaping @Sendable () -> String?,
        workingDirectory: String = CursorUsageCLIProbe.defaultWorkspace.path,
        bootTimeout: TimeInterval = 20,
        panelTimeout: TimeInterval = 20,
        timing: CaptureTiming = CaptureTiming()
    ) {
        self.cursorPath = nil
        self.workingDirectory = workingDirectory
        self.bootTimeout = bootTimeout
        self.panelTimeout = panelTimeout
        self.cursorPathResolver = cursorPathResolver
        self.timing = timing
    }

    public func capturePanel() async -> CursorPanelResult {
        let resolvedPath = cursorPath ?? cursorPathResolver()
        guard let cursorPath = resolvedPath,
              FileManager.default.isExecutableFile(atPath: cursorPath) else {
            return .cliNotFound
        }
        do {
            try FileManager.default.createDirectory(
                atPath: workingDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: workingDirectory
            )
        } catch {
            return .transientCapture
        }

        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                switch Self.runAuthStatus(cursorPath: cursorPath, timeout: timing.auth) {
                case .loggedOut:
                    continuation.resume(returning: .loginRequired)
                case .unsupported:
                    continuation.resume(returning: .unknownUI)
                case .transient:
                    continuation.resume(returning: .transientCapture)
                case .loggedIn:
                    continuation.resume(returning: Self.runBlocking(
                        cursorPath: cursorPath,
                        workingDirectory: workingDirectory,
                        boot: bootTimeout,
                        panel: panelTimeout,
                        timing: timing
                    ))
                }
            }
        }
    }

    public static var defaultWorkspace: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Pacemark/CursorProbe", isDirectory: true)
    }

    public static func resolveCursorPath() -> String? {
        CLIExecutableResolver.resolve(
            named: "cursor-agent",
            fallbackPaths: fallbackPaths
        )
    }

    static var fallbackPaths: [String] {
        [
            "\(NSHomeDirectory())/.local/bin/cursor-agent",
            "/opt/homebrew/bin/cursor-agent",
            "/usr/local/bin/cursor-agent",
        ]
    }

    static func classifyAuthStatus(_ data: Data) -> CursorAuthStatus {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let authenticated = object["isAuthenticated"] as? Bool
        else { return .unsupported }
        return authenticated ? .loggedIn : .loggedOut
    }

    private static func runAuthStatus(cursorPath: String, timeout: TimeInterval) -> CursorAuthStatus {
        guard let data = captureStatusJSON(
            cursorPath: cursorPath,
            timeout: timeout,
            isSufficient: { classifyAuthStatus($0) != .unsupported }
        ) else { return .transient }
        return classifyAuthStatus(data)
    }

    /// Runs the official `cursor-agent status --format json` — a free, read-only status
    /// command that makes no model request and mutates no auth state — and returns its
    /// stdout, or nil when the process can't start, the deadline passes, or stdout can't
    /// be read. Shared by the auth gate and `CursorStatusEmailProbe` so there is exactly
    /// one spawn / hard-deadline / process-group-kill path for this command.
    /// `isSufficient` lets a caller stop as soon as the bytes so far answer its question.
    static func captureStatusJSON(
        cursorPath: String,
        timeout: TimeInterval,
        isSufficient: (Data) -> Bool = { _ in false }
    ) -> Data? {
        let cwd = FileManager.default.currentDirectoryPath
        guard let process = StdioChildProcess.spawn(
            path: cursorPath, arguments: [cursorPath, "status", "--format", "json"],
            environment: environment(workingDirectory: cwd), workingDirectory: cwd, stdin: .nullDevice
        ) else { return nil }
        defer { process.terminate() }

        let deadline = Date().addingTimeInterval(timeout)
        var data = Data()
        while Date() < deadline {
            guard process.readOutput(into: &data, deadline: deadline) else { return data }
            if isSufficient(data) { return data }
        }
        return nil
    }

    private static func runBlocking(
        cursorPath: String,
        workingDirectory: String,
        boot: TimeInterval,
        panel: TimeInterval,
        timing: CaptureTiming
    ) -> CursorPanelResult {
        var master: Int32 = -1
        var slave: Int32 = -1
        var window = winsize(ws_row: 45, ws_col: 140, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &window) == 0 else { return .transientCapture }

        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        if #available(macOS 26.0, *) {
            posix_spawn_file_actions_addchdir(&actions, workingDirectory)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
        }
        posix_spawn_file_actions_adddup2(&actions, slave, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, slave, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, slave, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, master)

        var attributes = posix_spawnattr_t(bitPattern: 0)
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        // `--trust` covers only Pacemark's own empty, owner-only workspace, so it
        // approves nothing the user owns. Cursor Agent 2026.09.15 honours it in
        // interactive mode and persists trust for the path (verified 2026-09-18); older
        // builds ignore it, and for those the trust classifier below hands the decision
        // to the user instead of typing into the menu.
        let arguments = [cursorPath, "--mode", "ask", "--trust", "--workspace", workingDirectory]
        var env = environment(workingDirectory: workingDirectory)
        env["TERM"] = "xterm-256color"
        env["COLUMNS"] = "140"
        env["LINES"] = "45"
        let cArguments = arguments.map { strdup($0) } + [nil]
        let cEnvironment = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArguments.forEach { free($0) }
            cEnvironment.forEach { free($0) }
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }

        var pid: pid_t = 0
        let spawnStatus = CLIProcessGroups.shared.spawn({ pid in
            posix_spawn(&pid, cursorPath, &actions, &attributes, cArguments, cEnvironment)
        }, pid: &pid)
        close(slave)
        guard spawnStatus == 0 else { close(master); return .transientCapture }

        defer {
            close(master)
            CLIProcessGroups.shared.terminate(pid)
        }
        guard fcntl(master, F_SETFL, O_NONBLOCK) != -1 else { return .transientCapture }

        var buffer = Data()
        // Ink asks the terminal for its background color before its first paint. A raw
        // openpty has no emulator to answer OSC 11, so respond with a neutral dark
        // terminal value; otherwise older builds wait forever and the probe sees only the
        // query escape sequence. Answer only once the query is actually in the output:
        // the signed-out screen ("Press any key to log in...") sends no query and treats
        // any stdin byte as a keypress, so the old unconditional reply opened a browser
        // login on every poll while `status` still reported signed in (2026-09-30).
        let bootDeadline = Date().addingTimeInterval(boot)
        _ = drainUntil(
            master: master,
            maxSeconds: boot,
            into: &buffer,
            condition: isBootScreen,
            rawCondition: containsBackgroundColorQuery
        )
        if !isBootScreen(ANSI.strip(String(decoding: buffer, as: UTF8.self))),
           containsBackgroundColorQuery(buffer) {
            writeText("\u{1B}]11;rgb:0000/0000/0000\u{07}", to: master)
            _ = drainUntil(
                master: master,
                maxSeconds: max(0, bootDeadline.timeIntervalSinceNow),
                into: &buffer,
                condition: isBootScreen
            )
        }
        let bootText = ANSI.strip(String(decoding: buffer, as: UTF8.self))
        if isLoginPrompt(bootText) {
            return .loginRequired
        }
        if isWorkspaceTrustPrompt(bootText) {
            return .workspaceTrustRequired
        }
        if isMCPApprovalPrompt(bootText) {
            return .mcpApprovalRequired
        }
        guard isReadyPrompt(bootText)
        else {
            return bootText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .transientCapture : .unknownUI
        }

        // Cursor can paint the trust or MCP gate a beat after the banner and input
        // placeholder, so a match on the first ready frame is not proof the screen is
        // still the prompt. Keep reading for the settle window instead of sleeping
        // through it, then classify again before the first keystroke: `/usage` contains
        // the trust menu's `[a]` key, so typing it into a late gate would approve the
        // workspace on the user's behalf (R2).
        drain(master: master, maxSeconds: timing.bootSettle, quiet: timing.bootSettle, into: &buffer)
        let settledText = ANSI.strip(String(decoding: buffer, as: UTF8.self))
        if isLoginPrompt(settledText) {
            return .loginRequired
        }
        if isWorkspaceTrustPrompt(settledText) {
            return .workspaceTrustRequired
        }
        if isMCPApprovalPrompt(settledText) {
            return .mcpApprovalRequired
        }
        writeText("/usage", to: master)
        var autocompleteBuffer = Data()
        _ = drainUntil(
            master: master,
            maxSeconds: timing.autocomplete,
            into: &autocompleteBuffer,
            condition: isUsageAutocompleteSelected
        )
        let autocompleteText = ANSI.strip(String(decoding: autocompleteBuffer, as: UTF8.self))
        guard isUsageAutocompleteSelected(autocompleteText) else {
            return .unknownUI
        }
        // `/usage` is registered by Cursor as autoExecuteOnAccept. One Enter invokes
        // that positively selected status command; if this behavior changes, the panel
        // check below fails closed rather than sending a second Enter as a model prompt.
        writeText("\u{1B}[13u", to: master)
        var panelBuffer = Data()
        let panelAppeared = drainUntil(
            master: master,
            maxSeconds: panel,
            into: &panelBuffer,
            condition: isUsagePanel
        )
        // Once the panel markers appear, collect the remainder of the same paint so the
        // parser sees complete values rather than the first partial render that matched.
        if panelAppeared {
            drain(master: master, maxSeconds: 2, quiet: 0.4, into: &panelBuffer)
        }

        let captured = ANSI.strip(String(decoding: panelBuffer, as: UTF8.self))
        guard isUsagePanel(captured) else { return .transientCapture }
        return .panel(captured)
    }

    /// Positive allowlist for the normal Cursor Agent input surface. Product banners
    /// also appear on onboarding and update screens, so they never authorize typing by
    /// themselves.
    static func isReadyPrompt(_ strippedText: String) -> Bool {
        guard !isWorkspaceTrustPrompt(strippedText),
              !isMCPApprovalPrompt(strippedText),
              !isLoginPrompt(strippedText)
        else { return false }
        return strippedText.localizedCaseInsensitiveContains("Cursor Agent")
            && (strippedText.localizedCaseInsensitiveContains("Ask (shift+tab to cycle)")
                || strippedText.localizedCaseInsensitiveContains("Plan, search, build anything"))
    }

    static func isWorkspaceTrustPrompt(_ strippedText: String) -> Bool {
        strippedText.localizedCaseInsensitiveContains("Workspace Trust Required")
            && strippedText.localizedCaseInsensitiveContains("Trust this workspace")
    }

    static func isMCPApprovalPrompt(_ strippedText: String) -> Bool {
        strippedText.localizedCaseInsensitiveContains("MCP Server Approval Required")
    }

    /// Cursor Agent 2026.09.28's signed-out screen. Every key except Ctrl-C/Ctrl-Z starts
    /// the browser login, so this screen must never receive a byte; sign-in stays the
    /// official `cursor-agent login` handoff.
    static func isLoginPrompt(_ strippedText: String) -> Bool {
        strippedText.localizedCaseInsensitiveContains("Press any key to log in")
    }

    /// Any screen the boot drain can stop on: one that proves typing is safe, or one
    /// that must be handed to the user untouched.
    static func isBootScreen(_ strippedText: String) -> Bool {
        isReadyPrompt(strippedText)
            || isWorkspaceTrustPrompt(strippedText)
            || isMCPApprovalPrompt(strippedText)
            || isLoginPrompt(strippedText)
    }

    /// Ink's OSC 11 background-color query. ANSI stripping removes it, so this reads the
    /// raw bytes.
    static func containsBackgroundColorQuery(_ raw: Data) -> Bool {
        raw.range(of: Data("\u{1B}]11;?".utf8)) != nil
    }

    /// Cursor paints an arrow beside the active slash-command completion. Requiring the
    /// arrow-selected `/usage` row ensures the only Enter we send cannot submit arbitrary
    /// text when the command is absent or renamed. The live TUI pads the arrow-to-command
    /// gap with a variable number of spaces (e.g. `→  /usage`), so match one-or-more
    /// spaces rather than a single literal one; the trailing boundary keeps `/usage` a
    /// whole token so `/usages`-style commands can never satisfy the gate.
    static func isUsageAutocompleteSelected(_ strippedText: String) -> Bool {
        strippedText.contains(/→\s+\/usage(?:\s|$)/)
    }

    static func isUsagePanel(_ strippedText: String) -> Bool {
        let lines = strippedText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains(where: { CursorUsageParser.parseHeader($0) != nil }) else { return false }
        return lines.contains { line in
            line.firstMatch(
                of: /^(?:Included|Auto|API)\s+\d+(?:\.\d+)?%\s+used\b/.ignoresCase()
            ) != nil
        }
    }

    private static func environment(workingDirectory: String) -> [String: String] {
        var result = ProcessInfo.processInfo.environment
        // Subscription usage is tied to the official browser login. Do not let a
        // Terminal-only API key or custom endpoint silently select a different account.
        result.removeValue(forKey: "CURSOR_API_KEY")
        result.removeValue(forKey: "CURSOR_API_ENDPOINT")
        result["PATH"] = CLIExecutableResolver.resolveLoginPath(
            fallback: "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        )
        result["LANG"] = result["LANG"] ?? "en_US.UTF-8"
        result["PWD"] = workingDirectory
        return result
    }

    private static func writeText(_ text: String, to fd: Int32) {
        _ = text.withCString { write(fd, $0, strlen($0)) }
    }

    private static func drain(
        master: Int32,
        maxSeconds: TimeInterval,
        quiet: TimeInterval,
        into buffer: inout Data
    ) {
        let deadline = Date().addingTimeInterval(maxSeconds)
        var lastData = Date()
        var descriptor = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while Date() < deadline {
            let ready = poll(&descriptor, 1, 200)
            if ready > 0, descriptor.revents & Int16(POLLIN) != 0 {
                let count = read(master, &chunk, chunk.count)
                if count > 0 {
                    buffer.append(contentsOf: chunk.prefix(count))
                    lastData = Date()
                } else {
                    break
                }
            } else if Date().timeIntervalSince(lastData) > quiet {
                break
            }
        }
    }

    private static func drainUntil(
        master: Int32,
        maxSeconds: TimeInterval,
        into buffer: inout Data,
        condition: (String) -> Bool,
        rawCondition: (Data) -> Bool = { _ in false }
    ) -> Bool {
        let deadline = Date().addingTimeInterval(maxSeconds)
        var descriptor = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while Date() < deadline {
            let ready = poll(&descriptor, 1, 200)
            if ready > 0, descriptor.revents & Int16(POLLIN) != 0 {
                let count = read(master, &chunk, chunk.count)
                guard count > 0 else { return false }
                buffer.append(contentsOf: chunk.prefix(count))
                if rawCondition(buffer)
                    || condition(ANSI.strip(String(decoding: buffer, as: UTF8.self))) {
                    return true
                }
            }
        }
        return false
    }
}
