#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import PacemarkCore

@main
enum Entry {
    static let dumpFailuresFlag = "--dump-failures"

    static func main() {
        if LiveSmoke.requested {
            guard LiveSmoke.directory != nil else {
                FileHandle.standardError.write(Data("Live smoke needs its isolated bundle and runner directory.\n".utf8))
                exit(EX_USAGE)
            }
            PacemarkApp.main()
            return
        }
        switch DemoCallouts.request(arguments: CommandLine.arguments, bundle: Bundle.main) {
        case .none:
            break
        case .enabled:
            // Use the regular menu-bar scene. In particular, no probe or QA window can
            // take over this launch even if its flag is also present.
            PacemarkApp.main()
            return
        case .refused:
            FileHandle.standardError.write(Data("Open the app bundle with --demo <scenario> --demo-callouts.\n".utf8))
            exit(EX_USAGE)
        }
        if CommandLine.arguments.contains(dumpFailuresFlag) {
            MainActor.assumeIsolated {
                failureDiagnosticLines(arguments: CommandLine.arguments).forEach { print($0) }
            }
            return
        }
        if CommandLine.arguments.contains("--qa-display") {
            MainActor.assumeIsolated { QALaunch.run() }
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--dry-run-warm-up") {
            guard let name = CommandLine.arguments.dropFirst(index + 1).first else { exit(EXIT_FAILURE) }
            Task {
                let sender = WarmUpCLISender(claudeLocator: AppComposition.claudeExecutableLocator,
                                             antigravity: AppComposition.antigravityUsageSource as? AntigravityCLIUsageSource)
                guard let lines = await sender.diagnostic(for: ProviderID(name)) else {
                    print("Warm-up executable unavailable")
                    exit(EXIT_FAILURE)
                }
                lines.forEach { print($0) }
                exit(EXIT_SUCCESS)
            }
            RunLoop.main.run()
            return
        }
        if let capture = AppComposition.capturedDemoResult {
            if case .failure(let error) = capture {
                MainActor.assumeIsolated { DevCaptureCommand.showLoadFailure(error) }
                exit(EXIT_FAILURE)
            }
            PacemarkApp.main()
            return
        }
        if CommandLine.arguments.contains(DevCaptureCommand.flag), !DemoFixture.isEnabled {
            DevCaptureCommand.run()
        }
        if CommandLine.arguments.contains("--probe-claude") {
            runClaudeProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-codex") {
            runCodexProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-grok") {
            runGrokProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-cursor") {
            runCursorProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-copilot") {
            runCopilotProbe()
            return
        }
        if CommandLine.arguments.contains(OpenCodeLaunchArguments.probeFlag) {
            runOpenCodeProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-antigravity") {
            runAntigravityProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-spend") {
            runSpendProbe()
            return
        }
        if CommandLine.arguments.contains("--dump-session-reliability") {
            MainActor.assumeIsolated {
                print("bundle id: \(Bundle.main.bundleIdentifier ?? "none — unbundled diagnostics are not the installed app's state")")
                SessionReliabilityRecord(defaults: AppComposition.launchDefaults)
                    .diagnosticLines().forEach { print($0) }
            }
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: PaceReplayCommand.flag) {
            // P3/P4 R13.1: synthetic scenarios only, through an in-memory store with no
            // notification coordinator. Registered with the inert-notification and isolated-
            // services guards below, so even a composed store could not post or read a CLI.
            PaceReplayCommand.run(scenario: CommandLine.arguments.dropFirst(index + 1).first)
            return
        }
        if CommandLine.arguments.contains("--render-notifications") {
            FileHandle.standardError.write(Data("Use Show Examples in Notifications or launch a bundled demo with --demo-callouts.\n".utf8))
            exit(EX_USAGE)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-loading-preview") {
            let outDir = CommandLine.arguments.indices.contains(index + 1)
                ? CommandLine.arguments[index + 1] : "loading-preview"
            MainActor.assumeIsolated { MiniPillPreviewHarness.run(outputDirectory: outDir) }
            return
        }
        if let index = CommandLine.arguments.firstIndex(where: {
            $0 == "--render-menubar" || $0 == "--render-menubar-variants"
        }) {
            guard CommandLine.arguments.indices.contains(index + 1) else {
                FileHandle.standardError.write(Data("Expected --render-menubar <dir>\n".utf8))
                exit(EXIT_FAILURE)
            }
            do {
                try MainActor.assumeIsolated {
                    try MenuBarRenderHarness.run(outputDirectory: CommandLine.arguments[index + 1])
                }
            } catch {
                FileHandle.standardError.write(Data("Could not write menu bar previews: \(error.localizedDescription)\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        if let index = CommandLine.arguments.firstIndex(where: { ["--render-popover", "--render-design-system"].contains($0) }) {
            let outDir = CommandLine.arguments.indices.contains(index + 1)
                ? CommandLine.arguments[index + 1] : "popover-shots"
            MainActor.assumeIsolated { PopoverRenderHarness.run(outputDirectory: outDir) }
            return
        }
        if CommandLine.arguments.contains("--bench-ui") {
            // Offscreen perf bench: timings, frame-by-frame probes, and (with -DPACEMARK_BENCH)
            // view-body counts for the popover and Settings.
            MainActor.assumeIsolated { UIBenchHarness.run() }
            return
        }
        // `--demo <scenario>` (demo mode, Jul 2026): reject an unrecognized scenario before the
        // menu bar launches, mirroring the probe/render diagnostics above — a bare `--demo`
        // (single-account screenshot fixtures) still launches normally.
        if case .invalid(let token) = DemoFixture.scenarioRequest() {
            let valid = DemoFixture.MultiAccountScenario.allCases.map(\.rawValue).joined(separator: ", ")
            FileHandle.standardError.write(Data("Unknown --demo scenario '\(token)'. Valid scenarios: captured, captured=<path>, \(valid)\n".utf8))
            exit(1)
        }
        if DemoFixture.isEnabled,
           let index = CommandLine.arguments.firstIndex(of: "--meter-style"),
           (!CommandLine.arguments.indices.contains(index + 1)
               || MeterStyle(launchToken: CommandLine.arguments[index + 1]) == nil) {
            FileHandle.standardError.write(Data(
                "Invalid --meter-style. Expected <format>.<shape>.<fill>, for example micro.chip.event.\n".utf8
            ))
            exit(1)
        }
        // Compatibility flag: --account-title-ink accepts either legacy value. The Ledger always uses neutral ink.
        if DemoFixture.isEnabled,
           let index = CommandLine.arguments.firstIndex(of: "--account-title-ink"),
           (!CommandLine.arguments.indices.contains(index + 1)
               || AccountTitleInk(rawValue: CommandLine.arguments[index + 1]) == nil) {
            let valid = AccountTitleInk.allCases.map(\.rawValue).joined(separator: ", ")
            FileHandle.standardError.write(Data(
                "Invalid --account-title-ink. Expected one of: \(valid).\n".utf8
            ))
            exit(1)
        }
        // `--account-layout <standard|compact|ledger>`: seeds the popover account layout for demo
        // captures, validated like `--account-title-ink` above.
        if DemoFixture.isEnabled,
           let index = CommandLine.arguments.firstIndex(of: "--account-layout"),
           (!CommandLine.arguments.indices.contains(index + 1)
               || AccountLayout(rawValue: CommandLine.arguments[index + 1]) == nil) {
            let valid = AccountLayout.allCases.map(\.rawValue).joined(separator: ", ")
            FileHandle.standardError.write(Data(
                "Invalid --account-layout. Expected one of: \(valid).\n".utf8
            ))
            exit(1)
        }
        if !DemoFixture.isEnabled, let running = SingleInstance.otherRunningCopy() {
            let path = running.bundleURL?.path ?? "another location"
            FileHandle.standardError.write(Data(
                "Pacemark is already running (pid \(running.processIdentifier), \(path)). Quit it first.\n".utf8
            ))
            exit(0)
        }
        PacemarkApp.main()
    }

    @MainActor
    static func failureDiagnosticLines(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> [String] {
        let otherArguments = arguments.filter { $0 != dumpFailuresFlag }
        guard !otherArguments.contains("--qa-display"),
              !AppComposition.usesIsolatedServices(arguments: otherArguments, environment: environment)
        else { return [] }
        return ProbeFailureRecord(defaults: defaults).diagnosticLines()
    }

    private static func runClaudeProbe() {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            // `--claude-config <dir>`: probe an alternate account home (multi-account
            // diagnostic) — exercises the same CLAUDE_CONFIG_DIR override the extra
            // accounts use in production.
            var overrides: [String: String] = [:]
            let accountCategory: ClaudeCapabilityDiagnosticAccount
            if let flagIndex = CommandLine.arguments.firstIndex(of: "--claude-config"),
               CommandLine.arguments.indices.contains(flagIndex + 1) {
                overrides["CLAUDE_CONFIG_DIR"] = CommandLine.arguments[flagIndex + 1]
                accountCategory = .extra
            } else {
                accountCategory = .builtIn
            }
            let location = await AppComposition.claudeExecutableLocator.locate()
            let versionBand = if let path = location.path {
                await ClaudeUsageCLIProbe.versionBand(
                    executablePath: path,
                    environmentOverrides: overrides
                )
            } else {
                ClaudeCLIVersionBand.unknown
            }
            let (result, trace) = await ClaudeUsageCLIProbe(
                locator: AppComposition.claudeExecutableLocator,
                workingDirectory: claudeWorkingDirectory(),
                environmentOverrides: overrides
            ).captureWithTrace()
            let events = await AppComposition.claudeExecutableLocator.recentDiagnosticEvents()
            ClaudeCapabilityDiagnostic.lines(
                account: accountCategory,
                versionBand: versionBand,
                outcome: diagnosticOutcome(for: result),
                events: events,
                trace: trace,
                signOutEvents: AppComposition.signOutRecord.events
            ).forEach { print($0) }

            switch result {
            case .cliNotFound:
                print("RESULT: CLI not found")
            case .cliInconclusive:
                print("RESULT: CLI discovery inconclusive")
            case .transientCapture:
                print("RESULT: capture failed (no panel text)")
            case .loginRequired:
                print("RESULT: login required (first-run screen — no account signed into this config home)")
            case .workspaceTrustRequired:
                print("RESULT: workspace trust required")
            case .startupQuestion:
                print("RESULT: Claude startup question before the prompt (no input sent)")
            case .unknownUI:
                print("RESULT: unrecognized Claude surface (no input sent)")
            case .panel(let text, let planHint):
                let capturedAt = Date()
                let windows = ClaudeUsageParser.parse(text)
                let plan = ClaudeUsageParser.plan(in: text) ?? planHint
                print("RESULT: parsed \(windows.count) window(s) plan=\(plan == nil ? "absent" : "present")")
                for w in windows {
                    let schedule = ClaudeResetNormalizer.schedule(
                        label: w.resetLabel,
                        timeZoneIdentifier: w.resetTimeZoneIdentifier,
                        kind: w.kind,
                        now: capturedAt
                    )
                    print("  • category=\(diagnosticWindowCategory(w.kind))  \(Int(w.percentUsed))% used  \(ResetDiagnostic.line(for: schedule, observedAt: capturedAt, now: capturedAt))")
                }
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

    private static func diagnosticOutcome(
        for result: ClaudePanelResult
    ) -> ClaudeCapabilityDiagnosticOutcome {
        switch result {
        case .panel: .available
        case .loginRequired: .loginRequired
        case .workspaceTrustRequired: .trustRequired
        case .startupQuestion: .startupQuestion
        case .cliNotFound: .confirmedAbsent
        case .cliInconclusive: .discoveryInconclusive
        case .transientCapture: .captureFailed
        case .unknownUI: .unknownSurface
        }
    }

    private static func diagnosticWindowCategory(_ kind: WindowKind) -> String {
        switch kind {
        case .fiveHour: "five-hour"
        case .weekly: "weekly"
        case .billingPeriod: "billing-period"
        case .other: "other"
        }
    }

    fileprivate static func claudeWorkingDirectory() -> String {
        do {
            return try ClaudeUsageWorkspace.ensureDefaultDirectory().path
        } catch {
            return ClaudeUsageWorkspace.defaultDirectoryURL.path
        }
    }

    private static func runCodexProbe() {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            defer { semaphore.signal() }
            let provider: any UsageProvider
            if let index = CommandLine.arguments.firstIndex(of: "--codex-home") {
                guard CommandLine.arguments.indices.contains(index + 1) else {
                    print("RESULT: supply a folder after --codex-home")
                    return
                }
                let url = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
                let homes = BorrowedHomeEnvironment.live(t3: T3Installation(), codexDefaultHome: CodexCLI.defaultHome())
                switch homes.canonicalize(url) {
                case .failure(let reason):
                    print("RESULT: \(reason.message)")
                    return
                case .success(let path):
                    let home = BorrowedHome(path: path, source: .manual)
                    provider = CodexAppServerProvider(accountID: .borrowedHome(path), home: home)
                }
            } else {
                provider = CodexAppServerProvider(accountID: .primary, home: .local(CodexCLI.defaultHome()))
            }
            let snapshot = await provider.fetchSnapshot()
            switch snapshot.freshness {
            case .pending:
                print("RESULT: pending")
            case .live:
                print("RESULT: live Codex snapshot, parsed \(snapshot.windows.count) window(s):")
                if let plan = snapshot.planLabel {
                    print("  plan: \(plan)")
                }
                print("  \(snapshot.codexBankedResetProbeLine)")
                for window in snapshot.windows {
                    print("  • \(window.kind)  \(Int(window.utilization.rounded()))% used  \(ResetDiagnostic.line(for: window.resetSchedule, observedAt: window.observedAt ?? snapshot.capturedAt, now: Date()))  (remaining \(Int(window.percentRemaining.rounded()))%)")
                }
            case .stale(let reason):
                print("RESULT: stale Codex snapshot: \(reason.message)")
            }
        }
        semaphore.wait()
    }

    private static func runGrokProbe() {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            defer { semaphore.signal() }
            var overrides: [String: String] = [:]
            if let index = CommandLine.arguments.firstIndex(of: "--grok-home"),
               CommandLine.arguments.indices.contains(index + 1) {
                let home = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
                overrides["GROK_HOME"] = home.path
                print("account home: isolated")
            } else {
                print("account home: built-in")
            }

            let provider = GrokProvider(cli: GrokACPUsageSource(environmentOverrides: overrides))
            let snapshot = await provider.fetchSnapshot()
            switch snapshot.freshness {
            case .pending:
                print("RESULT: pending")
            case .stale(let reason):
                print("RESULT: Grok probe failed: \(reason.message)")
            case .live:
                print("RESULT: live Grok snapshot, parsed \(snapshot.windows.count) window(s):")
                if let plan = snapshot.planLabel { print("  plan: \(plan)") }
                for window in snapshot.windows {
                    print("  • \(window.kind.shortLabel)  \(Int(window.percentUsed.rounded()))% used  \(ResetDiagnostic.line(for: window.resetSchedule, observedAt: window.observedAt ?? snapshot.capturedAt, now: Date()))")
                }
            }
        }
        semaphore.wait()
    }

    /// `--probe-opencode [--opencode-home <dir>]`: one usage read through the official client
    /// (KTD1). `<dir>` is an isolated home root holding `data`, `config`, `cache` and `state`;
    /// without it the built-in default home is read. Prints the parsed windows or the outcome
    /// name only: never a workspace ID, name or Console URL, an email, a token, raw output or
    /// anything inside the home. KTD18: a DEBUG build also takes `--opencode-executable
    /// <path>`, and only together with `--opencode-home`.
    private static func runOpenCodeProbe() {
        let arguments = CommandLine.arguments
        guard let target = OpenCodeLaunchArguments.probeTarget(arguments: arguments) else {
            print("Usage: --probe-opencode [--opencode-home <dir>]")
            return
        }
        print("account home: \(target.home == .builtIn ? "built-in" : "isolated")")
        if target.executable != nil {
            print("executable: override")
        } else if arguments.contains(OpenCodeLaunchArguments.executableFlag) {
            print(OpenCodeLaunchArguments.buildAllowsExecutableOverride
                ? "executable: resolved (override ignored: never used for the built-in home)"
                : "executable: resolved (override ignored: release build)")
        } else {
            print("executable: resolved")
        }

        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let source = target.executable.map { path in OpenCodeCLIUsageSource(resolveExecutable: { path }) }
                ?? OpenCodeCLIUsageSource()
            let capture = await source.capture(home: target.home)
            switch capture {
            case .goUsage:
                let snapshot = await OpenCodeProvider(
                    source: CapturedOpenCodeUsageSource(capture: capture),
                    home: target.home
                ).fetchSnapshot()
                print("RESULT: live OpenCode snapshot, parsed \(snapshot.windows.count) window(s):")
                for window in snapshot.windows {
                    let limited = window.isLimited ? "  limited" : ""
                    print("  • \(window.kind.shortLabel)  \(Int(window.percentUsed.rounded()))% used\(limited)  \(ResetDiagnostic.line(for: window.resetSchedule, observedAt: window.observedAt ?? snapshot.capturedAt, now: Date()))")
                }
            case .noGoPlan:
                print("RESULT: noGoPlan (signed in, no Go plan on the active workspace)")
            case .failed(let failure):
                let detail: String
                switch failure {
                case .formatChanged(let stage): detail = " (stage: \(stage.rawValue))"
                case .transient(let cause): detail = " (cause: \(cause.rawValue))"
                default: detail = ""
                }
                print("RESULT: \(failure.outcome)\(detail)")
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

    /// `--probe-antigravity`: one read through the official `agy` CLI's no-turn `/usage` and
    /// `/credits` answers. Prints the parsed rows, the credits badge, or the outcome name with
    /// its stage or cause only: never raw output, stderr, an email or anything identifying.
    private static func runAntigravityProbe() {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let preferences = Preferences()
            let resolver = AntigravityLaunchResolver(t3: T3Installation())
            let target = resolver.configuredTarget(for: preferences.antigravitySourcePreference)
            print("Antigravity source: \(target == .system ? "System agy CLI" : "T3 Code")")
            let capture = await AntigravityCLIUsageSource(
                launchResolver: resolver, preference: { preferences.antigravitySourcePreference },
                memory: .preferences(preferences)
            ).capture()
            switch capture {
            case .usage:
                let snapshot = await AntigravityProvider(source: CapturedAntigravityUsageSource(capture: capture))
                    .fetchSnapshot()
                print("RESULT: live Antigravity snapshot, parsed \(snapshot.windows.count) window(s):")
                let formatter = ISO8601DateFormatter()
                for window in snapshot.windows {
                    let reset: String
                    if case .scheduled(let date) = window.resetSchedule {
                        reset = "resets \(formatter.string(from: date))"
                    } else {
                        reset = "no reset"
                    }
                    let remaining = String(format: "%.2f", 100 - window.utilization)
                    print("  • \(window.kind.shortLabel)  \(remaining)% remaining  \(reset)")
                }
                print("  credits badge: \(snapshot.planLabel ?? "none")")
            case .failed(let failure):
                let detail: String
                switch failure {
                case .formatChanged(let stage): detail = " (stage: \(stage.rawValue))"
                case .transient(let cause): detail = " (cause: \(cause.rawValue))"
                default: detail = ""
                }
                print("RESULT: \(failure.outcome)\(detail)")
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

    private static func runCursorProbe() {
        let semaphore = DispatchSemaphore(value: 0)
        print("cursor-agent CLI: \(CursorUsageCLIProbe.resolveCursorPath() == nil ? "missing" : "available")")
        Task {
            switch await CursorUsageCLIProbe().capturePanel() {
            case .panel(let text):
                guard let parsed = CursorUsageParser.parse(text) else {
                    print("RESULT: Cursor usage panel could not be parsed")
                    semaphore.signal()
                    return
                }
                switch parsed.subscription {
                case .namedPools(let pools):
                    print("RESULT: live Cursor snapshot via official /usage panel")
                    print("  plan: \(parsed.planName)")
                    for pool in pools {
                        print("  • \(pool.label)  \(Int(pool.percentUsed.rounded()))% used  reset-evidence=scheduled")
                    }
                case .includedFallback(let percentUsed):
                    print("RESULT: live Cursor snapshot via official /usage panel")
                    print("  plan: \(parsed.planName)")
                    print("  • Included (compatibility fallback)  \(Int(percentUsed.rounded()))% used  reset-evidence=scheduled")
                case .incomplete:
                    print("RESULT: Cursor subscription table was incomplete")
                }
                print("  on-demand: \(parsed.onDemand.isEnabled ? "enabled" : "disabled")")
            case .loginRequired:
                print("RESULT: login required")
            case .workspaceTrustRequired:
                print("RESULT: Cursor workspace trust required (no input sent)")
            case .mcpApprovalRequired:
                print("RESULT: Cursor MCP server approval required (no input sent)")
            case .cliNotFound:
                print("RESULT: Cursor Agent CLI not found")
            case .unknownUI:
                print("RESULT: unrecognized Cursor Agent surface (no input sent)")
            case .transientCapture:
                print("RESULT: Cursor usage capture failed")
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

    /// Parsed values only: never the login, a raw log line or a server reply. The status
    /// source caches its reading, so the provider reuses the one spawn made here.
    private static func runCopilotProbe() {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let source = CopilotStatusSource()
            let ledger = CopilotUsageLedger(
                copilotHome: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".copilot", isDirectory: true)
            )
            let loginMemory = UserDefaultsCopilotLoginMemory()
            switch await source.status() {
            case .cliMissing:
                print("RESULT: GitHub Copilot CLI not found")
            case .signedOut:
                print("RESULT: login required")
            case .failure(let reason):
                print("RESULT: Copilot status failed: \(reason.message)")
            case .signedIn(let status):
                let snapshot = await CopilotProvider(statusSource: source, ledger: ledger, loginMemory: loginMemory)
                    .fetchSnapshot()
                let now = Date()
                let loginChangedAt = loginMemory.loginChangedAt(noting: status.login, at: now)
                func credits(_ value: Double?) -> String {
                    value.map { String(format: "%.1f credits", $0) } ?? "none"
                }
                if case .stale(let reason) = snapshot.freshness {
                    print("RESULT: stale Copilot snapshot: \(reason.message)")
                } else {
                    print("RESULT: live Copilot snapshot, \(snapshot.windows.count) window(s)")
                }
                print("  ledger only (this month's usage records, no snapshot or server count): \(credits(await ledger.recordedCredits()))")
                switch await CopilotProvider.reading(from: ledger, for: status, loginChangedAt: loginChangedAt, now: now) {
                case .unreadable:
                    print("  shown (logs, raised only by the server reading's lower bound): session logs unreadable")
                case .reading(let reading):
                    print("  shown (logs, raised only by the server reading's lower bound): \(credits(reading.usedCredits))")
                    print("  newest evidence age: \(reading.newestEvidenceAt.map { "\(max(0, Int(now.timeIntervalSince($0)))) s" } ?? "none")")
                }
                print("  entitlement: \(status.isUnlimited ? "unlimited" : status.entitlement.map { String(format: "%.0f", $0) } ?? "none")")
                for window in snapshot.windows {
                    let freshness: String
                    switch window.freshness {
                    case .live: freshness = "live"
                    case .stale(let observedAt): freshness = "stale (observed \(Int(now.timeIntervalSince(observedAt))) s ago)"
                    case .unavailable: freshness = "unavailable"
                    }
                    print("  reset: \(window.resetSchedule.deadline.map { ISO8601DateFormatter().string(from: $0) } ?? "unresolved")  \(ResetDiagnostic.line(for: window.resetSchedule, observedAt: window.observedAt ?? snapshot.capturedAt, now: now))")
                    print("  freshness: \(freshness)  \(window.freshness.isUnavailable ? "no percentage" : "\(Int(window.percentUsed.rounded()))% used")")
                }
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

    /// `--probe-spend <openai|anthropic|xai>` verifies a real key-based API-spend path (U8
    /// acceptance): the three admin/management-key providers share one shape (key → vendor
    /// billing/cost API → typed spend or balance row), so one probe covers all of them. It
    /// prints only the typed, redacted outcome. The key read is off any leak-prone channel:
    /// pass `--key-file <path>` and the key is read from that file (never an argument or env
    /// var, so it can't surface in `ps`/shell history), never echoed, and never persisted.
    /// With no file flag it reads the app-saved Keychain key instead. The API calls are
    /// read-only status fetches. For xAI, compare the printed balance against console.x.ai to
    /// confirm the documented negative-liability sign convention holds against a real response.
    private static func runSpendProbe() {
        let valid = ["openai", "anthropic", "xai"]
        guard let index = CommandLine.arguments.firstIndex(of: "--probe-spend"),
              CommandLine.arguments.indices.contains(index + 1),
              case let token = CommandLine.arguments[index + 1].lowercased(),
              valid.contains(token) else {
            print("Usage: --probe-spend <\(valid.joined(separator: "|"))> [--key-file <path>]")
            return
        }
        let keyProvider: APIKeyProvider
        let label: String
        switch token {
        case "openai": (keyProvider, label) = (.openAI, "OpenAI")
        case "anthropic": (keyProvider, label) = (.anthropic, "Anthropic")
        default: (keyProvider, label) = (.xAI, "xAI")
        }

        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let credentials: CredentialStore
            if let fileIndex = CommandLine.arguments.firstIndex(of: "--key-file"),
               CommandLine.arguments.indices.contains(fileIndex + 1) {
                let path = CommandLine.arguments[fileIndex + 1]
                guard let raw = try? String(contentsOfFile: path, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                    print("RESULT: could not read a non-empty key from \(path)")
                    semaphore.signal()
                    return
                }
                print("key source: file (\(raw.count) chars — value not shown)")
                credentials = CredentialStore(apiKeyStore: SingleAPIKeyStore(key: raw, provider: keyProvider))
            } else {
                print("key source: Keychain (app-saved; pass --key-file <path> to test a raw key)")
                credentials = CredentialStore()
            }

            let provider: any APISpendProvider
            switch keyProvider {
            case .openAI: provider = OpenAIAPISpendProvider(credentials: credentials)
            case .anthropic: provider = AnthropicAPISpendProvider(credentials: credentials)
            case .xAI: provider = XAIAPISpendProvider(credentials: credentials)
            }

            let snapshot = await provider.fetchSpend(period: .currentMonth)
            print("provider: \(label)")
            switch snapshot.freshness {
            case .pending:
                print("RESULT: pending")
            case .live:
                let amount = snapshot.amount.map { String(format: "%.2f", $0) } ?? "(none)"
                print("RESULT: live \(label) \(snapshot.kind == .balance ? "balance" : "period spend")")
                print("  label:  \(snapshot.periodLabel)")
                print("  amount: \(amount) \(snapshot.currency ?? "")")
            case .stale(let reason):
                print("RESULT: stale — \(reason.message)")
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

}

/// Menu bar app (U1). `MenuBarExtra(.window)` gives a custom Liquid Glass popover
/// (KTD9). No Dock icon in the shipped app — `LSUIElement = YES` is stamped into the
/// Xcode app target's Info.plist when finalizing the bundle (U1/KTD8).
struct PacemarkApp: App {
    @State private var store: UsageStore
    @State private var menuBarOverflow: MenuBarOverflowMonitor
    // A signed demo or XCTest host must not download/install into its own app bundle.
    @StateObject private var softwareUpdates = SoftwareUpdateController(
        enabled: !DemoFixture.isEnabled && !AppComposition.isTestHost()
    )
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let preferences: Preferences
    private let demoController: LoadingDemoController?
    private let separateMeterControls = MenuBarMeterControls(defaults: AppComposition.menuBarControlDefaults)

    @MainActor
    init() {
        FirstLaunchImport.run()
        if AppComposition.capturedDemo == nil { PopoverTuningModel.startAgent() }
        let preferences = AppComposition.launchPreferences
        // Hosted tests supply their own setup boundaries. A launch-time demo controller
        // would install inert cleanup over tests that stage real handoff fixture scripts.
        let demoController = DemoFixture.isEnabled && !AppComposition.isTestHost()
            ? LoadingDemoController(loading: DemoFixture.scenarioRequest() == .multiAccount(.loading)) : nil
        let store: UsageStore
        if let directory = LiveSmoke.directory {
            do {
                store = try RealShapeFixture(home: directory.appendingPathComponent("fixture-home"))
                    .store(preferences: preferences)
            } catch {
                FileHandle.standardError.write(Data("Live smoke could not set up synthetic accounts.\n".utf8))
                exit(EX_IOERR)
            }
        } else {
            store = AppComposition.store(preferences: preferences, demoController: demoController)
        }
        demoController?.configure(store: store)
        if !AppComposition.usesIsolatedServices() {
            AppComposition.systemWakeObserver.attach(to: store)
        }
        AppDelegate.stopPolling = { store.stopPollingForTermination() }
        if store.keepsUsageHistory {
            AppDelegate.flushUsageHistory = { @MainActor in await store.flushUsageHistory() }
        }
        if !DemoFixture.isEnabled {
            SetupSessions.configure(
                store: store,
                claudeExecutableLocator: AppComposition.claudeExecutableLocator
            )
        }
        self.preferences = preferences
        self.demoController = demoController
        _store = State(initialValue: store)
        let hasNativeMenuBar = !AppComposition.isTestHost() && Bundle.main.bundleURL.pathExtension == "app"
        let demoCallouts = DemoCallouts.request(arguments: CommandLine.arguments, bundle: .main) == .enabled
        let usesRemoteMenuBar: Bool
        if #available(macOS 27, *) { usesRemoteMenuBar = hasNativeMenuBar } else { usesRemoteMenuBar = false }
        let overflowMonitor = MenuBarOverflowMonitor(usesRemoteMenuBar: usesRemoteMenuBar)
        _menuBarOverflow = State(initialValue: overflowMonitor)
        if hasNativeMenuBar {
            let callouts = AppComposition.menuBarCallouts
            callouts.configure(
                placement: { [weak callouts, weak appDelegate] in
                    if store.usesSeparateMenuBarItems { return await appDelegate?.separateItems.calloutItems() ?? [] }
                    guard let width = callouts?.artwork?.width else {
                        menuBarCalloutLog.debug("Placement waiting for menu bar artwork")
                        return []
                    }
                    return await overflowMonitor.calloutItems(width: width)
                },
                resolveTarget: { store.displayTarget(for: $0) },
                resolveAccountName: { store.calloutAccountName(for: $0) },
                mayDeliver: { store.notificationsEnabled }
            )
        }
        AppDelegate.startUsageStore = {
            if demoController?.loading == true { demoController?.start() }
            else {
                Task { await store.start() }
            }
            if demoCallouts, !DemoCallouts.opensSettings {
                AppComposition.menuBarCallouts.startExamples(loop: true)
            }
        }
        #if DEBUG
        if !demoCallouts, DemoFixture.isEnabled, CommandLine.arguments.contains("--qa-menu-bar-overflow") {
            AppDelegate.startUsageStore = {
                Task { await Self.exerciseNativeMenuBarOverflow(store, monitor: overflowMonitor) }
            }
        }
        #endif
        #if PACEMARK_BENCH
        if !demoCallouts, let reportURL = LoadingNativeBench.reportURL {
            AppDelegate.startUsageStore = {
                Task { await LoadingNativeBench.run(store: store, preferences: preferences, reportURL: reportURL) }
            }
        }
        #endif
        if let demoController {
            AppDelegate.stopDemo = { await demoController.shutdown() }
        } else {
            AppDelegate.stopDemo = nil
        }
    }

    #if DEBUG
    /// The real-bar counterpart to the virtual-display pass. It changes only demo preferences,
    /// so the full strip can come back while the frontmost application and display stay fixed.
    private static func exerciseNativeMenuBarOverflow(_ store: UsageStore, monitor: MenuBarOverflowMonitor) async {
        let rows = store.menuBarMeterRows.filter { !$0.account.isRemembered }
        func choose(_ count: Int) {
            for (index, row) in rows.enumerated() {
                if index < count { store.setMeterLabel("Meter \(index + 1)", for: row) }
                store.setMenuBarShown(index < count, for: row)
            }
            print("Native overflow demo: \(count) selected meters")
            fflush(nil)
        }
        store.setMenuBarMode(.chosen)
        store.showMenuBarLabels = true
        choose(26)
        try? await Task.sleep(for: .seconds(15))
        choose(4)
        try? await Task.sleep(for: .seconds(8))
        print("Native overflow demo: rechecking four unchanged meters (AX trusted: \(AXIsProcessTrusted()))")
        fflush(nil)
        monitor.recoverOnReopen()
    }
    #endif

    // ML1: `--bench-ui scene` measures `BenchSceneStandIn` (UIBenchHarness.swift), not this body.
    // Mirror a change to what this body reads or builds into the stand-in before measuring it.
    var body: some Scene {
        let paceDate = DemoFixture.scenarioRequest().pinnedPaceDate
        let separate = !AppComposition.isTestHost() && store.usesSeparateMenuBarItems
        let callouts = AppComposition.menuBarCallouts
        let appearance: SeparateMenuBarItems.Appearance? = separate
            ? .init(tuning: separateMeterControls.tuning, colors: store.paceColors, selection: callouts.meterSelection) : nil
        let meters = separate ? SeparateMenuBarMeter.selected(in: store, at: paceDate) : []
        menuBarExtra(separate: separate) {
            PopoverView(store: store, onOpenSettings: openSettings(pane:),
                        onOpenAPISpend: { openSettings(pane: .apiSpend) },
                        onResolvePopoverWindow: { appDelegate.statusItemMenu.popoverWindow = $0 },
                        fitsMenuBarWindowHeight: true)
                .defaultAppStorage(AppComposition.menuBarControlDefaults)
                .environment(\.loadingDate, paceDate)
                // PC1 (Kyle, 2026-09-23): on Tahoe the MenuBarExtra window draws its own
                // Liquid Glass background behind the popover at the system's smaller corner
                // radius, so a second corner and rim showed outside the r22 shell. The shell
                // owns the whole surface (`PopoverSurfaceModifier`); the scene's default
                // container background goes. Verified in the bundled app — an unbundled
                // `swift run` gets a different host background, handled in `PopoverView`.
                // `popoverSurfaceHost()` is exactly that clear background unless a DialKit
                // build switches to the system surface (PC2).
                .popoverSurfaceHost()
                .modifier(CapturedDemoLinks(isReplaying: store.isReplayingDemoCapture))
                .onAppear {
                    menuBarOverflow.setPopoverOpen(true)
                    AppComposition.menuBarCallouts.suspendPresentation()
                }
                .onDisappear { menuBarOverflow.setPopoverOpen(false) }

                .task {
                    await store.start()
                    store.refreshOnPopoverOpen()
                }
        } label: {
            MenuBarStatusLabel(store: store, callouts: AppComposition.menuBarCallouts)
                .environment(\.menuBarOverflow, menuBarOverflow)
                .defaultAppStorage(AppComposition.menuBarControlDefaults)

                .task { await store.start() }
                .task {
                    if !store.isReplayingDemoCapture { PopoverTuningModel.shared.showPinnedPopover(store: store) }
                }
                // Attach to the status item's own window once the scene exists (L1A). The menu
                // bar's appearance is not the process appearance: a light system appearance over
                // a dark wallpaper still gets a dark menu bar, which is exactly the case the old
                // dark pin got right by accident and a system-appearance check would get wrong.
                .task {
                    guard !(store.usesSeparateMenuBarItems && !AppComposition.isTestHost()) else { return }
                    installCombinedMenuBar()
                    if !AppComposition.isTestHost() {
                        if DemoCallouts.opensSettings, !appDelegate.openedCalloutDemoSettings {
                            appDelegate.openedCalloutDemoSettings = true
                            // The label can appear before the delegate selects accessory mode.
                            while !appDelegate.finishedLaunching {
                                do { try await Task.sleep(for: .milliseconds(16)) }
                                catch { return }
                            }
                            openSettings(pane: .notifications)
                        }
                    }
                    if let directory = LiveSmoke.directory {
                        let callouts = AppComposition.menuBarCallouts
                        do {
                            try await LiveSmoke.run(
                                in: directory, store: store, callouts: callouts,
                                openSettings: { openSettings(pane: .expiringResets) },
                                settingsReady: {
                                    NSApp.isActive && Self.settingsWindow?.isKeyWindow == true
                                        && Self.settingsWindow?.alphaValue == 1
                                },
                                nativeItems: {
                                    guard let width = callouts.artwork?.width else { return [] }
                                    return await menuBarOverflow.calloutItems(width: width)
                                }
                            )
                        } catch {
                            FileHandle.standardError.write(Data("Live smoke could not write its report.\n".utf8))
                            exit(EX_IOERR)
                        }
                    }
                }
                .onChange(of: store.notificationsEnabled) { _, enabled in
                    if !enabled { AppComposition.menuBarCallouts.suspendLivePresentation() }
                }
                // Track OS light/dark flips so `.system` content re-resolves live (chrome
                // follows the OS on its own via `NSApp.appearance == nil`). Attached to the
                // always-present label, not the on-demand popover, so it never misses a change.
                .onReceive(DistributedNotificationCenter.default().publisher(
                    for: Notification.Name("AppleInterfaceThemeChangedNotification")
                )) { _ in
                    // An OS theme flip repaints the menu bar backplate; re-read it in case the
                    // status window was replaced and the KVO has nothing to fire from (L1A).
                    MenuBarAppearanceMonitor.shared.refresh()
                }
        }
        .menuBarExtraStyle(.window)

        Window("Pacemark Settings", id: "settings") {
            SettingsView(
                store: store,
                navigation: appDelegate.settingsNavigation,
                softwareUpdates: softwareUpdates,
                preferences: preferences,
                credentialStore: AppComposition.settingsCredentialStore,
                launchControl: AppComposition.settingsLaunchControl,
                duplicateDetector: AppComposition.settingsDuplicateDetector
            )
            .environment(\.menuBarOverflow, menuBarOverflow)
            .environment(\.separateMenuBarController, appDelegate.separateItems)
            .defaultAppStorage(AppComposition.menuBarControlDefaults)
            .environment(\.loadingDate, paceDate)
            .modifier(CapturedDemoLinks(isReplaying: store.isReplayingDemoCapture))

            // L9A (revising KTD2): the window opens at 800 × 700 and is resizable on
            // both axes down to 720 × 600, with no ceiling. It no longer changes size
            // with the selected pane — every pane body is a `ScrollView`, so the room
            // scrolls inside whatever frame the user left the window at. Only minimizing
            // is withdrawn, since a settings sheet in the Dock is a dead end;
            // `windowResizeBehavior` is deliberately *not* disabled.
            .windowMinimizeBehavior(.disabled)
        }
        // Hidden title bar: the settings window draws its own identity block (icon, name,
        // version) at the top of the sidebar, so traffic lights float on a transparent
        // strip. Avoids Tahoe wrapping a toolbar item in a Liquid Glass container.
        // (Standard modern-macOS utility pattern.)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .defaultSize(width: SettingsView.windowWidth, height: SettingsView.windowHeight)
        .defaultPosition(.center)
        .onChange(of: appearance, initial: true) {
            syncSeparateMeters(meters, appearance: appearance, paceDate: paceDate)
        }
        .onChange(of: meters) {
            syncSeparateMeters(meters, appearance: appearance, paceDate: paceDate)
        }
    }

    private func menuBarExtra<Content: View, Label: View>(
        separate: Bool, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label
    ) -> MenuBarExtra<Label, Content> {
        if !separate { return MenuBarExtra(content: content, label: label) }
        return MenuBarExtra(isInserted: .constant(false), content: content, label: label)
    }

    private func installCombinedMenuBar() {
        AppDelegate.reopenSettings = {
            let overflow = menuBarOverflow.reportedPresentation.isLimited
            menuBarOverflow.recoverOnReopen()
            openSettings(pane: overflow ? .menuBar : nil)
        }
        MenuBarAppearanceMonitor.shared.start()
        guard !AppComposition.isTestHost() else { return }
        appDelegate.statusItemMenu.actions = .init(
            canRefresh: { !store.visibleRefreshWork.isInFlight }, refresh: { store.refreshNow() },
            openSettings: { openSettings() }, quit: QuitCleanup.requestQuit
        )
        appDelegate.statusItemMenu.install()
        if Bundle.main.bundleURL.pathExtension == "app" { menuBarOverflow.start() }
    }

    private func syncSeparateMeters(_ meters: [SeparateMenuBarMeter], appearance: SeparateMenuBarItems.Appearance?,
                                    paceDate: Date?) {
        let controller = appDelegate.separateItems
        let callouts = AppComposition.menuBarCallouts
        guard let appearance else {
            if controller.isActive {
                controller.stop()
                callouts.suspendPresentation()
                installCombinedMenuBar()
            }
            return
        }
        if !controller.isActive {
            menuBarOverflow.stop()
            appDelegate.statusItemMenu.uninstall()
            callouts.suspendPresentation()
            AppDelegate.reopenSettings = { openSettings(pane: .menuBar) }
        }
        controller.update(meters: meters, appearance: appearance, actions: .init(
            hide: { account in
                if let row = store.menuBarMeterRows.first(where: { $0.key == account }) {
                    store.setMenuBarShown(false, for: row)
                }
            },
            changeLabel: { account in
                openSettings(pane: .menuBar)
                appDelegate.settingsNavigation.requestMenuBarLabelFocus(account)
            },
            settings: { openSettings(pane: .menuBar) },
            quit: QuitCleanup.requestQuit,
            refresh: {
                if !store.visibleRefreshWork.isInFlight { store.refreshNow() }
            },
            keyboardSettings: { openSettings(pane: .general) },
            openPopover: { [columns = controller.popoverColumns] anchor, visibleFrame in
                let root = PopoverView(store: store, onOpenSettings: openSettings(pane:),
                                       onOpenAPISpend: { openSettings(pane: .apiSpend) },
                                       sharedColumnPlan: columns)
                    .defaultAppStorage(AppComposition.menuBarControlDefaults)
                    .environment(\.loadingDate, paceDate)
                    .modifier(CapturedDemoLinks(isReplaying: store.isReplayingDemoCapture))
                    .task {
                        await store.start()
                        store.refreshOnPopoverOpen()
                    }
                return SeparateMeterPopoverPanel(anchor: anchor, availableFrame: visibleFrame, rootView: root)
            },
            popoverVisibilityChanged: { open in if open { callouts.suspendPresentation() } }
        ))
    }

    /// Open (or re-focus) the Settings window. An accessory / `LSUIElement` app is not
    /// activated by `openWindow` alone, so the window would open *behind* the frontmost
    /// app or never take keyboard focus — and choosing Settings a second time would look
    /// like a no-op because the already-open window stays buried. Activating brings it
    /// forward and makes it key on both first open and re-open. (`Done`/⌘W close it via
    /// the view's `dismiss`; this method reopens cleanly afterward.)
    private func openSettings(pane: SettingsPane? = nil) {
        let navigation = appDelegate.settingsNavigation
        let existing = Self.settingsWindow
        let opening: UUID?
        switch navigation.open(pane: pane, windowIsOpen: existing?.isVisible == true) {
        case .coalesce: return
        case .focus: opening = nil
        case .start(let request): opening = request
        }
        // SW1: a reused window drops its close animation for this order-in. Hide the first
        // frame until placement, and skip the entrance fade for keyboard opens (KB1).
        let fades = !PacemarkMotion.isKeyboardInitiated
        if opening != nil, let existing {
            existing.animationBehavior = .none
            existing.alphaValue = 0
        }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "settings")
        Self.settingsWindow?.hidesOnDeactivate = false
        NSApp.activate(ignoringOtherApps: true)
        if let opening {
            Self.settingsWindow?.alphaValue = 0
            Task { await Self.revealSettingsWhenReady(navigation: navigation, opening: opening, fading: fades) }
        } else {
            DispatchQueue.main.async { Self.placeSettingsWindowOnActiveScreen() }
        }
    }

    private static func revealSettingsWhenReady(navigation: SettingsNavigation, opening: UUID, fading: Bool) async {
        // macOS 15 can order the SwiftUI window on a later turn. Keep the opening request
        // active until it orders in and the entrance finishes, even if another link arrives.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while navigation.isOpening(opening) {
            if let window = settingsWindow, window.isVisible {
                window.hidesOnDeactivate = false
                window.alphaValue = 0
                placeSettingsWindowOnActiveScreen()
                reveal(window, fading: fading) {
                    navigation.finishOpening(opening)
                    if DemoCallouts.opensSettings { AppComposition.menuBarCallouts.startExamples() }
                }
                return
            }
            guard clock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard navigation.isOpening(opening) else { return }
        // If SwiftUI took longer than expected, let a later order-in show the window.
        settingsWindow?.alphaValue = 1
        settingsWindow?.animationBehavior = .utilityWindow
        navigation.finishOpening(opening)
    }

    private static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "settings" }
    }

    /// SW1: the entrance, then AppKit's utility-window fade for whichever way the user closes
    /// it (red button, ⌘W). The behavior only governs order-in and order-out, so setting it on
    /// a window that is already ordered in changes nothing about this entrance.
    private static func reveal(_ window: NSWindow, fading: Bool, completion: @escaping @MainActor () -> Void) {
        window.animationBehavior = .utilityWindow
        guard fading else {
            window.alphaValue = 1
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PacemarkMotion.windowInDuration
            context.timingFunction = PacemarkMotion.windowCurve
            window.animator().alphaValue = 1
        } completionHandler: {
            Task { @MainActor in completion() }
        }
    }

    /// Center the Settings window on the active screen (the one under the cursor). If the
    /// window is already showing on that screen, its current position is respected so a
    /// user's manual placement isn't yanked back to center on every re-open.
    private static func placeSettingsWindowOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let activeScreen, let window = settingsWindow else { return }

        if window.isVisible, activeScreen.frame.intersects(window.frame) { return }

        // Force the layout pass so SwiftUI has applied the Settings content's preferred size
        // before we read it. At open the window is briefly wider than its content, and reading
        // that transient frame centers ~50px off.
        window.layoutIfNeeded()
        let visible = activeScreen.visibleFrame
        let size = window.frame.size
        // Horizontally centered; nudged slightly above the vertical midpoint, matching the
        // weighting AppKit's own `NSWindow.center()` uses.
        let preferred = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2 + size.height * 0.05
        )
        // The window is fixed-width and only shrinks to 600pt tall, so on a short or narrow
        // screen the centered origin can push the title bar under the menu bar (or the edge
        // off-screen); clamping into `visibleFrame` is what keeps the traffic lights
        // reachable. The 5% upward weighting survives whenever it still fits.
        let origin = NSPoint(
            x: min(max(preferred.x, visible.minX), max(visible.minX, visible.maxX - size.width)),
            y: min(max(preferred.y, visible.minY), max(visible.minY, visible.maxY - size.height))
        )
        window.setFrameOrigin(origin)
    }
}

/// Launch guard for looping examples under the native menu bar.
enum DemoCallouts {
    static let flag = "--demo-callouts"
    static let bundleID = "org.pacemark.demo.callouts"

    static var opensSettings: Bool {
        Bundle.main.bundleIdentifier == bundleID && CommandLine.arguments.contains("--demo-callouts-in-settings")
    }

    enum Request: Equatable { case none, enabled, refused }

    static func request(arguments: [String], bundle: Bundle) -> Request {
        request(arguments: arguments, bundleID: bundle.bundleIdentifier,
                isAppBundle: bundle.bundleURL.pathExtension == "app")
    }

    static func request(arguments: [String], bundleID: String?, isAppBundle: Bool) -> Request {
        let requested = arguments.contains(flag)
        guard requested || bundleID == Self.bundleID else { return .none }
        guard requested, isAppBundle, !arguments.contains("--qa-display") else { return .refused }
        switch DemoFixture.scenarioRequest(arguments: arguments) {
        case .singleAccount, .multiAccount: return .enabled
        case .notRequested, .captured, .invalid: return .refused
        }
    }
}

struct AppBundleDescriptor {
    let identifier: String?
    let url: URL

    static var main: Self {
        Self(identifier: Bundle.main.bundleIdentifier, url: Bundle.main.bundleURL)
    }
}

/// Two copies of the bundle (the installed app plus a dev build, or a stray copy left in
/// Downloads) share one bundle ID, but LaunchServices treats them as different apps: tapping
/// a reminder launched `/Applications/Pacemark.app` while a workspace build was already
/// running (2026-09-30). Both copies then poll every CLI and post the same reminders, so the
/// copy already running keeps the menu bar and a later launch exits. `swift run` has no
/// bundle ID and is never blocked.
enum SingleInstance {
    static func otherRunningCopy() -> NSRunningApplication? {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return nil }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.processIdentifier != currentPID && !$0.isTerminated }
    }
}

/// Pins the process to `.accessory` at launch so it behaves as a pure menu-bar app —
/// no Dock icon, no app-switcher entry — even when run via `swift run` (which has no
/// `LSUIElement` Info.plist). This also makes the Settings-window activation path
/// identical in development and in the shipped bundle, so "does the window open and
/// close properly" can be verified with `swift run Pacemark`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settingsNavigation = SettingsNavigation()
    let statusItemMenu = StatusItemContextMenu()
    let separateItems = SeparateMenuBarItems()
    var openedCalloutDemoSettings = false
    private(set) var finishedLaunching = false
    static var startUsageStore: (() -> Void)?
    static var stopPolling: (@MainActor () -> Void)?
    static var stopDemo: (@MainActor () async -> Void)?
    /// P3/P4 §1: unsaved usage history is written before the process exits.
    static var flushUsageHistory: (@MainActor () async -> Void)?
    private let quitCleanup = QuitCleanup()
    private var isTerminating = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        finishedLaunching = true
        NotificationCenter.default.addObserver(self, selector: #selector(settingsClosing(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        FirstLaunchImport.showIfImported()
        Self.startUsageStore?()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusItemMenu.uninstall()
        if separateItems.isActive { separateItems.stop() }
        separateItems.stop()
    }

    @objc func settingsClosing(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.identifier?.rawValue == "settings" else { return }
        let closing = settingsNavigation.beginClosing()
        DispatchQueue.main.async {
            let settingsIsVisible = window.isVisible || NSApp.windows.contains {
                $0.isVisible && $0.identifier?.rawValue == "settings"
            }
            guard self.settingsNavigation.finishClosing(closing, windowIsVisible: settingsIsVisible) else { return }
            // A close can cancel the reveal before it restores the reused window.
            window.alphaValue = 1
            window.animationBehavior = .utilityWindow
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    static var reopenSettings: (@MainActor () -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let reopen = Self.reopenSettings else { return true }
        reopen()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        Self.stopPolling?()
        Self.stopPolling = nil
        CLIProcessGroups.shared.stopForTermination()
        let stopDemo = Self.stopDemo
        let flushUsageHistory = Self.flushUsageHistory
        Self.stopDemo = nil
        Self.flushUsageHistory = nil
        guard stopDemo != nil || flushUsageHistory != nil else { return .terminateNow }
        quitCleanup.start(cleanup: {
            await flushUsageHistory?()
            await stopDemo?()
        }, reply: {
            sender.reply(toApplicationShouldTerminate: true)
        })
        return .terminateLater
    }
}

/// Composition root (R13): the one place concrete providers are wired to the engine.
/// Adding a third provider is a one-line append here plus a card — no engine change.
enum AppComposition {
    private static let t3Installation = T3Installation()
    static let capturedDemoResult: Result<DemoCapture, Error>? = {
        guard case .captured(let path) = DemoFixture.scenarioRequest() else { return nil }
        return Result { try DevCaptureCommand.load(path: path) }
    }()
    static var capturedDemo: DemoCapture? { try? capturedDemoResult?.get() }

    static func isT3ClaudeAvailable() -> Bool {
        !usesInertAntigravity() && t3Installation.claudeInstanceName() != nil
    }

    struct SubscriptionProviderRegistration {
        let id: ProviderID
        /// KTD10 (2026-09-19 polling plan): the registry is read before any provider instance
        /// exists, so the capacity that truncates it lives here and must match the provider's.
        let accountCapacity: Int
        let factory: @MainActor (ProviderAccount, URL) -> any UsageProvider
    }

    private static let cursorUsageSource = CursorUsageCaptureCache(source: CursorUsageCLIProbe())

    /// KTD8: the one OpenCode read path per launch. Every OpenCode account, built-in and extra,
    /// shares this cache and the one client source under it, so the resolved executable and
    /// the version memo are shared and a user request joins a timer read of the same home.
    static let openCodeUsageSource = OpenCodeUsageCaptureCache(source: makeOpenCodeCLISource())

    /// The launches that must never start the OpenCode client: demo runs, the render and
    /// bench harnesses and the XCTest host. Their stores are fixtures or must not touch the
    /// user's real OpenCode home (a 1.x client writes to it even for `--version`).
    static func usesInertOpenCode(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        usesIsolatedServices(arguments: arguments, environment: environment)
    }

    /// KTD18: a DEBUG launch with `--opencode-executable <path>` reads extra accounts through
    /// that client; the built-in account always resolves the user's own (the router decides
    /// by home, below the cache). Release builds never read the flag.
    static func makeOpenCodeCLISource(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        buildAllowsOverride: Bool = OpenCodeLaunchArguments.buildAllowsExecutableOverride
    ) -> any OpenCodeUsageSource {
        guard !usesInertOpenCode(arguments: arguments, environment: environment) else {
            return InertOpenCodeUsageSource()
        }
        let standard = OpenCodeCLIUsageSource()
        guard let path = OpenCodeLaunchArguments.executableOverride(
            arguments: arguments,
            buildAllowsOverride: buildAllowsOverride
        ) else { return standard }
        return OpenCodeExecutableOverrideRouter(
            standard: standard,
            overridden: OpenCodeCLIUsageSource(resolveExecutable: { path })
        )
    }
    static let claudeExecutableLocator = CLIExecutableLocator.claude()

    /// The one Antigravity read path per launch. One source keeps the resolved path, the
    /// version memo and the sticky stops (a turn-spending answer, a sign-in prompt) for every
    /// provider instance the store builds.
    static let antigravityUsageSource = makeAntigravityCLISource()

    /// The launches that must never start `agy`: demo runs, the render and bench harnesses
    /// and the XCTest host. A signed-out `agy` opens a browser sign-in on any read.
    static func usesInertAntigravity(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        usesIsolatedServices(arguments: arguments, environment: environment)
    }

    static func isT3AntigravityAvailable() -> Bool {
        !usesInertAntigravity() && t3Installation.antigravity() != nil
    }

    static func makeAntigravityCLISource(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> any AntigravityUsageSource {
        guard !usesInertAntigravity(arguments: arguments, environment: environment) else {
            return InertAntigravityUsageSource()
        }
        let preferences = Preferences(defaults: launchDefaults)
        let resolver = AntigravityLaunchResolver(t3: t3Installation)
        return AntigravityCLIUsageSource(
            launchResolver: resolver, preference: { preferences.antigravitySourcePreference },
            memory: .preferences(preferences)
        )
    }

    /// The one UserDefaults domain a launch may read or write. `.standard` in the shipping
    /// app; an isolated suite under `--demo`, because the App shell and the store have to
    /// agree on it. They did not: `PacemarkApp.init` built `Preferences()` on `.standard`
    /// while the store took the demo suite, so a demo run wrote `appearancePreference`,
    /// `settingsPane`, `showMenuBarPercentage`, and `menuBarFillSource` into the user's real
    /// domain, and read its theme from whatever a previous `swift run` had left there
    /// (2026-09-03 / round-3 residual).
    nonisolated(unsafe) static let launchDefaults: UserDefaults = resolveLaunchDefaults()

    /// Preferences over `launchDefaults`. `Preferences` is a value wrapper around the
    /// defaults object, so every call site shares one domain regardless of instance.
    static var launchPreferences: Preferences { Preferences(defaults: launchDefaults) }

    /// KTD14 (2026-09-19 sign-in plan): the sign-out record over that same one domain,
    /// so the running app and `--probe-claude` read and write the same entries. An
    /// unbundled `swift run Pacemark` resolves `.standard` to a different domain than
    /// the app bundle, so the record is read from the built app's binary.
    static var signOutRecord: SignOutRecord { SignOutRecord(defaults: launchDefaults) }
    static var bankedResetAcknowledgements: BankedResetAcknowledgements {
        BankedResetAcknowledgements(defaults: launchDefaults)
    }

    @MainActor static let menuBarControlDefaults = launchDefaults

    /// `arguments` is injected so the demo isolation can be tested from a process that was
    /// not itself launched with `--demo`.
    static func resolveLaunchDefaults(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        standardDefaults: () -> UserDefaults = { .standard }
    ) -> UserDefaults {
        if arguments.contains("--qa-display") {
            let defaults = DemoMemoryDefaults()
            for key in [PopoverSummarySlot.firstKey, PopoverSummarySlot.secondKey] {
                if let value = QALaunch.argument("-" + key, in: arguments) { defaults.set(value, forKey: key) }
            }
            if DemoFixture.scenarioRequest(arguments: arguments).pinnedPaceDate != nil {
                MenuBarMeterControls.seedMenuBarDemo(defaults: defaults, showNumber: true)
            }
            return defaults
        }
        let request = DemoFixture.scenarioRequest(arguments: arguments)
        guard request != .notRequested || usesIsolatedServices(arguments: arguments, environment: environment)
                || arguments.contains("--render-menubar") else {
            let defaults = standardDefaults()
            Preferences(defaults: defaults).removeLegacySettingsPane()
            return defaults
        }
        if case .multiAccount = request {
            let defaults = DemoMemoryDefaults()
            if request == .multiAccount(.menubar) {
                MenuBarMeterControls.seedMenuBarDemo(defaults: defaults)
            } else if request.pinnedPaceDate != nil {
                MenuBarMeterControls.seedMenuBarDemo(defaults: defaults, showNumber: true)
            }
            return defaults
        }
        return DemoMemoryDefaults()
    }

    /// Ordered composition registry. Adding a provider extends this table; Settings,
    /// account management, polling, and presentation discover the resulting order from
    /// the store instead of maintaining parallel provider literals.
    @MainActor
    static var subscriptionProviderRegistry: [SubscriptionProviderRegistration] {
        [
            SubscriptionProviderRegistration(id: .claude, accountCapacity: AccountRegistry.testedEnvelope, factory: makeClaudeProvider),
            SubscriptionProviderRegistration(id: .codex, accountCapacity: AccountRegistry.testedEnvelope, factory: makeCodexProvider),
            SubscriptionProviderRegistration(id: .grok, accountCapacity: AccountRegistry.testedEnvelope, factory: makeGrokProvider),
            // Cursor has no config-home isolation, so it stays single-account (matches `CursorProvider.accountCapacity`).
            SubscriptionProviderRegistration(id: .cursor, accountCapacity: 1, factory: makeCursorProvider),
            // `agy` keeps one sign-in per Mac and isolating a second is unproven, so Antigravity
            // stays single-account (matches `AntigravityProvider.accountCapacity`).
            SubscriptionProviderRegistration(id: .antigravity, accountCapacity: 1, factory: makeAntigravityProvider),
            // A Pacemark-owned COPILOT_HOME never receives the session logs the meter reads, so
            // Copilot stays single-account (matches `CopilotProvider.accountCapacity`).
            SubscriptionProviderRegistration(id: .copilot, accountCapacity: 1, factory: makeCopilotProvider),
            // KTD10: each extra gets its own four XDG folders, so OpenCode carries the tested
            // envelope like Grok (matches `OpenCodeProvider.accountCapacity`).
            SubscriptionProviderRegistration(id: .opencode, accountCapacity: AccountRegistry.testedEnvelope, factory: makeOpenCodeProvider),
        ]
    }

    @MainActor
    static func store(
        preferences: Preferences = launchPreferences, demoController: LoadingDemoController? = nil,
        capturingDemo: Bool = false
    ) -> UsageStore {
        if let capturedDemo, let defaults = launchDefaults as? DemoMemoryDefaults {
            return capturedDemo.makeReplayStore(
                defaults: defaults, accountStorage: demoController?.accountStorage ?? DemoAccountStorage(),
                newAccountProvider: { [weak demoController] account in
                    demoController?.provider(for: account, needsSetup: true)
                        ?? DemoUsageProvider(id: account.providerID, displayName: account.providerID.displayName,
                                             snapshot: .pending(for: account.providerID), accountID: account.id)
                }
            )
        }
        if DemoFixture.isEnabled {
            // `--demo <scenario>` opts into the isolated multi-account preview; a bare `--demo`
            // keeps the single-account screenshot fixtures the marketing pipeline relies on.
            if case .multiAccount(let scenario) = DemoFixture.scenarioRequest() {
                return demoMultiAccountStore(scenario: scenario, controller: demoController)
            }
            return demoStore()
        }
        let codexDefaultHome = usesIsolatedServices() ? nil : CodexCLI.defaultHome()
        let registry = AccountRegistry(defaults: launchDefaults, codexDefaultHome: codexDefaultHome)
        let borrowedHomes: BorrowedHomeEnvironment?
        if let codexDefaultHome {
            let live = BorrowedHomeEnvironment.live(t3: t3Installation, codexDefaultHome: codexDefaultHome)
            registry.recordT3CodexScan(live.scanT3())
            borrowedHomes = live
        } else {
            borrowedHomes = nil
        }
        return UsageStore(
            providers: providers(registry: registry),
            apiSpendProviders: apiSpendProviders(credentials: settingsCredentialStore),
            preferences: preferences,
            accountRegistry: registry,
            borrowedHomes: borrowedHomes,
            providerFactory: { account in provider(for: account) },
            continuityCache: UsageContinuityCache(),
            defaultLoginRecords: makeDefaultLoginRecordStore(isDemo: DemoFixture.isEnabled),
            signOutRecord: signOutRecord,
            sessionReliabilityRecord: capturingDemo ? nil : makeSessionReliabilityRecord(),
            probeFailureRecord: capturingDemo || usesIsolatedServices() ? nil : ProbeFailureRecord(defaults: launchDefaults),
            bankedResetAcknowledgements: bankedResetAcknowledgements,
            notificationCoordinator: capturingDemo ? nil : makeNotificationCoordinator(
                poster: usesIsolatedServices() ? InertNotificationPoster() : menuBarCallouts,
                defaults: launchDefaults
            ),
            // P3/P4 R13.1: never in a capture (DemoCapture must not see it) or an isolated launch.
            usageHistory: capturingDemo ? nil : makeUsageHistoryStore(),
            warmUp: capturingDemo || usesInertWarmUp() ? WarmUpAutomation() : WarmUpAutomation(
                defaults: launchDefaults, sender: WarmUpCLISender(claudeLocator: claudeExecutableLocator, antigravity: antigravityUsageSource as? AntigravityCLIUsageSource)
            ),
            expiringResets: makeExpiringResetAutomation(capturingDemo: capturingDemo),
            consumeManualReset: makeManualResetConsumer(capturingDemo: capturingDemo),
            capturesAllAccounts: capturingDemo
        )
    }

    private static let liveManualReset: UsageStore.ManualResetConsumer = { account, key in
        await CodexManualResetTransport().consume(account: account, key: key)
    }

    static func makeManualResetConsumer(
        capturingDemo: Bool, arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: AppBundleDescriptor = .main
    ) -> UsageStore.ManualResetConsumer? {
        guard !capturingDemo, !usesIsolatedServices(arguments: arguments, environment: environment),
              !arguments.contains("--qa-display"), bundle.identifier == "com.kezaer.pacemark",
              bundle.url.pathExtension == "app" else { return nil }
        return liveManualReset
    }

    private static let fixtureManualReset: UsageStore.ManualResetConsumer = { _, _ in
        let delay = CommandLine.arguments.contains("--qa-reset-pending") ? 20 : 4
        try? await Task.sleep(for: .seconds(delay))
        return .failure(.transient("Fixture reset failure"))
    }

    @MainActor
    static func makeExpiringResetAutomation(
        capturingDemo: Bool, arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: AppBundleDescriptor = .main, allowsLive: Bool = releaseAllowsExpiringResets,
        live: () -> ExpiringResetAutomation = { ExpiringResetAutomation(transport: CodexExpiringResetTransport()) }
    ) -> ExpiringResetAutomation {
        guard allowsLive, !capturingDemo, !usesIsolatedServices(arguments: arguments, environment: environment),
              !arguments.contains("--qa-display"), bundle.identifier == "com.kezaer.pacemark",
              bundle.url.pathExtension == "app" else { return ExpiringResetAutomation() }
        return live()
    }

    private static var releaseAllowsExpiringResets: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }

    @MainActor
    private static func demoStore() -> UsageStore {
        let prefs = launchPreferences
        let meterStyle = demoMeterStyle()
        prefs.meterStyle = meterStyle
        prefs.accountLayout = demoAccountLayout()
        prefs.useEmailAsAccountName = ProcessInfo.processInfo.arguments.contains("--email-account-names")
        prefs.expandAccountsHorizontally = !ProcessInfo.processInfo.arguments.contains("--vertical-accounts")
        prefs.showMenuBarPercentage = true
        prefs.menuBarFillSource = .both            // show both Claude + Codex meters side by side in the menu bar
        prefs.setSurfaceEnabled(true, for: .anthropicAPI)   // API spend surfaces are off by default
        prefs.setSurfaceEnabled(true, for: .openAIAPI)
        prefs.setRenewalDate(DemoFixture.renewalDate(for: .claude), for: .claude)
        prefs.setRenewalDate(DemoFixture.renewalDate(for: .codex), for: .codex)
        return UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot),
            ],
            apiSpendProviders: [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpend),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpend),
            ],
            preferences: prefs,
            accountStorage: DemoAccountStorage(),
            defaultLoginRecords: DemoDefaultLoginRecordStore(),
            now: { DemoFixture.now },
            previewAccountLayout: prefs.accountLayout
        )
    }

    @MainActor
    static func demoMultiAccountStore(scenario: DemoFixture.MultiAccountScenario,
                                     controller: LoadingDemoController? = nil,
                                     defaults: UserDefaults? = nil) -> UsageStore {
        let prefsDefaults = defaults ?? launchDefaults
        let prefs = Preferences(defaults: prefsDefaults)
        let meterStyle = demoMeterStyle()
        prefs.meterStyle = meterStyle
        prefs.accountLayout = demoAccountLayout()
        prefs.useEmailAsAccountName = ProcessInfo.processInfo.arguments.contains("--email-account-names")
        prefs.expandAccountsHorizontally = !ProcessInfo.processInfo.arguments.contains("--vertical-accounts")
        prefs.showMenuBarPercentage = true
        prefs.menuBarFillSource = .both            // show both Claude + Codex meters in the menu bar
        if scenario == .menubar { DemoFixture.applyMenuBarDemoPreferences(to: prefs) }
        let paceDate = scenario.pinnedPaceDate
        if paceDate != nil { DemoFixture.applyPaceStatesPreferences(to: prefs) }
        if scenario == .paceColors { prefs.paceSettings = PaceSettings(colors: DemoFixture.customPaceColors) }
        if scenario == .paceSides { prefs.paceSettings = DemoFixture.asymmetricPaceSettings }
        // API spend surfaces are off by default, so enable exactly the ones this scenario
        // wires — derived from the providers rather than a hardcoded Claude/Codex pair, so
        // `spend-states`' xAI balance row is not silently filtered out of the card.
        let spendProviders = scenario == .loading ? (controller?.spendProviders() ?? demoSpendProviders(for: scenario)) : demoSpendProviders(for: scenario)
        for provider in spendProviders {
            if let surface = UsageSurface.api(for: provider.id) {
                prefs.setSurfaceEnabled(true, for: surface)
            }
        }

        let fixture = DemoFixture.multiFixture(for: scenario, includesLedgerDetails: prefs.accountLayout == .ledger)
        let continuityCache = UsageContinuityCache(defaults: prefsDefaults)
        for (key, snapshot) in fixture.continuitySnapshots {
            continuityCache.save(snapshot, for: key)
        }
        // Enable the subscription surface for every provider present in the scenario. Grok and
        // Cursor default OFF (upgrade-safety), so the four-provider scenario would otherwise
        // render only the Claude/Codex cards even though all four fixtures are wired.
        for providerID in Set(fixture.accounts.map(\.providerID)) {
            if let surface = UsageSurface.subscription(for: providerID) {
                prefs.setSurfaceEnabled(true, for: surface)
            }
        }
        // Demo account changes live only for the duration of this fixture.
        let registry = AccountRegistry(defaults: DemoMemoryDefaults())
        registry.seed(fixture.accounts)
        let factory: @MainActor (ProviderAccount) -> any UsageProvider = { [weak controller] account in
            if let controller { return controller.provider(for: account, needsSetup: true) }
            return DemoUsageProvider(
                id: account.providerID,
                displayName: account.providerID.displayName,
                snapshot: .pending(for: account.providerID),
                accountID: account.id
            )
        }
        let providers: [any UsageProvider]
        if scenario == .loading, let controller { providers = fixture.accounts.map { controller.provider(for: $0) } }
        else { providers = fixture.providers }
        let resetFixture = Bundle.main.bundleIdentifier == "org.pacemark.qa.fixture"
            && CommandLine.arguments.contains("--qa-use-reset")
        return UsageStore(
            providers: providers,
            apiSpendProviders: spendProviders,
            preferences: prefs,
            accounts: fixture.accounts,
            accountRegistry: registry,
            accountStorage: controller?.accountStorage ?? DemoAccountStorage(),
            providerFactory: factory,
            continuityCache: continuityCache,
            // Default-login U11: in memory, seeded from the fixture; never the user's
            // `defaultLoginRecords.v1`. Fixture providers carry no identity, so no reader runs.
            defaultLoginRecords: fixture.makeDefaultLoginRecordStore(),
            bankedResetAcknowledgements: BankedResetAcknowledgements(defaults: prefsDefaults),
            consumeManualReset: resetFixture ? fixtureManualReset : nil,
            now: { [clock = controller?.clock] in paceDate ?? clock?.now() ?? Date() },
            previewAccountLayout: prefs.accountLayout
        )
    }

    /// The spend rows a live preview scenario poses. Every other scenario keeps the two
    /// `.live` period-spend rows the demo has always shown; `spend-states` (S5A) is the one
    /// that exercises the card's other states, because nothing else in the tree ever renders
    /// a stale spend row or a `.balance` row. Cursor rides along last because it is the only
    /// spend provider with no `addCreditsURL`: its row is what proves the reserved-empty
    /// top-up slot keeps all four amounts on one right edge.
    static func demoSpendProviders(
        for scenario: DemoFixture.MultiAccountScenario
    ) -> [any APISpendProvider] {
        switch scenario {
        case .paceStates, .paceColors, .paceSides, .popoverWindows, .ledgerGroups, .ledgerSingleDetail, .ledgerSolo,
             .ledgerCardInsets, .ledgerChipCentering, .popoverSetup, .signIn, .grokSignInAgain, .signInT3, .empty:
            []
        case .spendStates:
            [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpendKeyRejected),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpend),
                DemoSpendProvider(id: .grok, displayName: "xAI API", snapshot: DemoFixture.xaiBalanceSpend),
                DemoSpendProvider(id: .cursor, displayName: "Cursor on-demand", snapshot: DemoFixture.cursorOnDemandSpend),
            ]
        // X5: the retained-figure counterpart — a rejected key that still shows its last
        // total (so the column and the glyph-less top-up slot hold) beside a retryable stale
        // row. `spend-states` poses the nil-amount collapse; one row cannot show both.
        case .spendRetained:
            [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpendKeyRejectedRetained),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpendStaleRetained),
                DemoSpendProvider(id: .grok, displayName: "xAI API", snapshot: DemoFixture.xaiBalanceSpend),
                DemoSpendProvider(id: .cursor, displayName: "Cursor on-demand", snapshot: DemoFixture.cursorOnDemandSpend),
            ]
        default:
            [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpend),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpend),
            ]
        }
    }

    /// Demo-only launch override. An absent flag always reseeds the landed default so a
    /// previous demo run cannot change a later capture; Entry rejects malformed tokens.
    static func demoMeterStyle(arguments: [String] = CommandLine.arguments) -> MeterStyle {
        guard let index = arguments.firstIndex(of: "--meter-style"),
              arguments.indices.contains(index + 1),
              let style = MeterStyle(launchToken: arguments[index + 1])
        else { return .default }
        return style
    }


    /// `--account-title-ink <neutral|brand>`, the review seam for `AccountTitleInk.brand`.
    /// Reseeds the landed default when absent for the same reason `demoMeterStyle` does.
    static func demoAccountTitleInk(arguments: [String] = CommandLine.arguments) -> AccountTitleInk {
        guard let index = arguments.firstIndex(of: "--account-title-ink"),
              arguments.indices.contains(index + 1),
              let ink = AccountTitleInk(rawValue: arguments[index + 1])
        else { return .neutral }
        return ink
    }

    /// `--account-layout <standard|compact|ledger>`, reseeding Ledger when absent or malformed so
    /// one capture cannot leak into the next.
    static func demoAccountLayout(arguments: [String] = CommandLine.arguments) -> AccountLayout {
        guard let index = arguments.firstIndex(of: "--account-layout"),
              arguments.indices.contains(index + 1),
              let layout = AccountLayout(rawValue: arguments[index + 1])
        else { return .ledger }
        return layout
    }

    /// One provider instance per configured account, in registry order (built-in first).
    @MainActor
    private static func providers(registry: AccountRegistry) -> [any UsageProvider] {
        subscriptionProviderRegistry.flatMap { registration in
            registry.accounts(for: registration.id, capacity: registration.accountCapacity)
                .map { provider(for: $0) }
        }
    }

    /// The concrete provider for one account. Built-in accounts read the CLI's default
    /// config (`~/.claude` / `~/.codex` / `~/.grok` / `~/.local/share/opencode`) exactly as
    /// before; extra accounts route the same paths at their Pacemark-owned config home
    /// (`CLAUDE_CONFIG_DIR` / `CODEX_HOME` / `GROK_HOME` / the four OpenCode XDG folders) that
    /// the user signed into via the official CLI.
    @MainActor
    static func provider(
        for account: ProviderAccount,
        builtInClaudeWorkspace: URL = ClaudeUsageWorkspace.defaultDirectoryURL
    ) -> any UsageProvider {
        guard let registration = subscriptionProviderRegistry.first(where: { $0.id == account.providerID }) else {
            return UnavailableAccountProvider(account: account)
        }
        return registration.factory(account, builtInClaudeWorkspace)
    }

    @MainActor
    private static func makeCodexProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace _: URL
    ) -> any UsageProvider {
        guard let home = ProviderAccountConfiguration.make(for: account).codexHome else {
            return UnavailableAccountProvider(account: account)
        }
        return CodexAppServerProvider(accountID: account.id, home: home)
    }

    @MainActor
    private static func makeClaudeProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace: URL
    ) -> any UsageProvider {
        let configuration = ProviderAccountConfiguration.make(
            for: account,
            builtInClaudeWorkspace: builtInClaudeWorkspace
        )
        guard let workspace = configuration.claudeWorkspaceDirectory else {
            return UnavailableAccountProvider(account: account)
        }
        // Provider configuration describes the path but deliberately has no file-system
        // side effects. Provision it before the PTY receives it as its working directory.
        guard (try? ClaudeUsageWorkspace.ensureDirectory(at: workspace)) != nil else {
            return UnavailableAccountProvider(account: account)
        }
        guard !account.isBuiltIn else {
            return ClaudeProvider(
                source: ClaudeUsageCLIProbe(
                    locator: claudeExecutableLocator,
                    workingDirectory: workspace.path
                ),
                emailSource: claudeIdentityReader(configDirectory: nil)
            )
        }
        guard let configDirectory = configuration.claudeConfigDirectory else {
            return UnavailableAccountProvider(account: account)
        }
        return ClaudeProvider(
            source: ClaudeUsageCLIProbe(
                locator: claudeExecutableLocator,
                workingDirectory: workspace.path,
                environmentOverrides: ["CLAUDE_CONFIG_DIR": configDirectory.path]
            ),
            accountID: account.id,
            emailSource: claudeIdentityReader(configDirectory: configDirectory)
        )
    }

    /// Default-login plan U2: the `.claude.json` reader for one Claude row. The built-in
    /// row (`configDirectory` nil) reads `~/.claude.json`; an extra reads the root of the
    /// same `CLAUDE_CONFIG_DIR` its probe is handed, so each row reads its own file. Demo,
    /// render, bench and XCTest-host launches get no reader and read no file.
    static func claudeIdentityReader(
        configDirectory: URL?,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (any ClaudeAccountEmailReading)? {
        guard !usesIsolatedServices(arguments: arguments, environment: environment) else { return nil }
        return ClaudeAccountEmailFileReader(configDirectory: configDirectory)
    }

    @MainActor
    private static func makeGrokProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace _: URL
    ) -> any UsageProvider {
        let configuration = ProviderAccountConfiguration.make(for: account)
        let overrides = configuration.grokHomeDirectory.map { ["GROK_HOME": $0.path] } ?? [:]
        return GrokProvider(cli: GrokACPUsageSource(environmentOverrides: overrides), accountID: account.id)
    }

    /// KTD10: the built-in account reads the default home (all four XDG variables unset); an
    /// extra reads only its own `…/Accounts/opencode/<id>/` folders. `OpenCodeProvider.home` has
    /// no default, so an extra can never fall back to the built-in home.
    @MainActor
    private static func makeOpenCodeProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace _: URL
    ) -> any UsageProvider {
        guard let home = ProviderAccountConfiguration.make(for: account).opencodeHome else {
            return UnavailableAccountProvider(account: account)
        }
        return OpenCodeProvider(source: openCodeUsageSource, accountID: account.id, home: home)
    }

    @MainActor
    private static func makeCursorProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace _: URL
    ) -> any UsageProvider {
        guard account.isBuiltIn else { return UnavailableAccountProvider(account: account) }
        return CursorProvider(source: cursorUsageSource, emailSource: CursorStatusEmailProbe())
    }

    /// One ledger for the launch: its per-file memo is what keeps polls from rereading
    /// unchanged session logs (KTD10).
    private static let copilotLedger = CopilotUsageLedger(
        copilotHome: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".copilot", isDirectory: true)
    )
    private static let copilotStatusSource = CopilotStatusSource()

    @MainActor
    private static func makeCopilotProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace _: URL
    ) -> any UsageProvider {
        guard account.isBuiltIn else { return UnavailableAccountProvider(account: account) }
        return CopilotProvider(
            statusSource: copilotStatusSource,
            ledger: copilotLedger,
            loginMemory: UserDefaultsCopilotLoginMemory(defaults: launchDefaults)
        )
    }

    @MainActor
    private static func makeAntigravityProvider(
        account: ProviderAccount,
        builtInClaudeWorkspace _: URL
    ) -> any UsageProvider {
        guard account.isBuiltIn else { return UnavailableAccountProvider(account: account) }
        return AntigravityProvider(source: antigravityUsageSource)
    }

    private static func apiSpendProviders(credentials: CredentialStore) -> [any APISpendProvider] {
        [
            AnthropicAPISpendProvider(credentials: credentials),
            OpenAIAPISpendProvider(credentials: credentials),
            XAIAPISpendProvider(credentials: credentials),
            CursorOnDemandSpendProvider(source: cursorUsageSource),
        ]
    }

    static func isTestHost(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
    }

    static let settingsCredentialStore = makeSettingsCredentialStore(isDemo: usesIsolatedServices())

    @MainActor static let menuBarCallouts = MenuBarCalloutController()

    /// Fix round 1 (A1): the production notification coordinator. Every ledger, the pace
    /// coach's decision state included, persists in the launch defaults.
    @MainActor
    static func makeNotificationCoordinator(poster: any NotificationPosting, defaults: UserDefaults) -> NotificationCoordinator {
        NotificationCoordinator(poster: poster, defaults: defaults)
    }

    static func usesIsolatedServices(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        arguments.contains("--demo")
            || arguments.contains("--render-popover")
            || arguments.contains("--render-loading-preview")
            || arguments.contains("--bench-ui")
            || arguments.contains(PaceReplayCommand.flag)
            || arguments.contains(Entry.dumpFailuresFlag)
            || isTestHost(environment: environment)
    }

    /// Feedback plan R8: the same launches that never touch iCloud also never read CLI
    /// versions or open a GitHub issue draft.
    static func usesInertFeedback(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        usesIsolatedServices(arguments: arguments, environment: environment)
    }

    static func usesInertWarmUp(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        usesIsolatedServices(arguments: arguments, environment: environment)
    }

    /// P3/P4 package 1: the one usage history per launch, at
    /// `~/Library/Application Support/Pacemark/usage-history.v1.bin`. Demo, render, bench,
    /// replay and XCTest-host launches keep none, so they read and write no history file.
    @MainActor
    static func makeUsageHistoryStore(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        persistence: () -> (any UsageHistoryPersisting)? = { FileUsageHistoryPersistence.standard() }
    ) -> UsageHistoryStore? {
        guard !usesIsolatedServices(arguments: arguments, environment: environment),
              DemoFixture.scenarioRequest(arguments: arguments) == .notRequested,
              let persistence = persistence()
        else { return nil }
        return UsageHistoryStore(persistence: persistence)
    }

    /// The SystemWake seam's one observer per launch.
    @MainActor static let systemWakeObserver = SystemWakeObserver()

    @MainActor
    static func makeSessionReliabilityRecord(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = launchDefaults
    ) -> SessionReliabilityRecord? {
        guard !usesIsolatedServices(arguments: arguments, environment: environment) else { return nil }
        return SessionReliabilityRecord(defaults: defaults)
    }


}


private struct UnavailableAccountProvider: UsageProvider {
    let id: ProviderID
    let accountID: AccountID
    let displayName: String

    init(account: ProviderAccount) {
        id = account.providerID
        accountID = account.id
        displayName = account.providerID.raw.capitalized
    }

    func fetchSnapshot() async -> UsageSnapshot {
        .stale(for: id, reason: .transient("This provider is not available in this Pacemark build"))
    }
}

/// `--probe-opencode` turns its one capture into a snapshot without a second spawn.
private struct CapturedOpenCodeUsageSource: OpenCodeUsageSource {
    let capture: OpenCodeCapture
    func capture(home _: OpenCodeAccountHome) async -> OpenCodeCapture { capture }
}

/// `--probe-antigravity` turns its one capture into a snapshot without a second spawn.
private struct CapturedAntigravityUsageSource: AntigravityUsageSource {
    let capture: AntigravityCapture
    func capture() async -> AntigravityCapture { capture }
}

/// What an inert launch (`AppComposition.usesInertAntigravity`) reads instead of `agy`. No
/// process is started; the row simply stays "will retry".
struct InertAntigravityUsageSource: AntigravityUsageSource {
    func capture() async -> AntigravityCapture { .failed(.transient(.spawnFailed)) }
}

/// What an inert launch (`AppComposition.usesInertOpenCode`) reads instead of the client. No
/// process is started; the row simply stays "will retry".
struct InertOpenCodeUsageSource: OpenCodeUsageSource {
    func capture(home _: OpenCodeAccountHome) async -> OpenCodeCapture { .failed(.transient(.spawnFailed)) }
}

/// Diagnostic-only key store: serves one in-memory key for one provider so `--probe-spend`
/// can validate a raw management key without persisting it to the Keychain. Save/delete are
/// intentionally unsupported — the probe never writes.
private struct SingleAPIKeyStore: APIKeyStoring {
    let key: String
    let provider: APIKeyProvider

    func hasAPIKey(for provider: APIKeyProvider) throws -> Bool { provider == self.provider }

    func readAPIKey(for provider: APIKeyProvider) throws -> String {
        guard provider == self.provider else { throw CredentialError.notLoggedIn }
        return key
    }

    func saveAPIKey(_ key: String, for provider: APIKeyProvider) throws {
        throw CredentialError.notLoggedIn
    }

    func deleteAPIKey(for provider: APIKeyProvider) throws {
        throw CredentialError.notLoggedIn
    }
}

/// Fixture-only AppKit entry point. No SwiftUI app scenes or status item are constructed.
private enum QALaunch {
    private final class CapturePanel: NSPanel {
        override var canBecomeKey: Bool { CommandLine.arguments.contains("--qa-key") }
        override var canBecomeMain: Bool { false }

        override func beginSheet(
            _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
        ) {
            sheetWindow.hidesOnDeactivate = false
            super.beginSheet(sheetWindow, completionHandler: handler)
        }
    }

    static func argument(_ name: String, in arguments: [String] = CommandLine.arguments) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.dropFirst($0 + 1).first }
    }

    private struct PaceStatusComparison: View {
        let date: Date
        let paceTolerance: PaceTolerance
        let paceColors: PaceColors
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let kind = WindowKind.fiveHour
            let window = UsageWindow(kind: kind, utilization: 75, resetsAt: date.addingTimeInterval(9_000))
            // R7: through the shared eligibility, like every meter.
            let pace = PaceEligibility.pace(for: window, now: date, paceTolerance: paceTolerance)
            let reading = UsageMeterReading(window: window)
            PDSCard("Pace and status", accessory: { EmptyView() }) {
                VStack(alignment: .leading, spacing: PDS.Space.m) {
                    HStack(spacing: PDS.Space.s) {
                        LedgerPaceBar(remaining: reading.fraction(for: .remaining), pace: pace,
                                      severity: reading.severity ?? .healthy)
                        Text("\(reading.roundedPercentage(for: .remaining) ?? 0)%")
                            .font(PopoverLedgerType.value)
                            .foregroundStyle(LedgerInk.usage(pace, fallback: reading.severity, scheme: scheme,
                                                             paceColors: paceColors))
                        if let tier = pace?.tier { PDSHelpText(tier.label) }
                    }
                    if let limit = UsageLimitSentence(snapshot: DemoFixture.opencodeLimitedSnapshot, now: date) {
                        StatusSentence(text: limit.text, severity: .critical, indented: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, PDS.Space.s)
                // Leave room for StatusSentence's optical leading adjustment.
                .padding(.horizontal, PDS.Space.xs)
            }
            .frame(width: CGFloat(LedgerMetrics.columns.columnWidth))
            .padding(PDS.Space.s)
            .environment(\.paceColors, paceColors)
            // Compare the two production inks on a controlled plate in each appearance.
            .background(scheme == .dark ? Color.black : .white)
        }
    }

    private struct OverflowStatus: View {
        private enum Room { case full, compact, none }
        static let size = NSSize(width: 640, height: 94)

        let store: UsageStore
        let monitor: MenuBarOverflowMonitor
        let dark: Bool
        let sixMeters: Bool
        @State private var room: Room = .full

        var body: some View {
            VStack(alignment: .trailing, spacing: PDS.Space.s) {
                MenuBarStatusLabel(store: store, appearanceOverride: dark).fixedSize()
                HStack(spacing: PDS.Space.s) {
                    Button(sixMeters ? "Limit room" : "Fit only the compact meter") { room = .compact }
                    Button("Hide all meters") { room = .none }
                    Button("Restore room") { room = .full }
                }
            }
            .padding(PDS.Space.m)
            // Keep the inactive fixture panel the same size across all three states.
            .frame(width: Self.size.width, height: Self.size.height, alignment: .trailing)
            .background(dark ? Color(white: 0.13) : Color(white: 0.91))
            .environment(\.menuBarOverflow, monitor)
            .defaultAppStorage(AppComposition.launchDefaults)
            .task(id: room) {
                // The virtual display has no system menu bar. Feed the production controller
                // the same placements the native probe would see, including failed compact.
                let capacity: CGFloat = 240
                for _ in 0..<18 {
                    guard !Task.isCancelled else { return }
                    let sample: MenuBarOverflowPolicy.Sample = switch room {
                    case .full: .init(.visible, availableWidth: 900)
                    case .compact:
                        if sixMeters {
                            monitor.displayedWidth <= capacity ? .init(.visible, availableWidth: capacity) : .init(.hidden)
                        } else {
                            monitor.presentation.usesCompactStrip ? .init(.visible, availableWidth: 140) : .init(.hidden)
                        }
                    case .none: .init(.hidden)
                    }
                    monitor.updatePlacement(sample, at: ProcessInfo.processInfo.systemUptime)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
    }

    @MainActor static func run() {
        guard Bundle.main.bundleIdentifier == "org.pacemark.qa.fixture" else { exit(64) }
        if AppComposition.isTestHost(), DemoFixture.isEnabled {
            // A re-identified XCTest host runs the app tests with their own windows and fixtures.
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.run()
            return
        }
        guard let id = argument("--qa-display").flatMap(UInt32.init),
              id != CGMainDisplayID(), CGDisplayModelNumber(id) == 0x5141,
              CGDisplayVendorNumber(id) == 0xf0f0, CGDisplayIsInMirrorSet(id) == 0,
              let scale = argument("--qa-scale").flatMap(Int.init), [1, 2].contains(scale),
              let screen = NSScreen.screens.first(where: { ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == id }),
              screen.backingScaleFactor == CGFloat(scale)
        else { exit(64) }
        let widthStep = argument("--qa-width-step").flatMap(Int.init) ?? 0
        guard (-1...1).contains(widthStep) else { exit(64) }
        let widthDelta = CGFloat(widthStep) / CGFloat(scale)
        let popoverWidth: CGFloat?
        if let rawWidth = argument("--qa-popover-width") {
            guard let width = Int(rawWidth),
                  [LedgerMetrics.width(for: 1), LedgerMetrics.width(for: 2)].contains(CGFloat(width)) else { exit(64) }
            popoverWidth = CGFloat(width) + widthDelta
        } else {
            popoverWidth = nil
        }
        switch DemoFixture.scenarioRequest() {
        case .singleAccount, .multiAccount: break
        default: exit(64)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let fixtureDate = DemoFixture.now
        let controller = LoadingDemoController(loading: DemoFixture.scenarioRequest() == .multiAccount(.loading),
                                               clock: LoadingDemoClock(pinned: fixtureDate))
        let preferences = AppComposition.launchPreferences
        let orderFixture = CommandLine.arguments.contains("--qa-provider-reorder")
            ? Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "fixture-home/provider-order.plist") : nil
        let demoDefaults = AppComposition.launchDefaults as? DemoMemoryDefaults
        if let orderFixture, let data = try? Data(contentsOf: orderFixture),
           let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            demoDefaults?.setPersistentDomain(values, forName: "provider-order-fixture")
        }
        let saveProviderOrder: (() -> Void)? = orderFixture.map { destination in
            {
                guard let demoDefaults else { return }
                do {
                    let data = try PropertyListSerialization.data(fromPropertyList: demoDefaults.dictionaryRepresentation(),
                                                                  format: .binary, options: 0)
                    try data.write(to: destination, options: .atomic)
                } catch {
                    FileHandle.standardError.write(Data("Could not save QA provider order: \(error.localizedDescription)\n".utf8))
                }
            }
        }
        let sixMeters = CommandLine.arguments.contains("--qa-six-meter-strip")
        let overflow = CommandLine.arguments.contains("--qa-menu-bar-overflow") || sixMeters ? MenuBarOverflowMonitor() : nil
        let store: UsageStore
        if CommandLine.arguments.contains("--qa-real-shape") {
            let home = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixture-home")
            do {
                store = try RealShapeFixture(
                    home: home, layoutMerge: argument("--qa-accounts-layout").flatMap(RealShapeFixture.LayoutMerge.init)
                ).store(preferences: preferences, now: fixtureDate)
            } catch {
                exit(EX_IOERR)
            }
        } else if sixMeters {
            store = MenuBarRenderHarness.sixMeterStore(preferences: preferences)
        } else if overflow != nil {
            let all = DemoFixture.settledEnvelopePairs()
            let pairs = [ProviderID.claude, .codex, .grok, .cursor].flatMap { provider in
                all.filter { $0.account.providerID == provider }.prefix(provider == .cursor ? 1 : 4)
            }
            let providers = pairs.map { pair -> any UsageProvider in
                guard pair.account.providerID == .grok, pair.account.isBuiltIn else { return pair.provider }
                return DemoUsageProvider(id: .grok, displayName: "Grok",
                                         snapshot: .stale(for: .grok, reason: .providerSetup(.grokAuthAbsent)),
                                         accountID: pair.account.id)
            }
            for surface in [UsageSurface.claudeSubscription, .codexSubscription, .grokSubscription, .cursorSubscription] {
                preferences.setSurfaceEnabled(true, for: surface)
            }
            preferences.menuBarMeterSelection = .init(items: pairs.enumerated().map { index, pair in
                .init(account: pair.account.key, label: "Meter \(index + 1)")
            })
            store = UsageStore(providers: providers, preferences: preferences, accounts: pairs.map(\.account),
                               now: { fixtureDate })
            store.showMenuBarLabels = true
        } else if argument("--pane") == SettingsPane.warmUp.rawValue && DemoFixture.scenarioRequest() == .multiAccount(.menubar) {
            store = MenuBarRenderHarness.fixtureStore(
                preferences: preferences, warmUpSample: true, review: CommandLine.arguments.contains("--qa-paused-controls")
            )
        } else if CommandLine.arguments.contains("--qa-t3-codex-homes") {
            let home = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixture-home")
            let t3 = T3Installation(userHome: home, accountsBase: home.appendingPathComponent("Pacemark/Accounts"))
            let borrowed = BorrowedHomeEnvironment.live(t3: t3)
            let defaults = DemoMemoryDefaults()
            let registry = AccountRegistry(defaults: defaults,
                                           codexDefaultHome: CodexCLI.defaultHome(userHome: home, configuredHome: nil))
            registry.recordT3CodexScan(borrowed.scanT3())
            let accounts = registry.accounts(for: .codex)
            let factory: @MainActor (ProviderAccount) -> any UsageProvider = { account in
                let snapshot: UsageSnapshot = account.label == "Local"
                    ? .stale(for: .codex, reason: .providerSetup(.codexSignedOutInT3)) : DemoFixture.codexSnapshot
                return DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: snapshot,
                                  accountID: account.id)
            }
            store = UsageStore(
                providers: accounts.map(factory), preferences: preferences, accounts: accounts,
                accountRegistry: registry, accountStorage: DemoAccountStorage(), borrowedHomes: borrowed,
                providerFactory: factory, now: { fixtureDate }
            )
        } else {
            store = AppComposition.store(preferences: preferences, demoController: controller)
        }
        if let pose = argument("--qa-labels") {
            for (index, row) in store.menuBarMeterRows.filter(\.isShown).enumerated() {
                let label = pose == "wide" ? "WWWWWWWW" : DemoFixture.qaMenuBarCaption(pose: pose, index: index)
                store.setMeterLabel(label, for: row)
            }
            store.showMenuBarLabels = pose != "off"
        }
        if let count = argument("--qa-meter-count").flatMap(Int.init) {
            for row in store.menuBarMeterRows.filter(\.isShown).dropFirst(count) {
                store.setMenuBarShown(false, for: row)
            }
        }
        if CommandLine.arguments.contains("--qa-stress-identities") {
            let identities = ["Personal research and development", "Ερευνητική ομάδα · example.test",
                              "مختبر الأبحاث · research.example.test", "研究開発チーム · 李明"]
            for (index, row) in store.menuBarMeterRows.filter(\.isShown).enumerated() {
                store.renameAccount(row.key, to: identities[index % identities.count])
            }
        }
        if let tuning = argument("--qa-meter-tuning"), let demoDefaults {
            let values = tuning.split(separator: ",").map(String.init)
            guard values.count == 7, let icon = Int(values[0]), let stroke = Double(values[5]),
                  let mark = Double(values[6]), MenuBarMeterTuning.IconSize(rawValue: icon) != nil,
                  MenuBarMeterTuning.TextSize(rawValue: values[1]) != nil,
                  MenuBarMeterTuning.LabelWeight(rawValue: values[2]) != nil,
                  ["0", "1"].contains(values[3]), ["0", "1"].contains(values[4]),
                  MenuBarMeterTuning.ringWidths.contains(stroke), MenuBarMeterTuning.markScales.contains(mark)
            else { exit(64) }
            demoDefaults.set(icon, forKey: "t3.menuBar.iconSize")
            demoDefaults.set(values[1], forKey: "t3.menuBar.textSize")
            demoDefaults.set(values[2], forKey: "t3.menuBar.labelWeight")
            demoDefaults.set(values[3] == "1", forKey: "t3.menuBar.showNumber")
            demoDefaults.set(values[4] == "1", forKey: "t3.menuBar.showPaceTick")
            demoDefaults.set(stroke, forKey: "t3.menuBar.ringLineWidth")
            demoDefaults.set(mark, forKey: "t3.menuBar.markScale")
        }
        if let pose = argument("--qa-popover-hidden-windows"),
           DemoFixture.scenarioRequest() == .multiAccount(.popoverWindows) {
            let key = AccountKey(providerID: pose == "codex-main" ? .codex : .claude, accountID: .primary)
            let hidden: [WindowKind] = switch pose {
            case "fable": [.other("Weekly (Fable)")]
            case "claude": [.fiveHour, .weekly, .other("Weekly (Fable)")]
            case "codex-main": [.weekly]
            default: []
            }
            for kind in hidden { store.setPopoverWindowShown(false, for: key, windowID: kind.persistentID) }
        }
        if CommandLine.arguments.contains("--qa-reminders-enabled") {
            store.setUseItUpRemindersEnabled(true)
        }
        if CommandLine.arguments.contains("--qa-paused-controls"),
           argument("--pane") == SettingsPane.expiringResets.rawValue {
            store.setSurfaceEnabled(false, for: .codexSubscription)
            store.setExpiringResetsEnabled(true)
        }
        controller.configure(store: store)
        let dark = argument("--appearance") == "dark"
        let increasedContrast = CommandLine.arguments.contains("--qa-increase-contrast")
        #if !DEBUG
        if increasedContrast {
            FileHandle.standardError.write(Data("Increase Contrast QA requires a debug app bundle.\n".utf8))
            exit(64)
        }
        #endif
        let appearanceName: NSAppearance.Name = switch (dark, increasedContrast) {
        case (true, true): .accessibilityHighContrastDarkAqua
        case (false, true): .accessibilityHighContrastAqua
        case (true, false): .darkAqua
        case (false, false): .aqua
        }
        let appearance = NSAppearance(named: appearanceName)
        if increasedContrast { app.appearance = appearance }
        if let pose = argument("--qa-callout") {
            runCallout(pose, store: store, screen: screen, displayID: id,
                       date: fixtureDate, appearance: appearance, dark: dark)
            return
        }

        let callouts = MenuBarCalloutController(environment: .init(date: { fixtureDate }))
        let showPopover = CommandLine.arguments.contains("--popover")
        let shadowPad = showPopover
            ? PopoverShadowWindow.Style(settings: PopoverTuningModel.shared.surface, cornerRadius: 0).pad : 0
        let fixtureBounds = screen.frame.insetBy(dx: shadowPad, dy: shadowPad)
        let fixtureOrigin = NSPoint(x: fixtureBounds.minX + PDS.Space.l, y: fixtureBounds.maxY - PDS.Space.l)
        let panel: NSPanel
        if CommandLine.arguments.contains("--qa-separate-menu-bar-items") { store.separateMenuBarItems = true }
        let meterPrototype = argument("--qa-separate-meter-popover").flatMap(Int.init)
        let meterPrototypeAnchor = meterPrototype.map { index in
            CGRect(x: screen.frame.minX + (index == 0 ? 224 : 816), y: screen.frame.maxY - 94,
                   width: 50, height: 30)
        }
        let meterPrototypeStatus = meterPrototypeAnchor.map { anchor in
            let status = CapturePanel(contentRect: anchor, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: true)
            let renderer = MenuBarGaugeRenderer(
                palette: .init(isDarkMenuBar: dark, increasedContrast: increasedContrast, paceColors: store.paceColors),
                tuning: .defaults
            )
            let meters = store.menuBarMeters(at: fixtureDate)
            let index = (meterPrototype ?? 0) == 0 ? 0 : min(1, meters.count - 1)
            let selected = meters.indices.contains(index) ? [meters[index]] : []
            let image = renderer.image(meters: selected, layout: renderer.uniformRingLayout(meters: meters))
            status.contentView = NSHostingView(rootView: Image(nsImage: image))
            status.setFrame(anchor, display: false)
            status.appearance = appearance
            status.backgroundColor = dark ? .black : .white
            status.hasShadow = false
            status.title = "QA Status"
            return status
        }
        if CommandLine.arguments.contains("--qa-pace-status-comparison") {
            let comparison = PaceStatusComparison(date: fixtureDate, paceTolerance: store.paceTolerance,
                                                  paceColors: store.paceColors)
            let host = NSHostingController(rootView: comparison)
            panel = CapturePanel(contentViewController: host)
            panel.styleMask = [.borderless, .nonactivatingPanel]
            panel.title = "QA Popover"
        } else if CommandLine.arguments.contains("--status-item") {
            // The virtual display has no system status bar. Model its button inset around the production label.
            let view = MenuBarStatusLabel(store: store, appearanceOverride: dark)
                .defaultAppStorage(AppComposition.launchDefaults)
                .qaIncreasedContrast(increasedContrast)
                .padding(.horizontal, MenuBarGaugeRenderer.meterGap / 2)
                .background {
                    if DemoFixture.scenarioRequest().pinnedPaceDate == nil {
                        Capsule().fill(.selection.opacity(0.3))
                    }
                }
                .padding(PDS.Space.s)
            panel = CapturePanel(contentViewController: NSHostingController(rootView: view))
            panel.styleMask = [.borderless, .nonactivatingPanel]
            panel.title = "QA Status"
        } else if let pose = argument("--qa-import-notice") {
            let view = PacemarkImportNotice(running: pose == "running", loginChoice: ImportLoginChoice()) { _ in }
            panel = CapturePanel(contentViewController: NSHostingController(rootView: view))
            panel.styleMask = [.borderless, .nonactivatingPanel]
            panel.title = "QA Import"
        } else if CommandLine.arguments.contains("--gallery") {
            let view = PDSGallery().frame(width: 660, height: 860)
            panel = CapturePanel(contentViewController: NSHostingController(rootView: view))
            panel.styleMask = [.borderless, .nonactivatingPanel]
            panel.title = "QA Gallery"
        } else if showPopover {
            let shortHeight: CGFloat? = if CommandLine.arguments.contains("--qa-short-popover") {
                180
            } else if CommandLine.arguments.contains("--qa-minimum-popover-height") {
                PopoverCardMetrics.verticalCardsHeightMin
            } else {
                nil
            }
            if let anchor = meterPrototypeAnchor {
                let root = PopoverView(store: store, onOpenSettings: { _ in })
                    .environment(\.loadingDate, fixtureDate)
                    .defaultAppStorage(AppComposition.launchDefaults)
                panel = SeparateMeterPopoverPanel(anchor: anchor, availableFrame: fixtureBounds,
                                                  rootView: root)
            } else {
                panel = PopoverTuningModel.pinnedPanel(store: store, fixtureDate: fixtureDate,
                    qaIncreasedContrast: increasedContrast, qaHeight: shortHeight,
                    qaMaximumHeight: fixtureOrigin.y - fixtureBounds.minY,
                    qaReduceMotion: CommandLine.arguments.contains("--qa-reduce-motion"), qaSaveOrder: saveProviderOrder,
                    qaWidth: popoverWidth)
            }
            panel.title = "QA Popover"
        } else {
            guard let pane = SettingsPane(rawValue: argument("--pane") ?? SettingsPane.general.rawValue) else { exit(64) }
            let navigation = SettingsNavigation(pane: pane)
            let credentialStore = if pane == .apiSpend && DemoFixture.scenarioRequest() == .multiAccount(.spendStates) {
                CredentialStore(apiKeyStore: PopoverRenderHarness.SettingsRenderKeyStore(hasSavedKey: true))
            } else {
                AppComposition.settingsCredentialStore
            }
            let view = SettingsView(store: store, navigation: navigation,
                softwareUpdates: SoftwareUpdateController(enabled: false),
                preferences: preferences, credentialStore: credentialStore,
                launchControl: AppComposition.settingsLaunchControl, duplicateDetector: AppComposition.settingsDuplicateDetector,
                callouts: callouts)
                .environment(\.menuBarOverflow, overflow)
                .defaultAppStorage(AppComposition.launchDefaults)
                .environment(\.loadingDate, fixtureDate)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
                .modifier(QAProviderOrderPersistence(store: store, save: saveProviderOrder))
            let minimum = CommandLine.arguments.contains("--qa-minimum-settings-size")
            let width = minimum ? SettingsView.minimumWindowWidth : SettingsView.windowWidth
            let size = NSSize(width: width + widthDelta,
                              height: minimum ? SettingsView.minimumWindowHeight : SettingsView.windowHeight)
            let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView]
            if widthDelta == 0 {
                panel = CapturePanel(contentViewController: NSHostingController(rootView: view))
                panel.styleMask = style
            } else {
                // Probe below the user-facing minimum without changing the product
                // window's minimum size or its content's layout constraints.
                let rect = NSRect(origin: .zero, size: size)
                let host = NSHostingView(rootView: view)
                host.sizingOptions = []
                host.frame = rect
                host.autoresizingMask = [.height]
                host.wantsLayer = true
                host.layer?.masksToBounds = true
                let container = NSView(frame: rect)
                container.addSubview(host)
                panel = CapturePanel(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
                panel.contentView = container
            }
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.setContentSize(size)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.title = "QA Settings"
        }
        panel.backgroundColor = .clear
        panel.isOpaque = false
        if CommandLine.arguments.contains("--qa-midgrey") {
            panel.backgroundColor = .darkGray
            panel.isOpaque = true
        }
        // Glass samples windows beneath the panel. A solid panel background alone
        // still allows the wallpaper to influence its tint.
        let backdrop = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        backdrop.title = "QA Backdrop"
        backdrop.backgroundColor = dark ? NSColor(white: 0.13, alpha: 1)
            : NSColor(white: 0.91, alpha: 1)
        backdrop.isOpaque = true
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = true
        backdrop.hidesOnDeactivate = false
        // A native sheet can reorder its inactive parent behind other windows at the same level.
        backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        panel.appearance = appearance
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        if meterPrototypeAnchor == nil { panel.setFrameTopLeftPoint(fixtureOrigin) }
        guard fixtureBounds.contains(panel.frame) else { exit(65) }
        if let status = meterPrototypeStatus, !screen.frame.contains(status.frame) { exit(65) }
        backdrop.setFrame(screen.frame, display: false)
        backdrop.orderFrontRegardless()
        meterPrototypeStatus?.orderFrontRegardless()
        panel.orderFrontRegardless()
        if CommandLine.arguments.contains("--qa-key") { panel.makeKey() }
        let overflowPanel = overflow.map { monitor in
            let host = NSHostingController(rootView: OverflowStatus(store: store, monitor: monitor, dark: dark, sixMeters: sixMeters))
            let status = CapturePanel(contentViewController: host)
            status.styleMask = [.borderless, .nonactivatingPanel]
            status.title = "QA Status"
            status.appearance = appearance
            status.hidesOnDeactivate = false
            status.ignoresMouseEvents = true
            // Keep the fixture out of the Settings capture and its glass sampling.
            status.setContentSize(OverflowStatus.size)
            status.setFrameTopLeftPoint(NSPoint(x: screen.frame.maxX - OverflowStatus.size.width - 24,
                                                y: screen.frame.minY + 120))
            status.orderFrontRegardless()
            return status
        }
        let examplesStatus = argument("--pane") == SettingsPane.notifications.rawValue
            ? makeCalloutStatus(store: store, dark: dark, appearance: appearance, callouts: callouts)
            : nil
        if let examplesStatus {
            for row in store.menuBarMeterRows where row.account.account.isBuiltIn {
                if row.key.providerID == .claude { store.setMenuBarWindow(.limit(WindowKind.weekly.persistentID), for: row) }
                if row.key.providerID == .codex { store.setMenuBarWindow(.limit(WindowKind.fiveHour.persistentID), for: row) }
            }
            callouts.prepareFixture(appearance: appearance)
            callouts.configure(
                placement: { [weak examplesStatus] in
                    guard let examplesStatus else { return [] }
                    return [.init(display: id, screen: screen.frame, span: examplesStatus.frame, frame: examplesStatus.frame)]
                },
                resolveTarget: { store.displayTarget(for: $0) },
                resolveAccountName: { store.calloutAccountName(for: $0) },
                mayDeliver: { store.notificationsEnabled }
            )
        }
        Task {
            await store.start()
            if let examplesStatus { orderCalloutStatus(examplesStatus, on: screen) }
            try? await Task.sleep(for: .milliseconds(500))
            // The hosting controller can resize around the old centre as fixtures settle.
            let top = examplesStatus.map { $0.frame.minY - PDS.Space.m } ?? fixtureOrigin.y
            if meterPrototypeAnchor == nil { panel.setFrameTopLeftPoint(NSPoint(x: fixtureOrigin.x, y: top)) }
            if fixtureBounds.contains(panel.frame), !panel.isVisible { panel.orderFrontRegardless() }
            guard fixtureBounds.contains(panel.frame), panel.isVisible else {
                FileHandle.standardError.write(Data("QA fixture outside virtual display: \(panel.frame) in \(screen.frame)\n".utf8))
                exit(65)
            }
            if CommandLine.arguments.contains("--qa-key"), !panel.isKeyWindow {
                panel.makeKey()
                guard panel.isKeyWindow else { exit(65) }
            }
            if CommandLine.arguments.contains("--qa-built-in-reset-alert") {
                let (alert, destructiveResponse) = BuiltInSignInConfirmation.makeAlert(for: .reset)
                alert.beginSheetModal(for: panel) { response in
                    withExtendedLifetime(alert) {
                        let result = response == destructiveResponse ? "confirmed" : "cancelled"
                        FileHandle.standardError.write(Data("QA reset \(result)\n".utf8))
                    }
                }
            }
            guard panel.backingScaleFactor == CGFloat(scale) else { exit(65) }
            let requestedWidthProbe = popoverWidth != nil || (widthDelta != 0 && panel.title == "QA Settings")
            let contentWidth: String
            if requestedWidthProbe {
                guard let host = panel.contentView?.subviews.first, host.frame.width > 0 else { exit(65) }
                contentWidth = " width=\(host.frame.width)"
            } else {
                contentWidth = ""
            }
            print("QA ready \(id) \(scale)x \(panel.effectiveAppearance.name.rawValue)\(contentWidth)")
            fflush(nil)
        }
        let interactivePopover = orderFixture != nil && panel.title == "QA Popover"
        let keyboard = panel.title == "QA Settings" || interactivePopover
            ? observeFixtureKeys(in: panel, displayBounds: screen.frame) : nil
        let mouse = interactivePopover ? observeFixtureMouse(in: panel, displayBounds: screen.frame) : nil
        withExtendedLifetime((backdrop, panel, overflowPanel, examplesStatus, callouts, controller, keyboard, mouse,
                              meterPrototypeStatus)) { app.run() }
    }

    @MainActor
    private static func observeFixtureKeys(in panel: NSPanel, displayBounds: CGRect) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: .init("org.pacemark.qa.settings-key"), object: String(getpid()), queue: .main
        ) { [weak panel] note in
            guard let key = note.userInfo?["key"] as? String, key == "return" || key == "escape" else { return }
            MainActor.assumeIsolated {
                guard let panel, displayBounds.contains(panel.frame) else { return }
                let window = panel.attachedSheet ?? NSApp.keyWindow ?? panel
                guard displayBounds.contains(window.frame) else { return }
                let character = key == "return" ? "\r" : "\u{1b}"
                guard let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: key == "return" ? 36 : 53
                ) else { return }
                if window.title == "QA Popover" { NSApp.sendEvent(event) }
                else if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
            }
        }
    }

    @MainActor
    private static func observeFixtureMouse(in panel: NSPanel, displayBounds: CGRect) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: .init("org.pacemark.qa.popover-mouse"), object: String(getpid()), queue: .main
        ) { [weak panel] note in
            guard let phase = note.userInfo?["phase"] as? String else { return }
            let x = note.userInfo?["x"] as? Double
            let y = note.userInfo?["y"] as? Double
            MainActor.assumeIsolated {
                guard let panel, panel.isVisible, displayBounds.contains(panel.frame) else { return }
                if phase == "cursor" {
                    let cursor = NSCursor.current
                    let name = if cursor === NSCursor.openHand { "openHand" }
                        else if cursor === NSCursor.closedHand { "closedHand" }
                        else if cursor === NSCursor.arrow { "arrow" }
                        else { "other" }
                    FileHandle.standardError.write(Data("QA cursor: \(name)\n".utf8))
                    return
                }
                guard let x, let y else { return }
                let location = CGPoint(x: x, y: panel.frame.height - y)
                guard displayBounds.contains(panel.convertPoint(toScreen: location)) else { return }
                let tracker = panel.contentView.flatMap(PopoverCardCursorTrackingView.find(in:))
                tracker?.fixtureLocation = location
                let types: [NSEvent.EventType] = switch phase {
                case "move": [.mouseMoved]
                case "down": [.leftMouseDown]
                case "drag": [.leftMouseDragged]
                case "up": [.leftMouseUp]
                case "click": [.leftMouseDown, .leftMouseUp]
                default: []
                }
                for type in types {
                    if let event = NSEvent.mouseEvent(
                        with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                    ) {
                        if type == .mouseMoved { tracker?.mouseMoved(with: event) }
                        else { NSApp.postEvent(event, atStart: false) }
                    }
                }
            }
        }
    }

    @MainActor
    private static func runCallout(
        _ pose: String, store: UsageStore, screen: NSScreen, displayID: UInt32, date: Date,
        appearance: NSAppearance?, dark: Bool
    ) {
        let callouts = MenuBarCalloutController(environment: .init(date: { date }))
        callouts.prepareFixture(appearance: appearance)
        if pose == "weekly" {
            var settings = store.paceSettings
            for band in PaceColors.Band.allCases {
                settings.setSwatch(DemoFixture.customPaceColors[band], for: band)
            }
            store.setPaceSettings(settings)
        }
        let claudeKey = AccountKey(providerID: .claude, accountID: .primary)
        let codexKey = AccountKey(providerID: .codex, accountID: .primary)
        store.setMenuBarMode(.chosen)
        for row in store.menuBarMeterRows {
            if pose == "fallback" {
                // With every meter hidden the production strip renders Pacemark's own status mark.
                store.setMenuBarShown(false, for: row)
            } else if pose == "signed-out" {
                store.setMenuBarShown(row.key == claudeKey, for: row)
            } else if row.key == claudeKey || row.key == codexKey {
                store.setMenuBarWindow(.limit(WindowKind.weekly.persistentID), for: row)
            }
        }
        let status = makeCalloutStatus(store: store, dark: dark, appearance: appearance, callouts: callouts)
        let backdrop = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        backdrop.backgroundColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.91, alpha: 1)
        backdrop.hidesOnDeactivate = false
        backdrop.ignoresMouseEvents = true
        backdrop.orderFrontRegardless()

        var nativeReference: (popover: NSPopover, anchor: NSPanel)?
        callouts.configure(
            placement: { [.init(display: displayID, screen: screen.frame, span: status.frame, frame: status.frame)] },
            resolveTarget: { store.displayTarget(for: $0) },
            resolveAccountName: { store.calloutAccountName(for: $0) },
            mayDeliver: { true }
        )
        Task {
            await store.start()
            orderCalloutStatus(status, on: screen)
            let notices: [NotificationContent]
            switch pose {
            case "banked":
                notices = [.bankedReset(.init(account: codexKey, count: 2, previousCount: 1), accountLabel: nil)]
            case "signed-out":
                notices = [SignOutCallout.content(for: claudeKey, accountLabel: nil, outcome: .claudeLoginRequired, episode: UUID())]
            default:
                let weekly = MenuBarCalloutExample.weeklyFast.content
                notices = pose == "queued" ? [weekly, .bankedReset(
                    .init(account: codexKey, count: 2, previousCount: 1), accountLabel: nil
                )] : [weekly]
            }
            guard let content = notices.first, callouts.postBatch(notices) else { exit(65) }
            if pose == "reference" {
                nativeReference = showNativeCalloutReference(content, beside: status, appearance: appearance)
            }
            try? await Task.sleep(for: .milliseconds(500))
            let pointsToMeter = pose != "fallback"
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            // The first callout update can precede the status view's artwork report.
            // Wait for the intended anchor through the controller's next update.
            while ContinuousClock.now < deadline,
                  !callouts.fixtureIsVisible(on: displayID, pointsToMeter: pointsToMeter) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard callouts.fixtureIsVisible(on: displayID, pointsToMeter: pointsToMeter) else {
                FileHandle.standardError.write(Data("QA callout did not reach its expected anchor on the QA display.\n".utf8))
                exit(65)
            }
            if let nativeReference,
               nativeReference.popover.contentViewController?.view.window?.screen != screen { exit(65) }
            guard status.backingScaleFactor == screen.backingScaleFactor else { exit(65) }
            print("QA ready \(displayID) \(Int(screen.backingScaleFactor))x \(status.effectiveAppearance.name.rawValue)")
            fflush(nil)
        }
        NSApplication.shared.run()
        withExtendedLifetime((backdrop, status, callouts, nativeReference)) {}
    }

    @MainActor
    private static func makeCalloutStatus(
        store: UsageStore, dark: Bool, appearance: NSAppearance?, callouts: MenuBarCalloutController
    ) -> NSPanel {
        let status = CapturePanel(contentViewController: NSHostingController(rootView:
            MenuBarStatusLabel(store: store, appearanceOverride: dark, callouts: callouts)
                .defaultAppStorage(AppComposition.launchDefaults)
                .fixedSize()
                .padding(.horizontal, PDS.Space.s)
        ))
        status.title = "QA Status"
        status.styleMask = [.borderless, .nonactivatingPanel]
        status.appearance = appearance
        status.hidesOnDeactivate = false
        status.ignoresMouseEvents = true
        status.isOpaque = false
        status.backgroundColor = .clear
        status.hasShadow = false

        return status
    }

    @MainActor
    private static func orderCalloutStatus(_ status: NSPanel, on screen: NSScreen) {
        status.setFrameTopLeftPoint(NSPoint(x: screen.frame.maxX - status.frame.width - 28, y: screen.frame.maxY - 48))
        status.orderFrontRegardless()
    }

    @MainActor
    private static func showNativeCalloutReference(
        _ content: NotificationContent, beside status: NSPanel, appearance: NSAppearance?
    ) -> (popover: NSPopover, anchor: NSPanel) {
        // Align the two body tops. NSPopover places less vertical clearance above its caret.
        let anchor = NSPanel(contentRect: CGRect(x: status.frame.minX - 280, y: status.frame.minY - PDS.Space.m,
                                                width: 80, height: status.frame.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.backgroundColor = .clear
        anchor.isOpaque = false
        anchor.hasShadow = false
        anchor.hidesOnDeactivate = false
        anchor.appearance = appearance
        anchor.contentView = NSHostingView(rootView: Text("NSPopover").font(PDS.Typography.secondary))
        anchor.orderFrontRegardless()

        let host = NSHostingController(rootView: CalloutReading(content: content)
            .fixedSize()
            .padding(.horizontal, CalloutLayout.horizontalPadding)
            .padding(.vertical, CalloutLayout.verticalPadding))
        let reference = NSPopover()
        reference.behavior = .applicationDefined
        reference.animates = false
        reference.appearance = appearance
        reference.contentViewController = host
        reference.contentSize = host.view.fittingSize
        if let view = anchor.contentView {
            reference.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            host.view.window?.title = "QA Reference"
        }
        return (reference, anchor)
    }
}
