import Foundation

public enum CodexHome: Sendable, Equatable {
    case local(URL)
    case attached(BorrowedHome)

    public static func resolve(
        for account: ProviderAccount,
        defaultHome: @autoclosure () -> URL? = CodexCLI.defaultHome(),
        ownedHome: (PacemarkOwnedHome) -> URL? = { AccountStorage.accountDirectoryURL(for: $0.account) }
    ) -> Self? {
        guard account.providerID == .codex else { return nil }
        if let borrowed = account.borrowedHome { return .attached(borrowed) }
        if account.isBuiltIn { return defaultHome().map(Self.local) }
        return PacemarkOwnedHome(account).flatMap(ownedHome).map(Self.local)
    }

    public var directory: URL {
        switch self {
        case .local(let directory): directory
        case .attached(let home): home.path.url
        }
    }

    var environment: [String: String] { [CodexCLI.homeVariable: directory.path] }

    public var borrowedHome: BorrowedHome? {
        if case .attached(let home) = self { return home }
        return nil
    }

    var signInFileStatus: Bool? {
        CodexCLI.codexSignInFileStatus(in: directory)
    }
}

/// The official Codex CLI handoff owned by Pacemark. Keeping the executable and
/// arguments here prevents provider copy, Terminal execution, and clipboard fallback
/// from drifting onto different login commands.
public enum CodexCLI {
    public static let executableName = "codex"
    public static let loginArguments = ["login"]
    public static let loginCommand = "codex login"
    static let homeVariable = "CODEX_HOME"
    public static var configuredHome: String? { ProcessInfo.processInfo.environment[homeVariable] }

    public static func resolveExecutable() -> String? {
        CLIExecutableResolver.resolve(
            named: executableName,
            fallbackPaths: [
                "/opt/homebrew/bin/codex",
                "/usr/local/bin/codex",
                "\(NSHomeDirectory())/.local/bin/codex",
                "/Applications/Codex.app/Contents/Resources/codex",
            ]
        )
    }

    public static func defaultHome(
        userHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        configuredHome: String? = CodexCLI.configuredHome
    ) -> URL {
        if let configuredHome, configuredHome.hasPrefix("/") {
            return URL(fileURLWithPath: configuredHome, isDirectory: true).standardizedFileURL
        }
        return userHome.appendingPathComponent(".codex", isDirectory: true)
    }

    static func authFile(in home: URL) -> URL {
        home.appendingPathComponent("auth.json")
    }

    static func configFile(in home: URL) -> URL {
        home.appendingPathComponent("config.toml")
    }

    static func hasAuthFile(in directory: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: authFile(in: directory).path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    /// True when the login file exists, false for confirmed absence, and nil when
    /// file metadata cannot establish sign-in (including Keychain-backed homes).
    static func codexSignInFileStatus(in directory: URL) -> Bool? {
        if hasAuthFile(in: directory) { return true }
        // A configured home may use the Keychain. Leave its status to the CLI.
        return FileManager.default.fileExists(atPath: configFile(in: directory).path)
            ? nil : false
    }

    /// The manual login command for an account. The caller can pin the CLI to the
    /// account’s folder via `CODEX_HOME`.
    public static func accountLoginCommand(
        codexHome: String?,
        mode: SetupHandoffMode = .standard,
        executablePath: String? = nil
    ) -> String {
        let home = codexHome.map { "\(homeVariable)=\(shellQuoted($0)) " } ?? "env -u \(homeVariable) "
        let args = loginArguments(for: mode)
        let executable = executablePath.map(shellQuoted) ?? executableName
        return "\(home)\(executable) \(args.joined(separator: " "))"
    }

    /// Static, redaction-safe Terminal content. The only runtime values are an absolute
    /// executable path and the selected account home, each quoted as one shell token.
    public static func loginScript(
        executablePath: String?,
        codexHome: String? = nil,
        mode: SetupHandoffMode = .standard,
        completionMarker: SetupCompletionMarker? = nil
    ) -> String {
        let accountExport = codexHome.map { "export \(homeVariable)=\(shellQuoted($0))\n" } ?? "unset \(homeVariable)\n"
        let accountNote = codexHome == nil ? "" : """
        echo "Sign in with the ChatGPT account for this Codex folder."
        echo
        """
        let flowTitle = mode == .deviceCode
            ? "Pacemark is opening the official Codex device-code sign-in flow."
            : "Pacemark is opening the official Codex sign-in flow."
        let flowInstruction = mode == .deviceCode
            ? "Follow the device-code instructions in this window, then return to Pacemark."
            : "Complete sign-in in the browser, then return to Pacemark."
        let introduction = """
        #!/bin/zsh
        clear
        export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
        \(accountExport)echo "\(flowTitle)"
        echo "\(flowInstruction)"
        echo "Pacemark never receives your password or sign-in details."
        echo
        \(accountNote)
        """

        guard let executablePath else {
            return introduction + "\n" + """
            echo "Codex CLI was not found. Install or update Codex, then run: \(loginCommand)"
            echo
            echo "Press any key to close this window."
            read -k 1
            exit 127
            """
        }

        let executable = shellQuoted(executablePath)
        let args = loginArguments(for: mode)
        let invocation = "\(executable) \(args.joined(separator: " "))"
        let launch = completionMarker.map {
            SetupCompletionCommand.wrap(invocation, marker: $0, mode: mode)
        } ?? "exec \(invocation)"
        return introduction + "\n" + """
        if [[ ! -x \(executable) ]]; then
          echo "The Codex CLI moved or is no longer executable. Reopen Pacemark and try again."
          echo
          echo "Press any key to close this window."
          read -k 1
          exit 127
        fi
        \(launch)
        """
    }

    private static func loginArguments(for mode: SetupHandoffMode) -> [String] {
        loginArguments + (mode == .deviceCode ? ["--device-auth"] : [])
    }

    private static func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

public enum CodexConnectionAction: Sendable, Equatable {
    case connect
    case reconnect
    case showPrivacyGuidance
    case resolveStorage
}

public extension UsageSnapshot {
    /// Only typed Codex credential failures enter guided setup. Network, decoding,
    /// scope, pending, live, and other-provider states retain their normal UI.
    var codexConnectionAction: CodexConnectionAction? {
        guard providerID == .codex, case .stale(let reason) = freshness else { return nil }
        switch reason {
        case .notLoggedIn:
            return .connect
        case .needsReauth:
            return .reconnect
        case .providerSetup(let outcome):
            switch outcome {
            case .codexAuthAbsent: return .connect
            case .codexUnsafePermissions, .codexMalformedAuth, .codexRejectedAuth,
                 .codexCallbackIncomplete: return .reconnect
            case .codexPermissionDenied: return .showPrivacyGuidance
            case .codexStorageMismatch: return .resolveStorage
            default: return nil
            }
        case .transient, .scopeDenied, .decode:
            return nil
        }
    }
}
