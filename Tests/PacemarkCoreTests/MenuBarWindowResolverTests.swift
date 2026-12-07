import Foundation
import Testing
@testable import PacemarkCore

struct MenuBarWindowResolverTests {
    // P1, P2
    @MainActor @Test func storedMeterLimitsUseWeeklyOnlyWhenTheChoiceIsMissing() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/settings-meter-defaults.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let encoded = try JSONSerialization.data(withJSONObject: #require(json["meterSelection"]))
        let defaults = DemoMemoryDefaults()
        defaults.set(encoded, forKey: Preferences.menuBarMetersKey)
        let preferences = Preferences(defaults: defaults)
        let now = DemoFixture.now
        let windows: [UsageWindow] = [
            .init(kind: .fiveHour, utilization: 90, resetsAt: now.addingTimeInterval(3600)),
            .init(kind: .weekly, utilization: 40, resetsAt: now.addingTimeInterval(86_400))
        ]
        let providers = [ProviderID.claude, .codex, .grok].map {
            StubProvider(id: $0, displayName: $0.displayName, snapshot: .live($0, windows: windows))
        }
        let store = UsageStore(providers: providers, preferences: preferences,
                               accountStorage: DemoAccountStorage(), now: { now })
        await store.refreshAll()
        let shown = store.menuBarMeterRows.filter(\.isShown)
        #expect(shown.map(\.item.window) == [.limit("weekly"), .auto])
        #expect(shown.map { store.menuBarReading(for: $0, at: now).selected?.value.window.kind } == [.weekly, .fiveHour])
        #expect(store.menuBarMeterSelection.hidden.first?.window == .limit("billing:Weekly"))
        #expect(defaults.data(forKey: Preferences.menuBarMetersKey) == encoded)

        let claude = try #require(shown.first)
        store.setMeterLabel("Work", for: claude)
        #expect(preferences.menuBarMeterSelection?.items.first?.savedWindow == nil)
        store.setMenuBarWindow(.limit("weekly"), for: claude)
        #expect(preferences.menuBarMeterSelection?.items.first?.savedWindow == .limit("weekly"))
    }

    @Test(arguments: [WindowKind.weekly, .billingPeriod(label: "Weekly", duration: 7 * 86_400),
                      .other("Gemini weekly")])
    func anUnsetChoiceFindsTheProvidersWeeklyWindow(kind: WindowKind) {
        let now = DemoFixture.now
        let windows: [UsageWindow] = [
            .init(kind: .fiveHour, utilization: 90, resetsAt: now.addingTimeInterval(3600)),
            .init(kind: kind, utilization: 40, resetsAt: now.addingTimeInterval(86_400)),
        ]
        let reading = MenuBarWindowResolver(
            snapshot: .live(.claude, windows: windows), choice: nil, ledgerChoice: .fiveHour,
            percentageMode: .remaining, now: now, showsCodexSparkCounters: false,
            showsAntigravityFiveHourWindows: true
        )
        #expect(reading.reportedLimit?.value.window.kind == kind)
        #expect(reading.selected?.value.window.kind == kind)
        #expect(!reading.isMissingLimit)
    }

    @MainActor @Test func unsetLimitsUseTheMeterReadingForGrokAndCopilot() async throws {
        let now = DemoFixture.now
        let grok = UsageSnapshot(providerID: .grok, windows: [
            .init(kind: .fiveHour, utilization: 65, resetsAt: now.addingTimeInterval(3600))
        ], planLabel: nil, capturedAt: now, freshness: .live, usesUnifiedGrokBilling: true)
        let snapshots = [grok, DemoFixture.copilotSnapshot]
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        preferences.setSurfaceEnabled(true, for: .copilotSubscription)
        let store = UsageStore(providers: snapshots.map {
            StubProvider(id: $0.providerID, displayName: $0.providerID.displayName, snapshot: $0)
        }, preferences: preferences, accountStorage: DemoAccountStorage(), now: { now })
        await store.refreshAll()

        for (snapshot, name) in zip(snapshots, ["5h", "Monthly"]) {
            let row = try #require(store.menuBarMeterRows.first { $0.key.providerID == snapshot.providerID })
            let reading = store.menuBarReading(for: row, at: now)
            let meter = try #require(store.menuBarMeters.first { $0.sourceAccountKey == row.key })
            #expect(row.item.savedWindow == nil)
            #expect(reading.reportedLimit?.detailLabel == name)
            #expect(reading.reportedLimit == reading.selected)
            #expect(!reading.isMissingLimit)
            #expect(meter.sourceWindowID == reading.reportedLimit?.value.window.kind.persistentID)
        }
    }

    @Test func autoPrefersEarlierProjectedRunOutEvenWithMoreQuotaLeft() {
        let now = Date()
        let snapshot = UsageSnapshot(providerID: .claude, windows: [
            .init(kind: .fiveHour, utilization: 60, resetsAt: now.addingTimeInterval(3 * 3600)),
            .init(kind: .weekly, utilization: 80, resetsAt: now.addingTimeInterval(4 * 86400))
        ], planLabel: nil, capturedAt: now, freshness: .live)
        let reading = MenuBarWindowResolver(snapshot: snapshot, choice: .auto, ledgerChoice: .weekly,
                                            percentageMode: .remaining, now: now, showsCodexSparkCounters: false,
                                            showsAntigravityFiveHourWindows: true)
        #expect(reading.selected?.value.window.kind == .fiveHour)
    }

    @Test func autoUsesTheFirstLeastRemainingLimitWhenStaleLimitsTie() {
        let now = Date()
        let windows = [WindowKind.fiveHour, .weekly].map {
            UsageWindow(kind: $0, utilization: 40, resetsAt: now.addingTimeInterval(1000))
        }
        let snapshot = UsageSnapshot.live(.claude, windows: windows).markedStale(.transient("Offline"))
        let result = MenuBarWindowResolver(snapshot: snapshot, choice: .auto, ledgerChoice: .weekly,
            percentageMode: .remaining, now: now, showsCodexSparkCounters: false, showsAntigravityFiveHourWindows: true)
        #expect(result.selected?.value.window.kind == result.ledger.windows.first?.value.window.kind)
        #expect(result.selected != nil)
    }

    @Test func resolvesAutoAndNamedLimits() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let reset = now.addingTimeInterval(8_000)
        let session = UsageWindow(kind: .fiveHour, utilization: 80, resetsAt: reset)
        let week = UsageWindow(kind: .weekly, utilization: 30, resetsAt: reset)
        let unavailableWeek = week.withFreshness(.unavailable(since: now))
        let unavailableSession = session.withFreshness(.unavailable(since: now))
        let weekly = MenuBarMeterWindow.limit(WindowKind.weekly.persistentID)

        let cases: [(choice: MenuBarMeterWindow?, windows: [UsageWindow],
                     selected: WindowKind?, reported: WindowKind?, missing: Bool, used: Int?)] = [
            (.auto, [session, week], .fiveHour, nil, false, 80),
            (nil, [session, unavailableWeek], .fiveHour, .fiveHour, false, 80),
            (weekly, [session, week], .weekly, .weekly, false, 30),
            (weekly, [session], .fiveHour, nil, true, 80),
            (weekly, [session, unavailableWeek], .fiveHour, .weekly, true, 80),
            (weekly, [unavailableSession, unavailableWeek], .weekly, .weekly, true, nil),
            (.auto, [unavailableSession, unavailableWeek], nil, nil, false, nil),
        ]
        for entry in cases {
            let snapshot = UsageSnapshot(providerID: .claude, windows: entry.windows,
                                         planLabel: nil, capturedAt: now, freshness: .live)
            let resolution = MenuBarWindowResolver(
                snapshot: snapshot, choice: entry.choice, ledgerChoice: .weekly,
                percentageMode: .used, now: now,
                showsCodexSparkCounters: false, showsAntigravityFiveHourWindows: true
            )
            let context = Comment(rawValue: "\(String(describing: entry.choice)), expected \(String(describing: entry.selected))")
            #expect(resolution.selected?.value.window.kind == entry.selected, context)
            #expect(resolution.reportedLimit?.value.window.kind == entry.reported, context)
            #expect(resolution.isMissingLimit == entry.missing, context)
            #expect(resolution.selected?.value.displayedPercentage == entry.used, context)
        }
    }
}
