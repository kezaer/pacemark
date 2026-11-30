import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct ProbeFailureRecordTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func recordsDiscoveryAndClaudeStagesWithoutProbingAgainOrErasingThemOnSuccess() async {
        let defaults = DemoMemoryDefaults()
        let record = ProbeFailureRecord(defaults: defaults)
        let source = ScriptedFailureSource([
            (.cliInconclusive(.shellTimeout), .init()),
            (.loginRequired, .init(print: .signedOut)),
            (.transientCapture, .init(print: .timedOut, printRetry: .unparseable, ptyBoot: .noOutput)),
            (.transientCapture, .init(ptyBoot: .ready, ptyPanel: .empty)),
            (.panel(text: "invalid", planHint: nil), .init(ptyBoot: .ready, ptyPanel: .unparseable)),
            (.panel(text: "invalid", planHint: nil), .init()),
            (.transientCapture, .init()),
            (.panel(text: "Current session: 6% used · resets Jul 31 at 5:20pm", planHint: nil), .init(print: .report)),
        ])
        let provider = ClaudeProvider(source: source, now: { t0 })
        let store = UsageStore(
            providers: [provider], preferences: Preferences(defaults: defaults),
            probeFailureRecord: record, now: { t0 }
        )
        for _ in 0..<8 { await store.refreshAll() }

        #expect(await source.attemptCount == 8)
        #expect(store.snapshot(for: provider.accountKey).freshness == .live)
        let lines = record.diagnosticLines()
        #expect(lines.count == 7)
        #expect(lines.map { $0.split(separator: "=").last.map(String.init) } == [
            "discovery.shellTimeout", "claude.print.signedOut", "claude.ptyBoot.noOutput.afterPrint.timedOut.retry.unparseable",
            "claude.ptyPanel.empty", "claude.ptyPanel.unparseable", "parse", "capture",
        ])
    }

    @Test func identityRefusalsAreRecordedEvenWhenTheirReadingIsDiscarded() async {
        let defaults = DemoMemoryDefaults()
        let record = ProbeFailureRecord(defaults: defaults)
        let probe = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            .identityUnreadable(for: .claude, capability: .available)
        }
        let store = UsageStore(
            providers: [probe], preferences: Preferences(defaults: defaults),
            probeFailureRecord: record, now: { t0 }
        )
        await store.refreshAll()
        #expect(record.counts == [.init(stage: .identityRefused, count: 3)])
    }

    @Test func boundsTheStoredRingAndReopensItFromAnotherDefaultsInstance() throws {
        let suite = "org.pacemark.tests.probeFailures.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let record = ProbeFailureRecord(defaults: defaults)
        for offset in 0..<55 {
            record.note(provider: .codex, builtIn: false, stage: offset < 5 ? .parse : .codexAppServer(.deadline),
                        at: t0.addingTimeInterval(Double(offset)))
        }
        let persisted = try #require(defaults.data(forKey: ProbeFailureRecord.storageKey))
        let entries = try JSONDecoder().decode([ProbeFailureRecord.Entry].self, from: persisted)
        #expect(entries.count == 50)
        #expect(entries.first?.timestamp == t0.addingTimeInterval(5))
        #expect(entries.last?.timestamp == t0.addingTimeInterval(54))

        let reopened = ProbeFailureRecord(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(reopened.counts == [.init(stage: .codexAppServer(.deadline), count: 50)])
        #expect(reopened.diagnosticLines() == record.diagnosticLines())
    }

    @Test func dumpAndFeedbackDiscardAllUntrustedValues() async throws {
        let forbidden = ["unique-account-7831", "private-721@example.com", "/Users/test/secret-cli",
                         "very-distinct-cli-output", "plan-with-private-data"]
        let key = AccountID(forbidden[0])
        let defaults = DemoMemoryDefaults()
        let record = ProbeFailureRecord(defaults: defaults)
        let capture = ClaudeCaptureTrace(
            print: .timedOut, ptyBoot: .unrecognized,
            ptyBootFingerprint: ClaudeBootFingerprint(rawByteCount: 1234, strippedText: forbidden[3])
        )
        let provider = ClaudeProvider(source: ScriptedFailureSource([(.unknownUI, capture)]), accountID: key)
        let account = ProviderAccount(id: key, providerID: .claude, label: forbidden[1])
        let grok = LaneProbe(id: .grok, accountID: .primary, lane: .serial("grok-cli"), order: ProbeOrder()) {
            .init(snapshot: UsageSnapshot(
                providerID: .grok, windows: [], planLabel: forbidden[4], accountEmail: forbidden[1],
                capturedAt: nil, freshness: .stale(.transient(forbidden[2]))
            ))
        }
        let store = UsageStore(
            providers: [provider, grok], preferences: Preferences(defaults: defaults),
            accounts: [account, .builtIn(for: .grok)], probeFailureRecord: record, now: { t0 },
            capturesAllAccounts: true
        )
        await store.refreshAll()
        record.note(provider: ProviderID(forbidden[2]), builtIn: false, stage: .parse, at: t0)

        let lines = record.diagnosticLines()
        let timestamp = ISO8601DateFormatter().string(from: t0)
        #expect(Set(lines) == [
            "timestamp=\(timestamp) provider=claude account=extra stage=claude.ptyBoot.unrecognized.afterPrint.timedOut",
            "timestamp=\(timestamp) provider=grok account=builtIn stage=transient",
        ])
        let diagnostics = FeedbackDiagnosticsCollector.diagnostics(
            store: store, platform: .init(appVersion: nil, operatingSystem: "macOS", architecture: nil), cliVersions: []
        )
        let counts = diagnostics.lines.filter { $0.hasPrefix("Probe failures ") }
        #expect(counts == ["Probe failures claude.ptyBoot.unrecognized.afterPrint.timedOut ×1", "Probe failures transient ×1"])

        let stored = try #require(defaults.data(forKey: ProbeFailureRecord.storageKey))
        let data = try #require(JSONSerialization.jsonObject(with: stored) as? [[String: Any]])
        #expect(data.allSatisfy { Set($0.keys) == ["timestamp", "provider", "account", "stage"] })
        let output = lines + diagnostics.lines + [String(decoding: stored, as: UTF8.self)]
        for value in forbidden { #expect(!output.contains { $0.contains(value) }) }
        #expect(!output.contains { $0.contains(capture.ptyBootFingerprint?.firstLineDigest ?? "unreachable") })
    }
}

private actor ScriptedFailureSource: ClaudeUsageSource {
    private var captures: [(ClaudePanelResult, ClaudeCaptureTrace)]
    private(set) var attemptCount = 0

    init(_ captures: [(ClaudePanelResult, ClaudeCaptureTrace)]) {
        self.captures = captures
    }

    func capturePanel() async -> ClaudePanelResult {
        Issue.record("The provider discarded the trace")
        return .transientCapture
    }

    func captureWithTrace() async -> (result: ClaudePanelResult, trace: ClaudeCaptureTrace) {
        attemptCount += 1
        guard !captures.isEmpty else {
            Issue.record("The provider started another capture")
            return (.transientCapture, .init())
        }
        return captures.removeFirst()
    }
}
