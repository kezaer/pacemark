import Darwin
import Foundation

/// The owner of a nonblocking pseudo-terminal and its registered CLI process group.
struct PTYChildProcess: PTYSession {
    enum Launch {
        case success(PTYChildProcess)
        case failedToLaunch(Int32)
        case failedToConfigure
    }

    let master: Int32
    private let pid: pid_t
    private let shouldStop: @Sendable () -> Bool

    static func spawn(
        path: String, arguments: [String], environment: [String: String], workingDirectory: String,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) -> Launch {
        var master: Int32 = -1
        var slave: Int32 = -1
        var size = winsize(ws_row: GrokTerminalScreen.rows, ws_col: GrokTerminalScreen.columns, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { return .failedToLaunch(EIO) }
        defer { close(slave) }

        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        if #available(macOS 26.0, *) {
            posix_spawn_file_actions_addchdir(&actions, workingDirectory)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
        }
        for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            posix_spawn_file_actions_adddup2(&actions, slave, fd)
        }
        posix_spawn_file_actions_addclose(&actions, master)

        var attributes = posix_spawnattr_t(bitPattern: 0)
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var termEnvironment = environment
        termEnvironment["TERM"] = "xterm-256color"
        termEnvironment["COLUMNS"] = String(size.ws_col)
        termEnvironment["LINES"] = String(size.ws_row)
        let argv = arguments.map { strdup($0) } + [nil]
        let env = termEnvironment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            env.forEach { free($0) }
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }

        var pid: pid_t = 0
        let status = CLIProcessGroups.shared.spawn({ pid in
            posix_spawn(&pid, path, &actions, &attributes, argv, env)
        }, pid: &pid)
        guard status == 0 else { close(master); return .failedToLaunch(status) }

        let terminal = PTYChildProcess(master: master, pid: pid, shouldStop: shouldStop)
        guard fcntl(master, F_SETFL, O_NONBLOCK) != -1 else {
            terminal.terminate()
            return .failedToConfigure
        }
        return .success(terminal)
    }

    func read(until deadline: ContinuousClock.Instant) -> PTYRead {
        var descriptor = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        while ContinuousClock.now < deadline {
            if shouldStop() { return .closed }
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let milliseconds = remaining.seconds * 1_000 + remaining.attoseconds / 1_000_000_000_000_000
            let ready = poll(&descriptor, 1, Int32(min(100, max(1, milliseconds))))
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return .closed }

            var chunk = [UInt8](repeating: 0, count: 8192)
            let count = Darwin.read(master, &chunk, chunk.count)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { return .closed }
            return .bytes(Data(chunk.prefix(count)))
        }
        return .quiet
    }

    func send(_ text: String) -> Bool {
        guard !shouldStop() else { return false }
        return text.withCString { bytes in
            let length = strlen(bytes)
            return write(master, bytes, length) == length
        }
    }

    func waitForExit(until deadline: ContinuousClock.Instant) {
        // Continue consuming output while the CLI exits so the kernel cannot block it
        // on a full PTY buffer before it has flushed the session to disk.
        while !CLIProcessGroups.hasExited(pid), case .bytes = read(until: deadline) {}
    }

    func terminate() {
        close(master)
        CLIProcessGroups.shared.terminate(pid)
    }
}

enum PTYRead {
    case bytes(Data)
    case quiet
    case closed
}

protocol PTYSession {
    func read(until deadline: ContinuousClock.Instant) -> PTYRead
    func send(_ text: String) -> Bool
    func waitForExit(until deadline: ContinuousClock.Instant)
    func terminate()
}
