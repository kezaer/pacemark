import AppKit
import SwiftUI
import Testing
@testable import Pacemark
@testable import PacemarkCore

@MainActor
@Suite(.sharedAppState, .serialized)
struct ProductLedgerLayoutTests {
    private let now = DemoFixture.now

    private enum ResetState: CaseIterable, Sendable {
        case live, staleWindow, retainedAccount, remembered, missed, unavailable, unknownSchedule
    }

    @Test(arguments: [
        WindowKind.fiveHour, .weekly, .billingPeriod(label: "Quarter", duration: 90 * 86_400),
        .unspecifiedBillingPeriod, .other("Extended"),
    ], ResetState.allCases)
    private func resetSurfacesUseTheSamePresentation(kind: WindowKind, state: ResetState) throws {
        let readAt = now.addingTimeInterval(-600)
        let deadline = now.addingTimeInterval(state == .missed ? -60 : 16 * 86_400)
        let schedule: ResetSchedule = state == .unknownSchedule ? .unresolved(.absent) : .scheduled(deadline)
        let retained = state == .retainedAccount || state == .remembered || state == .missed
        let remembered = state == .remembered || state == .missed
        let freshness: UsageWindowFreshness = switch state {
        case .staleWindow, .remembered, .missed: .stale(observedAt: readAt)
        case .unavailable: .unavailable(since: readAt)
        default: .live
        }
        let window = UsageWindow(kind: kind, utilization: 25, resetSchedule: schedule, freshness: freshness)
        let snapshot = UsageSnapshot(providerID: .grok, windows: [window], planLabel: nil, capturedAt: readAt,
                                     freshness: retained ? .stale(.transient("Retrying")) : .live)
        let health = ReadingHealth(snapshot: snapshot, isRemembered: remembered)
        let expected = ResetPresentation(window: window, now: now, health: health)

        let ledger = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now, isRemembered: remembered)
        let table = MenuBarWindowResolver(
            snapshot: snapshot, choice: .limit(kind.persistentID), ledgerChoice: .weekly, percentageMode: .remaining,
            now: now, showsCodexSparkCounters: true, showsAntigravityFiveHourWindows: true, isRemembered: remembered
        )
        let compact = CompactAccountRowRecipe(
            snapshot: snapshot, meterStyle: .default, percentageMode: .remaining, now: now,
            requiresStandardSection: false, showsCodexSparkCounters: true, isRemembered: remembered
        )
        let standard = UsageBarsStack(windows: [window], percentageMode: .remaining, now: now, dimmed: retained,
                                      meterStyle: .default, health: health)
        let cell = try #require(compact.placedWindows(columns: [kind]).first ?? nil)
        let meter = UsageBarView(window: window, percentageMode: .remaining, now: now,
                                 meterStyle: .default, reset: standard.reset(for: window))

        #expect(ledger.primary?.reset == expected)
        #expect(table.selected?.reset == expected)
        #expect(cell.reset == expected)
        #expect(meter.reset == expected)
        #expect(compact.accessibilityValue.contains(expected.spoken))
        if let help = expected.help {
            #expect(compact.tooltip.contains(help))
        }

        switch state {
        case .live, .remembered, .staleWindow, .retainedAccount:
            #expect(expected.text == "16d")
            #expect(expected.spoken == "resets in 16 days")
            #expect(expected.minutesRemaining == 23_040)
            let later = ResetPresentation(window: window, now: now.addingTimeInterval(60), health: health)
            #expect(later.minutesRemaining == expected.minutesRemaining - 1)
        case .missed:
            #expect(expected.isMissed)
            #expect(expected.spoken.hasPrefix("Reset "))
        case .unavailable, .unknownSchedule:
            #expect(expected.text == nil)
            #expect(expected.help == nil)
        }
    }

    // P5
    // P6
    @Test(arguments: [1, 2])
    func everySubscriptionUsesTheSameSingleAndGroupedQuotaRows(columns: Int) async throws {
        let fixture = DemoFixture.multiFixture(for: .sixProviders)
        #expect(Set(fixture.accounts.map(\.providerID)) == Set(DemoFixture.registeredProviderOrder))
        let width = LedgerMetrics.columnWidth(for: columns)
        for (account, provider) in zip(fixture.accounts, fixture.providers) {
            let snapshot = await provider.fetchSnapshot()
            let known = try #require(snapshot.windows.first)
            let single = UsageSnapshot(providerID: account.providerID, windows: [known], planLabel: snapshot.planLabel,
                                       capturedAt: now, freshness: .live)
            let secondKind: WindowKind = known.kind == .weekly ? .fiveHour : .weekly
            let second = UsageWindow(kind: secondKind, utilization: 30, resetsAt: now.addingTimeInterval(3600))
            let multiple = UsageSnapshot(providerID: account.providerID, windows: [known, second],
                                         planLabel: snapshot.planLabel, capturedAt: now, freshness: .live)
            for (snapshot, count) in [(single, 1), (multiple, 2)] {
                let entry = ProviderAccountEntry(account: account, snapshot: snapshot, kind: .engine)
                let reading = presentation(entry)
                let section = LedgerSectionView(
                    provider: account.providerID, name: account.providerID.displayName, entries: [entry], fragment: nil,
                    capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
                    readings: [account.key: reading], width: width
                )
                let rows = frames(of: section, width: width)
                let frames = try #require(rows[account.key.description])
                let identity = try #require(frames[.nameLine])
                #expect(identity.height == LedgerMetrics.accountContentHeight, "\(account.providerID)")
                #expect(reading.shownWindows.count == count, "\(account.providerID)")
                #expect((reading.inlineWindow != nil) == (count == 1), "\(account.providerID)")
                #expect((frames[.limitRule] != nil) == (count == 2), "\(account.providerID)")
                #expect((frames[.detailLabel] != nil) == (count == 2), "\(account.providerID)")
            }
        }
    }

    // P7
    @Test(arguments: [1, 2])
    func everyFixtureWindowHasRoomForItsSingleQuotaHeading(columns: Int) async throws {
        let width = LedgerMetrics.columnWidth(for: columns)
        let font = NSFont.systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        let headings = Set(await fixtureWindows().compactMap(\.column))
        #expect(headings.isSuperset(of: ["5h", "Week"]))
        let readingWidth = min(LedgerMetrics.readingWidth, width - 2 * PDS.Metrics.cardHorizontalInset)
        for column in headings.sorted() {
            let heading = "Pace · \(column)"
            for percentage in ["Left", "Used"] {
                let available = readingWidth - LedgerMetrics.resetWidth - LedgerMetrics.rowGap - PDS.Space.m
                    - textWidth(percentage, font: font)
                #expect(textWidth(heading, font: font) * 0.84 <= available,
                        "\(columns) columns: \(heading) beside \(percentage) has \(available) pt")
            }
        }
    }

    // P7
    @Test(arguments: [1, 2], UsagePercentageMode.allCases)
    func anUnknownBillingPeriodUsesThePlainPaceHeading(columns: Int, mode: UsagePercentageMode) throws {
        let kind = BillingPeriodWindowClassifier.kind(periodType: nil, durationSeconds: nil)
        let window = UsageWindow(kind: kind, utilization: 30, resetsAt: now.addingTimeInterval(3_600))
        let snapshot = UsageSnapshot(providerID: .grok, windows: [window], planLabel: nil, capturedAt: now, freshness: .live)
        let width = LedgerMetrics.columnWidth(for: columns)
        let entry = entry(snapshot, label: "Main", kind: .engine)
        let section = LedgerSectionView(provider: .grok, name: "Grok", entries: [entry], fragment: nil,
                                        capability: nil, percentageMode: mode, now: now,
                                        paceTolerance: .default, width: width)
        let rows = frames(of: section, width: width)
        let heading = "Pace"
        let pace = try #require(rows[heading]?[.paceHeading])
        let percentage = try #require(rows[mode == .used ? "Used" : "Left"]?[.percentageHeading])
        let reset = try #require(rows["Resets"]?[.resetHeading])
        let font = NSFont.systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        #expect(pace.width + 1 >= textWidth(heading, font: font))
        #expect(percentage.minX - pace.maxX + 1 >= PDS.Space.m)
        #expect(reset.minX - percentage.maxX + 1 >= LedgerMetrics.rowGap)
    }

    // P7
    @Test(arguments: [1, 2])
    func fixtureNamesFitOrElideLongAddresses(columns: Int) async throws {
        let width = LedgerMetrics.columnWidth(for: columns)
        let fixture = DemoFixture.multiFixture(for: .sixProviders, includesLedgerDetails: true)
        for (account, provider) in zip(fixture.accounts, fixture.providers) {
            let entry = ProviderAccountEntry(account: account, snapshot: await provider.fetchSnapshot(),
                                             kind: .engine)
            let reading = presentation(entry)
            let identity = LedgerSectionView.identity(for: entry, usesEmailAsName: true)
            let section = LedgerSectionView(
                provider: account.providerID, name: account.providerID.displayName, entries: [entry], fragment: nil,
                capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default, usesEmailAsName: true,
                readings: [account.key: reading], width: width
            )
            let rows = frames(of: section, width: width)
            let name = try #require(rows[account.key.description]?[.name])
            let reference = LedgerIdentityNameLine(title: identity.title, frameID: "reference")
            let natural = try #require(frames(of: reference, width: width)["reference"]?[.name])
            let nameBudget = width - 2 * PDS.Metrics.cardHorizontalInset - LedgerMetrics.readingWidth - LedgerMetrics.rowGap
            let context = "\(columns) columns: \(identity.title), \(name.width) vs \(natural.width) pt"
            if identity.isEmailTitle && natural.width > nameBudget + 0.5 {
                // P7 allows a long address to elide. It should use the available track
                // after yielding optional metadata, up to the next complete glyph.
                #expect(name.width < natural.width, Comment(rawValue: context))
                #expect(name.width >= nameBudget - PDS.Space.l, Comment(rawValue: context))
            } else {
                #expect(name.width + 0.5 >= natural.width, Comment(rawValue: context))
            }
        }
    }

    // P7
    @Test(arguments: [1, 2])
    func fixtureResetAndDetailLabelsFitBothWidths(columns: Int) async {
        let width = LedgerMetrics.columnWidth(for: columns)
        let available = width - 2 * PDS.Metrics.cardHorizontalInset - LedgerMetrics.readingWidth
            - LedgerMetrics.limitLabelInset - LedgerMetrics.rowGap
        let font = LedgerMetrics.statusFont
        let windows = await fixtureWindows()
        let labels = Set(windows.map(\.detailLabel))
        let times = Set(windows.compactMap { $0.reset.text })
        #expect(labels.isSuperset(of: ["5h", "Weekly", "Fable"]))
        #expect(times.count > 10)
        for label in labels.sorted() {
            #expect(textWidth(label, font: font) <= available, "\(columns) columns: \(label)")
        }
        for time in times.sorted() {
            #expect(textWidth(time, font: .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular))
                    <= LedgerMetrics.resetWidth, "\(columns) columns: \(time)")
        }
    }

    // P11, P17
    @Test(arguments: [1, 2])
    func codexResetChipStaysAtThePaceEdgeAcrossRowShapes(columns: Int) throws {
        let width = LedgerMetrics.columnWidth(for: columns)
        let limits = DemoFixture.codexSnapshot.windows + [
            UsageWindow(kind: .fiveHour, utilization: 25, resetsAt: now.addingTimeInterval(3_600))
        ]
        let actions = LedgerAccountActions(retry: { _ in }, canMakeMain: { _ in false }, makeMain: { _ in }, settings: {})
        for count in [1, 2] {
            for credit in [4, 120] {
                let live = UsageSnapshot(providerID: .codex, windows: Array(limits.prefix(count)),
                                         planLabel: "Pro Lite", bankedResets: credit, capturedAt: now, freshness: .live)
                for (snapshot, kind) in [(live, DisplayAccountKind.engine),
                                         (live.markedStale(.transient("Unavailable")), .engine),
                                         (live, .remembered)] {
                    let entry = entry(snapshot, label: "Work", kind: kind)
                    let offer = UsageStore.ManualResetStatus.available(.init(account: entry.account.key, generation: 0))
                    let reading = presentation(entry, resetStatus: offer)
                    let section = LedgerSectionView(
                        provider: .codex, name: "Codex", entries: [entry], fragment: nil, capability: nil,
                        percentageMode: .remaining, now: now, paceTolerance: .default, actions: actions,
                        readings: [entry.account.key: reading], width: width
                    )
                    let rows = frames(of: section, width: width)
                    let frames = try #require(rows[entry.account.key.description])
                    let chip = try #require(frames[.resetButton] ?? frames[.bankedChip])
                    let identity = try #require(frames[.nameLine])
                    let paceLeading = identity.maxX - LedgerMetrics.readingWidth
                    #expect(abs(paceLeading - chip.maxX - 12) <= 1, "\(columns) columns, \(count) limits, \(kind)")
                    let name = try #require(frames[.name])
                    let capCentre = name.maxY - 3 - PopoverLedgerType.nameFont.capHeight / 2
                    #expect(abs(chip.midY - capCentre) <= 1)
                }
            }
        }
    }

    private func fixtureWindows() async -> [LedgerRowRecipe.Window] {
        var windows: [LedgerRowRecipe.Window] = []
        for scenario in DemoFixture.MultiAccountScenario.allCases {
            let fixture = DemoFixture.multiFixture(for: scenario, includesLedgerDetails: true)
            for provider in fixture.providers {
                let snapshot = await provider.fetchSnapshot()
                let recipe = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now,
                                             showsCodexSparkCounters: true)
                windows.append(contentsOf: recipe.windows)
            }
        }
        return windows
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func frames(of view: some View, width: CGFloat) -> [String: [LedgerFramePart: CGRect]] {
        var rows: [String: [LedgerFramePart: CGRect]] = [:]
        let host = NSHostingView(rootView: view.frame(width: width)
            .environment(\.ledgerFrameProbe, LedgerFrameProbe { key, part, frame in
                rows[key, default: [:]][part] = frame
            }))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        return rows
    }

    private func entry(_ snapshot: UsageSnapshot, label: String, kind: DisplayAccountKind) -> ProviderAccountEntry {
        let account = ProviderAccount(id: AccountID("layout"), providerID: snapshot.providerID, label: label)
        return ProviderAccountEntry(account: account, snapshot: snapshot, kind: kind)
    }

    private func presentation(
        _ entry: ProviderAccountEntry, resetStatus: UsageStore.ManualResetStatus? = nil
    ) -> LedgerAccountPresentation {
        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining, now: now, paceTolerance: .default)
        let recovery = LedgerAccountRow.recovery(for: entry, health: recipe.health, capabilityMessage: nil)
        return LedgerAccountPresentation(recipe: recipe, recovery: recovery, resetStatus: resetStatus)
    }
}
