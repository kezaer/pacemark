import Foundation
import Testing
@testable import PacemarkCore

/// Brief 03 (Remote Control opt-out on the PTY fallback) and Brief 02 (which stage
/// produced a failure). Every CLI here is a fake zsh script in a temp directory.
struct ClaudeUsageCLIProbeTests {
    // MARK: argv

    @Test func interactiveLaunchCarriesTheRemoteControlOptOut() throws {
        for version in ["2.1.303 (Claude Code)", "2.1.216 (Claude Code)", "1.0.90 (Claude Code)"] as [String?]
            + [nil, "unexpected output"] {
            let argv = ClaudeUsageCLIProbe.interactiveArguments(claudePath: "/bin/claude", versionOutput: version)
            #expect(argv.count == 3)
            #expect(argv.first == "/bin/claude")
            #expect(argv[1] == "--settings")
            let object = try JSONSerialization.jsonObject(with: Data(argv[2].utf8)) as? [String: Any]
            #expect(object?["disableRemoteControl"] as? Bool == true)
            #expect(object?["remoteControlAtStartup"] as? Bool == false)
            #expect(object?.count == 2)
        }
    }

    @Test func cliOlderThanTheSettingsFlagLaunchesBare() {
        // 1.0.50 has no `--settings`; passing it would make the CLI exit on startup.
        #expect(ClaudeUsageCLIProbe.interactiveArguments(
            claudePath: "/bin/claude", versionOutput: "1.0.50 (Claude Code)"
        ) == ["/bin/claude"])
        #expect(ClaudeUsageCLIProbe.interactiveArguments(
            claudePath: "/bin/claude", versionOutput: "1.0.89 (Claude Code)"
        ) == ["/bin/claude"])
    }

    @Test func printInvocationIsUnchanged() {
        #expect(ClaudeUsageCLIProbe.printUsageArguments == ["-p", "/usage", "--no-session-persistence"])
    }

    // MARK: boot classification

    @Test func remoteControlNoticesBesideAReadyPromptStillClassifyReady() {
        for notice in [
            "Remote Control is disabled by your organization's policy (managed setting `disableRemoteControl`).",
            "Remote Control was turned off by your organization's policy.",
            "/rc connecting…",
        ] {
            #expect(ClaudeUsageCLIProbe.classifyBootText("""
            Claude Code v2.1.303
            Fable 5 with high effort · Claude Max
            ⚠ \(notice)
            ────────────────────────────────────────────────
            ❯ Try "fix lint errors"
            ────────────────────────────────────────────────
            ⏸ manual mode on
            """) == .ready)
        }
        // A notice with no prompt is not a ready screen.
        #expect(ClaudeUsageCLIProbe.classifyBootText("""
        Claude Code v2.1.303
        Remote Control was turned off by your organization's policy.
        """) == .unknown)
    }

    /// CLI 2.1.312's Chrome onboarding, painted with cursor moves (`ESC[nG`) between
    /// words, as the PTY sees it before `ANSI.strip`.
    static let chromeDialogRaw = "\u{1B}[2J\u{1B}[1;1HClaude \u{1B}[8Gin \u{1B}[11GChrome \u{1B}[18Gextension \u{1B}[28Gdetected\r\n"
        + "Claude will use your Chrome browser by default \u{2014} navigating sites, filling forms, and capturing screenshots in your existing session.\r\n"
        + "This session is in Auto mode, which checks routine browser actions \u{2014} you are only prompted when it is unsure. Turn browser tools off for future sessions with /chrome.\r\n"
        + "\u{1B}[1m\u{276F}\u{1B}[0m\u{1B}[3GNo, \u{1B}[7Gkeep \u{1B}[12Gbrowser \u{1B}[20Gtools \u{1B}[26Goff\r\n"
        + "\u{1B}[3GYes, \u{1B}[8Guse \u{1B}[12Gmy \u{1B}[15Gbrowser\r\n"
        + "Enter to confirm \u{00B7} Esc to keep browser tools off\r\n"

    @Test func chromeOnboardingIsAStartupQuestionAfterStripping() {
        let stripped = ANSI.strip(Self.chromeDialogRaw)
        // The stripped paint really does carry irregular whitespace inside the heading.
        #expect(stripped.contains("Claude  in  Chrome  extension  detected"))
        #expect(!stripped.contains("Claude in Chrome extension detected"))
        #expect(stripped.contains("\u{276F}"))
        #expect(ClaudeUsageCLIProbe.classifyBootText(stripped) == .startupQuestion)
        // Either option alone completes the match; the heading alone never does.
        #expect(ClaudeUsageCLIProbe.classifyBootText(
            "Claude  in  Chrome  extension  detected\n  Yes,  use  my  browser") == .startupQuestion)
        #expect(ClaudeUsageCLIProbe.classifyBootText(
            "CLAUDE IN CHROME EXTENSION DETECTED\n\u{276F} No, keep browser tools off") == .startupQuestion)
        #expect(ClaudeUsageCLIProbe.classifyBootText("Claude in Chrome extension detected") == .unknown)
    }

    @Test func aReadyPromptThatMentionsChromeIsStillReady() {
        #expect(ClaudeUsageCLIProbe.classifyBootText("""
        Claude Code v2.1.312
        Fable 5 with high effort \u{00B7} Claude Max
        \u{26A0} Claude in Chrome is connected \u{00B7} /chrome
        \u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}
        \u{276F} Try "open my browser and check the build"
        \u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}
        \u{23F8} manual mode on
        """) == .ready)
    }

    @Test func loginAndTrustScreensStillWinOverTheChromeQuestion() {
        let dialog = ANSI.strip(Self.chromeDialogRaw)
        #expect(ClaudeUsageCLIProbe.classifyBootText(dialog + "\nNot logged in \u{00B7} Run /login")
            == .loginRequired)
        #expect(ClaudeUsageCLIProbe.classifyBootText("Quick safety check: trust this folder?\n" + dialog)
            == .trustRequired)
        #expect(ClaudeUsageCLIProbe.classifyBootText("Select login method\n" + dialog) == .loginRequired)
    }

    // MARK: fake CLI integration

    @Test func chromeOnboardingAfterAnUnparseablePrintReportIsAStartupQuestion() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        print -r -- "argv:$*" >> "$PACEMARK_FIXTURE_TRACE"
        if [[ "$1" == "--version" ]]; then
          print '2.1.312 (Claude Code)'
          exit 0
        fi
        if [[ "$1" == "-p" ]]; then
          print 'A report shape this parser has never seen'
          exit 0
        fi
        printf '%s' "$PACEMARK_FIXTURE_BOOT"
        if read -r -t 8 captured; then
          print -r -- "input:$captured" >> "$PACEMARK_FIXTURE_TRACE"
        fi
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe(
            extraEnvironment: ["PACEMARK_FIXTURE_BOOT": Self.chromeDialogRaw]
        ).captureWithTrace()

        #expect(result == .startupQuestion)
        #expect(trace.print == .unparseable)
        #expect(trace.ptyBoot == .startupQuestion)
        #expect(trace.ptyBootFingerprint == nil)
        #expect(trace.ptyPanel == nil)
        #expect(trace.failedStage == "pty-boot-startupQuestion")
        let lines = try fixture.traceLines()
        // Pacemark never answers the question: nothing at all was typed into the screen.
        #expect(!lines.contains { $0.hasPrefix("input:") })
    }

    @Test func ptyFallbackLaunchesWithTheOptOutAndSkipsPromptHistory() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        print -r -- "argv:$*" >> "$PACEMARK_FIXTURE_TRACE"
        if [[ "$1" == "--version" ]]; then
          print '2.1.216 (Claude Code)'
          exit 0
        fi
        print -r -- "history:${CLAUDE_CODE_SKIP_PROMPT_HISTORY:-unset}" >> "$PACEMARK_FIXTURE_TRACE"
        print 'Claude Code v2.1.216'
        print 'Remote Control was turned off by your organization'"'"'s policy.'
        print '❯ Try "fix lint errors"'
        if read -r -t 8 captured; then
          print 'Current session'
          print '12% used'
          print 'Current week (all models)'
          print '34% used'
        fi
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe().captureWithTrace()

        guard case .panel(let text, _) = result else {
            Issue.record("expected the PTY panel, got \(result)"); return
        }
        #expect(ClaudeUsageParser.parse(text).count == 2)
        #expect(trace.print == .versionBelowFloor)
        #expect(trace.cliVersion == "v2.1.216")
        #expect(trace.ptyRemoteControlOptOut == true)
        #expect(trace.ptyBoot == .ready)
        #expect(trace.ptyBootFingerprint == nil)
        #expect(trace.ptyPanel == .parsed)
        #expect(trace.failedStage == nil)
        let lines = try fixture.traceLines()
        #expect(lines.contains("argv:--settings \(ClaudeUsageCLIProbe.remoteControlOptOutSettings)"))
        #expect(lines.contains("history:1"))
        #expect(!lines.contains { $0.hasPrefix("argv:-p") })
    }

    @Test func unknownBootScreenIsFingerprintedWithoutItsText() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        print -r -- "argv:$*" >> "$PACEMARK_FIXTURE_TRACE"
        if [[ "$1" == "--version" ]]; then
          print '2.1.302 (Claude Code)'
          exit 0
        fi
        if [[ "$1" == "-p" ]]; then
          print 'A report shape this parser has never seen'
          exit 0
        fi
        print 'Welcome to the brand new announcement screen'
        print 'Claude Code'
        print '1. Remind me later'
        if read -r -t 8 captured; then
          print -r -- "input:$captured" >> "$PACEMARK_FIXTURE_TRACE"
        fi
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe().captureWithTrace()

        #expect(result == .unknownUI)
        #expect(trace.print == .unparseable)
        #expect(trace.printRetry == nil)
        #expect(trace.ptyBoot == .unrecognized)
        #expect(trace.failedStage == "pty-boot-unrecognized")
        let fingerprint = try #require(trace.ptyBootFingerprint)
        #expect(fingerprint.byteCount > 0)
        #expect(fingerprint.hasBanner)
        #expect(!fingerprint.hasPromptMarker)
        #expect(!fingerprint.hasTryPlaceholder)
        let digest = try #require(fingerprint.firstLineDigest)
        #expect(digest.count == 8)
        #expect(digest.allSatisfy { $0.isHexDigit })

        let lines = try fixture.traceLines()
        // Unparseable print output is not retried, and nothing was typed into the screen.
        #expect(lines.filter { $0.hasPrefix("argv:-p") }.count == 1)
        #expect(!lines.contains { $0.hasPrefix("input:") })

        let report = ClaudeCapabilityDiagnostic.lines(
            account: .builtIn, versionBand: .printSupported, outcome: .unknownSurface,
            events: [], trace: trace
        ).joined(separator: "\n")
        #expect(report.contains("print-stage=unparseable"))
        #expect(report.contains("pty-boot=unrecognized"))
        #expect(report.contains("failed-stage=pty-boot-unrecognized"))
        #expect(report.contains("first-line-sha256=\(digest)"))
        for forbidden in ["Welcome", "announcement", "Remind me", "report shape"] {
            #expect(!report.contains(forbidden))
        }
    }

    @Test func timedOutPrintRunIsRetriedOnceBeforeThePTY() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        print -r -- "argv:$*" >> "$PACEMARK_FIXTURE_TRACE"
        if [[ "$1" == "--version" ]]; then
          print '2.1.302 (Claude Code)'
          exit 0
        fi
        if [[ "$1" == "-p" ]]; then
          if [[ ! -e "$PACEMARK_FIXTURE_TRACE.slow" ]]; then
            : > "$PACEMARK_FIXTURE_TRACE.slow"
            sleep 3
          fi
          print 'Current session: 10% used'
          print 'Current week (all models): 20% used'
          exit 0
        fi
        print 'unexpected interactive launch'
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe(printTimeout: 1, printRetryTimeout: 10).captureWithTrace()

        guard case .panel(let text, _) = result else {
            Issue.record("expected the retried print report, got \(result)"); return
        }
        #expect(ClaudeUsageParser.parse(text).count == 2)
        #expect(trace.print == .timedOut)
        #expect(trace.printRetry == .report)
        #expect(trace.ptyBoot == nil)
        #expect(trace.ptyRemoteControlOptOut == nil)
        let lines = try fixture.traceLines()
        #expect(lines.filter { $0 == "argv:-p /usage --no-session-persistence" }.count == 2)
        #expect(!lines.contains { $0.hasPrefix("argv:--settings") || $0 == "argv:" })
    }

    @Test func reportPrintedBeforeAShutdownHangIsUsedWithoutARetry() async throws {
        // `sleep` keeps the pipe's write end open after the CLI is killed, so this also
        // proves the read after a timeout cannot block on EOF.
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        print -r -- "argv:$*" >> "$PACEMARK_FIXTURE_TRACE"
        if [[ "$1" == "--version" ]]; then
          print '2.1.302 (Claude Code)'
          exit 0
        fi
        if [[ "$1" == "-p" ]]; then
          print 'Current session: 10% used'
          print 'Current week (all models): 20% used'
          sleep 3
          exit 0
        fi
        print 'unexpected interactive launch'
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe(printTimeout: 1, printRetryTimeout: 10).captureWithTrace()

        guard case .panel(let text, _) = result else {
            Issue.record("expected the report printed before the hang, got \(result)"); return
        }
        #expect(ClaudeUsageParser.parse(text).count == 2)
        #expect(trace.print == .timedOutAfterReport)
        #expect(trace.printRetry == nil)
        #expect(trace.ptyBoot == nil)
        #expect(trace.failedStage == nil)
        let lines = try fixture.traceLines()
        #expect(lines.filter { $0.hasPrefix("argv:-p") }.count == 1)
        #expect(!lines.contains { $0.hasPrefix("argv:--settings") || $0 == "argv:" })
    }

    @Test func pipeDrainReturnsBufferedOutputWhileTheWriteEndIsStillOpen() throws {
        let pipe = Pipe()
        defer { try? pipe.fileHandleForWriting.close() }
        try pipe.fileHandleForWriting.write(contentsOf: Data("Current session: 10% used\n".utf8))
        // The write end stays open, as when a hook or MCP server outlives the CLI. A
        // read-to-EOF would wait forever here.
        let drained = ClaudeUsageCLIProbe.drainWithoutBlocking(pipe.fileHandleForReading)
        #expect(String(decoding: drained, as: UTF8.self) == "Current session: 10% used\n")
        #expect(ClaudeUsageCLIProbe.drainWithoutBlocking(pipe.fileHandleForReading).isEmpty)
    }

    @Test func retryThatAlsoTimesOutFallsThroughToThePTY() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        print -r -- "argv:$*" >> "$PACEMARK_FIXTURE_TRACE"
        if [[ "$1" == "--version" ]]; then
          print '2.1.302 (Claude Code)'
          exit 0
        fi
        if [[ "$1" == "-p" ]]; then
          sleep 3
          exit 0
        fi
        print 'Claude Code v2.1.302'
        print '❯ Try "fix lint errors"'
        if read -r -t 8 captured; then
          print 'Current session'
          print '12% used'
        fi
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe(printTimeout: 1, printRetryTimeout: 1).captureWithTrace()

        guard case .panel(let text, _) = result else {
            Issue.record("expected the PTY panel, got \(result)"); return
        }
        #expect(ClaudeUsageParser.parse(text).count == 1)
        #expect(trace.print == .timedOut)
        #expect(trace.printRetry == .timedOut)
        #expect(trace.ptyRemoteControlOptOut == true)
        #expect(trace.ptyBoot == .ready)
        #expect(trace.ptyPanel == .parsed)
        let lines = try fixture.traceLines()
        #expect(lines.filter { $0.hasPrefix("argv:-p") }.count == 2)
        #expect(lines.contains("argv:--settings \(ClaudeUsageCLIProbe.remoteControlOptOutSettings)"))
    }

    @Test func unparseablePTYPanelIsNamedInTheTraceButStillReachesTheProvider() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        if [[ "$1" == "--version" ]]; then
          print '2.1.216 (Claude Code)'
          exit 0
        fi
        print 'Claude Code v2.1.216'
        print '❯ Try "fix lint errors"'
        if read -r -t 8 captured; then
          print 'A redesigned usage panel the parser does not know'
        fi
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe().captureWithTrace()

        guard case .panel = result else {
            Issue.record("expected the panel text to pass through, got \(result)"); return
        }
        #expect(trace.ptyBoot == .ready)
        #expect(trace.ptyPanel == .unparseable)
        #expect(trace.failedStage == "pty-panel-unparseable")
    }

    @Test(arguments: [
        ("▝▜ █████ ▛▘  Opus 4.8 · Claude Max 20x", "Max 20x"),
        ("~/work/Claude Projects", Optional<String>.none),
        ("Upgrade to Claude Max\nOpus 4.8 · Claude Pro", "Pro"),
    ])
    func successfulPTYReadGetsThePlanOnlyFromTheStartupHeader(banner: String, expectedPlan: String?) async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        if [[ "$1" == "--version" ]]; then
          print '2.1.216 (Claude Code)'
          exit 0
        fi
        print 'Claude Code v2.1.216'
        print -r -- '\(banner)'
        print '❯ Try "fix lint errors"'
        if read -r -t 8 captured; then
          print 'Current session'
          print '12% used'
        fi
        """)
        defer { fixture.remove() }

        let snapshot = await ClaudeProvider(source: fixture.probe()).fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 12)
        #expect(snapshot.planLabel == expectedPlan)
    }

    @Test func silentPTYAfterTheUsageCommandIsAnEmptyPanel() async throws {
        let fixture = try FakeClaude(script: """
        #!/bin/zsh
        if [[ "$1" == "--version" ]]; then
          print '2.1.216 (Claude Code)'
          exit 0
        fi
        /bin/stty -echo || exit 1
        print 'Claude Code v2.1.216'
        print 'Opus 4.8 · Claude Max 20x'
        print '❯ Try "fix lint errors"'
        if read -r -t 8 captured; then
          print -r -- "input:$captured" >> "$PACEMARK_FIXTURE_TRACE"
          read -r -t 8 second_enter
        fi
        """)
        defer { fixture.remove() }

        let (result, trace) = await fixture.probe().captureWithTrace()

        #expect(try fixture.traceLines() == ["input:/usage"])
        #expect(result == .transientCapture)
        #expect(trace.ptyBoot == .ready)
        #expect(trace.ptyPanel == .empty)
        #expect(trace.failedStage == "pty-panel-empty")
        #expect(trace.probeFailureStage?.label == "claude.ptyPanel.empty.afterPrint.versionBelowFloor")
    }
}

/// A fake `claude` executable plus a trace file it appends to.
private struct FakeClaude {
    let directory: URL
    let executable: URL
    let trace: URL

    init(script: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-claude-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        executable = directory.appendingPathComponent("claude")
        trace = directory.appendingPathComponent("trace")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func probe(
        printTimeout: TimeInterval = 20,
        printRetryTimeout: TimeInterval = 40,
        extraEnvironment: [String: String] = [:]
    ) -> ClaudeUsageCLIProbe {
        let locator = CLIExecutableLocator(
            executableName: "claude", fallbackPaths: [executable.path],
            hintStore: FakeClaudeHintStore(), shellSearch: { [executable] in .completed(candidates: [executable.path]) },
            validate: { _ in .executable }
        )
        return ClaudeUsageCLIProbe(
            locator: locator,
            workingDirectory: directory.path,
            environmentOverrides: ["PACEMARK_FIXTURE_TRACE": trace.path]
                .merging(extraEnvironment) { current, _ in current },
            bootTimeout: 4,
            panelTimeout: 4,
            printTimeout: printTimeout,
            printRetryTimeout: printRetryTimeout
        )
    }

    func traceLines() throws -> [String] {
        try String(contentsOf: trace, encoding: .utf8)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class FakeClaudeHintStore: CLIExecutableHintStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func hint(for executableName: String) -> String? { lock.withLock { value } }
    func setHint(_ path: String?, for executableName: String) { lock.withLock { value = path } }
}
