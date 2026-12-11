import Foundation
import Testing
@testable import PacemarkCore

struct GrokUsagePanelTests {
    private let now = DateParsing.iso8601("2026-12-12T04:00:00Z")!
    private let zone = TimeZone(secondsFromGMT: 8 * 60 * 60)!
    private let composer = "│ ❯                 │\n╰── Grok 4.7 ───╯\nShift+Tab:mode │ Ctrl+x:shortcuts"
    private let trust = "Do you trust the contents of this directory?\nYes, proceed  y\nNo, quit  n"
    private let usageCommand = "/usage [show|manage]   View usage"
    private let exitCommand = "/exit   Quit the application"

    private func fixture() throws -> String {
        let url = try #require(Bundle.module.url(forResource: "grok-stable-usage", withExtension: "txt"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func stableCaptureReadsWeeklyUsageAndLocalReset() throws {
        let reading = try #require(GrokUsagePanelParser.parse(fixture(), observedAt: now, timeZone: zone))
        #expect(reading.plan == "SuperGrok")
        #expect(reading.window.utilization == 18)
        #expect(reading.window.kind == GrokPeriodType.kind("weekly", duration: 604_800))
        #expect(reading.window.resetSchedule.deadline == DateParsing.iso8601("2026-12-17T13:17:00Z"))
        #expect(reading.observedAt == now)
    }

    @Test func decemberReadingCanResetInJanuary() throws {
        let panel = try fixture().replacingOccurrences(of: "December 17", with: "January 3")
        let now = DateParsing.iso8601("2026-12-30T23:00:00Z")!
        let reading = GrokUsagePanelParser.parse(panel, observedAt: now, timeZone: zone)
        #expect(reading?.window.resetSchedule.deadline == DateParsing.iso8601("2027-01-03T13:17:00Z"))
    }

    @Test func aRecognizedReadingWithoutAResetKeepsThePercentage() throws {
        let panel = try fixture().replacingOccurrences(of: "Resets: December 17, 21:17", with: "")
        let reading = GrokUsagePanelParser.parse(panel, observedAt: now, timeZone: zone)
        #expect(reading?.window.utilization == 18)
        #expect(reading?.window.resetSchedule == .unresolved(.absent))
    }

    @Test func truncatedAndChangedWeeklyLayoutsDoNotProduceAReading() throws {
        let panel = try fixture()
        #expect(GrokUsagePanelParser.parse(String(panel.prefix(75)), observedAt: now) == nil)
        #expect(GrokUsagePanelParser.parse(panel.replacingOccurrences(of: "Weekly limit", with: "Allowance"),
                                           observedAt: now) == nil)
        #expect(GrokUsagePanelParser.parse(panel.replacingOccurrences(of: "18%", with: "118%"),
                                           observedAt: now) == nil)
    }

    @Test func settlesTheRedrawAndClosesThePanelBeforeExiting() throws {
        let panel = try fixture()
        let terminal = FakeGrokTerminal([
            .bytes(usageCommand), .quiet, .bytes(String(panel.prefix(74))),
            .bytes("\u{1B}[2J" + panel), .quiet, .bytes(composer), .quiet, .bytes(exitCommand), .quiet,
        ])
        terminal.input = [.bytes("Grok Build 1.0.106"), .bytes(composer), .quiet] + terminal.input
        let result = run(terminal)
        guard case .panel(let reading) = result else {
            Issue.record("Expected a panel result")
            return
        }
        #expect(reading.window.utilization == 18)
        #expect(terminal.sent == ["/usage", "\r", "\u{1B}", "/exit", "\r"])
        #expect(terminal.events.suffix(3) == [.waitForExit, .terminate, .delete])
        assertCleanup(terminal)
    }

    @Test func onlyTheExactTrustPromptInOurEmptyDirectoryReceivesAnAnswer() {
        let owned = FakeGrokTerminal([.bytes(trust), .quiet, .bytes(composer), .quiet, .bytes("│ ❯ /usage │"), .quiet])
        #expect(run(owned) == .failure(.providerSetup(.grokUsageFormatChanged)))
        #expect(owned.sent == ["y", "/usage"])
        assertCleanup(owned)

        for (screen, mayTrust) in [(trust, false), (trust.replacingOccurrences(of: "proceed", with: "continue"), true)] {
            let terminal = FakeGrokTerminal([.bytes(screen), .quiet])
            #expect(run(terminal, mayTrust: mayTrust) == .failure(.providerSetup(.grokUsageSetupRequired)))
            #expect(terminal.sent.isEmpty)
            assertCleanup(terminal)
        }
    }

    @Test(arguments: ["Sign in to continue", "Update required", "Welcome to Grok — choose a theme"])
    func aBlockingScreenOrLateModalNeverReceivesInput(prompt: String) {
        let terminal = FakeGrokTerminal([.bytes(composer), .bytes(prompt), .quiet])
        #expect(run(terminal) == .failure(.providerSetup(.grokUsageSetupRequired)))
        #expect(terminal.sent.isEmpty)
        assertCleanup(terminal)
    }

    @Test func eitherTerminalShortcutHintConfirmsTheEmptyComposer() {
        #expect(GrokUsageCLIProbe.isReady(composer))
        #expect(GrokUsageCLIProbe.isReady(composer.replacingOccurrences(of: "Ctrl+x:shortcuts", with: "Shortcuts Ctrl+.")))
    }

    @Test func aBannerAloneDoesNotAuthorizeTyping() {
        let terminal = FakeGrokTerminal([.bytes("Grok Build 1.0.106"), .quiet])
        #expect(run(terminal) == .failure(.providerSetup(.grokUsageSetupRequired)))
        #expect(terminal.sent.isEmpty)
        assertCleanup(terminal)
    }

    @Test func anUnrecognizedCommandDoesNotReceiveEnterOrExit() {
        let terminal = FakeGrokTerminal([
            .bytes(composer), .quiet, .bytes("│ ❯ /usage │\n/usages   View credit usage"), .quiet,
        ])
        #expect(run(terminal) == .failure(.providerSetup(.grokUsageFormatChanged)))
        #expect(terminal.sent == ["/usage"])
        assertCleanup(terminal)
    }

    @Test func noUsageOverlayReceivesNoMoreInput() {
        let terminal = FakeGrokTerminal([
            .bytes(composer), .quiet, .bytes(usageCommand), .quiet, .bytes(composer), .quiet,
        ])
        #expect(run(terminal) == .failure(.providerSetup(.grokUsageFormatChanged)))
        #expect(terminal.sent == ["/usage", "\r"])
        assertCleanup(terminal)
    }

    @Test func launchFailureStillAttemptsCleanup() {
        let terminal = FakeGrokTerminal([])
        #expect(run(terminal, launches: false) == .failure(.providerSetup(.grokTransientCapture)))
        #expect(terminal.events == [.launch, .delete])
        assertCleanup(terminal)
    }

    private func run(
        _ terminal: FakeGrokTerminal, mayTrust: Bool = true, launches: Bool = true
    ) -> GrokUsageSourceResult {
        GrokUsageCLIProbe.run(launch: { arguments in
            terminal.launchArguments = arguments
            terminal.events.append(.launch)
            return launches ? terminal : nil
        }, mayTrust: { mayTrust }, delete: { arguments in
            terminal.deleteArguments = arguments
            terminal.events.append(.delete)
            return true
        })
    }

    private func assertCleanup(_ terminal: FakeGrokTerminal) {
        #expect(terminal.launchArguments.prefix(1) == ["--session-id"])
        let id = terminal.launchArguments.dropFirst().first ?? ""
        #expect(UUID(uuidString: id) != nil)
        #expect(terminal.launchArguments.last == "--no-memory")
        #expect(terminal.deleteArguments == ["sessions", "delete", id])
        #expect(terminal.events.last == .delete)
    }
}

private final class FakeGrokTerminal: PTYSession {
    enum Input { case bytes(String), quiet }
    enum Event: Equatable { case launch, read, send(String), waitForExit, terminate, delete }

    var input: [Input]
    var events: [Event] = []
    var launchArguments: [String] = []
    var deleteArguments: [String] = []
    var sent: [String] {
        events.compactMap { if case .send(let text) = $0 { text } else { nil } }
    }

    init(_ input: [Input]) { self.input = input }

    func read(until deadline: ContinuousClock.Instant) -> PTYRead {
        events.append(.read)
        guard !input.isEmpty else { return .closed }
        switch input.removeFirst() {
        case .bytes(let bytes): return .bytes(Data(bytes.utf8))
        case .quiet: return .quiet
        }
    }

    func send(_ text: String) -> Bool {
        events.append(.send(text))
        return true
    }

    func waitForExit(until deadline: ContinuousClock.Instant) { events.append(.waitForExit) }
    func terminate() { events.append(.terminate) }
}
