import AppKit
import CoreText
import SwiftUI
import Testing
@testable import Pacemark
@testable import PacemarkCore

@MainActor
@Suite(.sharedAppState, .serialized)
struct LedgerHostedGeometryTests {
    private let now = DemoFixture.now

    @Test func overflowMenuFitsTheLedgerRowBudget() {
        let menu = PDSOverflowMenu("Account actions") { Button("Check Now") {} }
            .environment(\.insidePDSCard, true)
        let size = NSHostingView(rootView: menu).fittingSize
        #expect(size.width == PDS.Metrics.compactGlyphTarget)
        #expect(size.height == PDS.Metrics.compactGlyphTarget)
    }

    @Test func zeroColumnsUseTheSingleColumnWidth() {
        #expect(LedgerMetrics.columnWidth(for: 0) == LedgerMetrics.columnWidth(for: 1))
    }

    enum DragOrigin: CaseIterable {
        case detail, emptyArea, name
    }

    @Test(arguments: DragOrigin.allCases)
    func singleAccountContentDragsTheProvider(origin: DragOrigin) async throws {
        let hosted = try await hostedReorder()
        defer { hosted.close() }
        let start = try hosted.dragOrigin(origin)
        let target = try hosted.frame(.nameLine, provider: .grok)
        try await hosted.mouse(.leftMouseDown, at: start)
        try await hosted.mouse(.leftMouseDragged, at: CGPoint(x: target.midX, y: target.midY))
        #expect(hosted.reorder.preview?.order == [.grok, .claude])
        try await hosted.mouse(.leftMouseUp, at: CGPoint(x: target.midX, y: target.midY))
        #expect(hosted.store.providerOrder == [.grok, .claude])
    }

    @Test func escapeCancelsACardDragAndCheckNowStillClicks() async throws {
        let hosted = try await hostedReorder()
        defer { hosted.close() }
        let button = try hosted.frame(.recoveryChip, provider: .grok)
        let click = CGPoint(x: button.midX, y: button.midY)
        try await hosted.mouse(.leftMouseDown, at: click)
        try await hosted.mouse(.leftMouseUp, at: click)
        #expect(hosted.retryCount == 1)
        #expect(hosted.reorder.preview == nil)
        #expect(hosted.store.providerOrder == [.claude, .grok])

        let body = try hosted.frame(.detailLabel, provider: .claude)
        let away = CGPoint(x: body.midX, y: body.midY)
        try await hosted.mouse(.leftMouseDown, at: click)
        try await hosted.mouse(.leftMouseDragged, at: away)
        #expect(hosted.reorder.preview == nil)
        try await hosted.mouse(.leftMouseUp, at: away)
        #expect(hosted.retryCount == 1)

        let header = try hosted.header(.claude)
        let start = CGPoint(x: header.midX, y: header.midY)
        try await hosted.mouse(.leftMouseDown, at: start)
        try await hosted.mouse(.leftMouseDragged, at: click)
        try #require(hosted.reorder.preview != nil)
        try await hosted.escape()
        #expect(hosted.reorder.preview == nil)
        try await hosted.mouse(.leftMouseUp, at: click)
        #expect(hosted.store.providerOrder == [.claude, .grok])
        #expect(hosted.retryCount == 1)
    }

    @Test func draggingTheHeaderReordersTheProvider() async throws {
        let hosted = try await hostedReorder()
        defer { hosted.close() }
        let header = try hosted.header(.grok)
        let target = try hosted.frame(.nameLine, provider: .claude)
        let end = CGPoint(x: target.midX, y: target.midY)
        try await hosted.mouse(.leftMouseDown, at: CGPoint(x: header.midX, y: header.midY))
        try await hosted.mouse(.leftMouseDragged, at: end)
        let preview = try #require(hosted.reorder.preview)
        #expect(preview.order == [.grok, .claude])
        try await hosted.mouse(.leftMouseUp, at: end)
        #expect(hosted.store.providerOrder == [.grok, .claude])
        #expect(hosted.retryCount == 0)
    }

    @Test func thePopoverRegistersCursorRegionsForRenderedCardsAndControls() async throws {
        let hosted = try await hostedReorder()
        defer { hosted.close() }
        await hosted.mount(PopoverView(store: hosted.store, onOpenSettings: { _ in }))
        let cursor = try #require(hosted.window.contentView.flatMap(PopoverCardCursorTrackingView.find(in:)))
        let body = try hosted.frame(.detailLabel, provider: .claude)
        let button = try hosted.frame(.recoveryChip, provider: .grok)
        let status = try hosted.frame(.status, provider: .grok)

        func cursorFor(_ frame: CGRect) -> PopoverCardCursorPolicy.Cursor {
            let location = CGPoint(x: frame.midX, y: hosted.window.frame.height - frame.midY)
            return cursor.cursor(at: cursor.convert(location, from: nil))
        }

        #expect(cursorFor(try hosted.header(.claude)) == .openHand)
        #expect(cursorFor(body) == .openHand)
        #expect(cursorFor(button) == .arrow)
        #expect(cursorFor(status) == .openHand)
    }

    enum AccountDragOrigin: CaseIterable { case name, plan, detail }
    enum CardDragOrigin: CaseIterable { case header, topPadding, bottomPadding, betweenAccounts }

    @Test(arguments: CardDragOrigin.allCases)
    func draggingOutsideTheAccountBlocksMovesTheMultiAccountCard(origin: CardDragOrigin) async throws {
        let fixture = DemoFixture.multiFixture(for: .multiTwo)
        let store = UsageStore(providers: fixture.providers, preferences: Preferences(defaults: DemoMemoryDefaults()),
                               accounts: fixture.accounts, previewAccountLayout: .ledger)
        await store.refreshAll()
        let hosted = HostedReorder(store: store)
        defer { hosted.close() }
        await hosted.mount(PopoverView(store: store, onOpenSettings: { _ in }))
        let accounts = store.displayAccounts(for: .claude).map(\.key)
        let first = try hosted.frame(.accountBlock, account: #require(accounts.first))
        let last = try hosted.frame(.accountBlock, account: #require(accounts.last))
        let card = try hosted.card(.claude)
        let header = try hosted.header(.claude)
        let y = switch origin {
        case .header: header.midY
        case .topPadding: (card.minY + header.minY) / 2
        case .bottomPadding: (last.maxY + card.maxY) / 2
        case .betweenAccounts: (first.maxY + last.minY) / 2
        }
        let target = try hosted.header(.codex)
        let drop = CGPoint(x: target.midX, y: target.midY)
        try await hosted.mouse(.leftMouseDown, at: CGPoint(x: header.midX, y: y))
        try await hosted.mouse(.leftMouseDragged, at: drop)
        try await hosted.mouse(.leftMouseUp, at: drop)
        #expect(store.providerOrder == [.codex, .claude])
        #expect(store.displayAccounts(for: .claude).map(\.key) == accounts)
    }

    @Test(arguments: AccountDragOrigin.allCases)
    func draggingAnAccountBlockMovesItAndAnOutsideDropCancels(origin: AccountDragOrigin) async throws {
        let fixture = DemoFixture.multiFixture(for: .multiTwo)
        let store = UsageStore(providers: fixture.providers, preferences: Preferences(defaults: DemoMemoryDefaults()),
                               accounts: fixture.accounts, previewAccountLayout: .ledger)
        await store.refreshAll()
        let hosted = HostedReorder(store: store)
        defer { hosted.close() }
        await hosted.mount(PopoverView(store: store, onOpenSettings: { _ in }))
        let accounts = store.displayAccounts(for: .claude).map(\.key)
        let main = try #require(accounts.first)
        let work = try #require(accounts.last)
        let mainName = try hosted.frame(.name, account: main)
        let part: LedgerFramePart = switch origin {
        case .name: .name
        case .plan: .plan
        case .detail: .detailLabel
        }
        let workName = try hosted.frame(part, account: work)
        let cursor = try #require(hosted.window.contentView.flatMap(PopoverCardCursorTrackingView.find(in:)))
        let pointer = CGPoint(x: workName.midX, y: hosted.window.frame.height - workName.midY)
        #expect(cursor.cursor(at: cursor.convert(pointer, from: nil)) == .openHand)
        let start = CGPoint(x: workName.midX, y: workName.midY)
        let drop = CGPoint(x: mainName.midX, y: mainName.midY)
        let outside = CGPoint(x: 1, y: 1)
        try await hosted.mouse(.leftMouseDown, at: start)
        try await hosted.mouse(.leftMouseDragged, at: drop)
        try await hosted.mouse(.leftMouseDragged, at: outside)
        try await hosted.mouse(.leftMouseUp, at: outside)
        #expect(store.displayAccounts(for: .claude).map(\.key) == accounts)

        try await hosted.mouse(.leftMouseDown, at: start)
        try await hosted.mouse(.leftMouseDragged, at: drop)
        try await hosted.mouse(.leftMouseUp, at: drop)
        #expect(store.displayAccounts(for: .claude).map(\.key) == [work, main])
        #expect(store.menuBarMeters.filter { $0.sourceAccountKey?.providerID == .claude }.map(\.sourceAccountKey) == [work, main])
        #expect(store.displayPrimaryKey(for: .claude) == main)
        #expect(store.providerOrder == [.claude, .codex])
    }

    private func hostedReorder() async throws -> HostedReorder {
        let claude = entry(DemoFixture.claudeSnapshot)
        let grok = entry(.stale(for: .grok, reason: .providerSetup(.grokTransientCapture)))
        let entries = [ProviderID.claude: claude, .grok: grok]
        let readings = Dictionary(uniqueKeysWithValues: entries.values.map { ($0.account.key, presentation($0)) })
        let providers = [ProviderID.claude, .grok].compactMap { entries[$0] }.map { entry in
            DemoUsageProvider(id: entry.account.providerID, displayName: entry.account.providerID.displayName,
                              snapshot: entry.snapshot, accountID: entry.account.id)
        }
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        for provider in entries.keys {
            if let surface = UsageSurface.subscription(for: provider) {
                preferences.setSurfaceEnabled(true, for: surface)
            }
        }
        let store = UsageStore(providers: providers, preferences: preferences,
                               accounts: entries.values.map(\.account), previewAccountLayout: .ledger)
        await store.refreshAll()
        let order = [ProviderID.claude, .grok]
        try #require(store.providerOrder == order)
        let hosted = HostedReorder(store: store)
        let slots = order.flatMap { provider in
            LedgerSectionView.slots(provider: provider, entries: entries[provider].map { [$0] } ?? [], readings: readings)
        }
        let plan = AccountColumnsPlan(columnCount: 1, splitIndex: slots.count, itemIDs: slots.map(\.id), generation: 0)
        let actions = LedgerAccountActions(retry: { [weak hosted] _ in hosted?.retryCount += 1 },
                                           canMakeMain: { _ in false }, makeMain: { _ in }, settings: {})
        let grid = PopoverProviderGrid(baseSlots: slots, basePlan: plan, metrics: LedgerMetrics.columns,
                                       viewportHeight: hosted.window.frame.height, reorder: hosted.reorder,
                                       columns: PopoverPlanModel(cap: 640), store: store) { fragment, drag in
            if let provider = fragment.providerID, let entry = entries[provider] {
                LedgerSectionView(provider: provider, name: provider.displayName, entries: [entry], fragment: nil,
                                  capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
                                  actions: actions, readings: readings, cardDrag: drag)
            }
        }
        await hosted.mount(grid)
        return hosted
    }

    @MainActor private final class HostedReorder {
        let store: UsageStore
        let reorder = PopoverProviderReorder()
        let window = TestHostWindow(size: CGSize(width: LedgerMetrics.columnWidth(for: 1), height: 300))
        private var frames: [String: [LedgerFramePart: CGRect]] = [:]
        var retryCount = 0

        init(store: UsageStore) { self.store = store }

        func mount(_ view: some View) async {
            let size = window.frame.size
            reorder.viewport = CGRect(origin: .zero, size: size)
            frames.removeAll()
            window.contentView = NSHostingView(rootView: view
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .transaction { $0.disablesAnimations = true }
                .environment(\.ledgerFrameProbe, LedgerFrameProbe { [weak self] key, part, frame in
                    self?.frames[key, default: [:]][part] = frame
                }))
            window.orderFrontRegardless()
            await settle()
        }

        func frame(_ part: LedgerFramePart, provider: ProviderID) throws -> CGRect {
            try frame(part, account: ProviderAccount.builtIn(for: provider).key)
        }

        func frame(_ part: LedgerFramePart, account: AccountKey) throws -> CGRect {
            try frame(part, row: account.description)
        }

        func frame(_ part: LedgerFramePart, row: String) throws -> CGRect {
            try #require(frames[row]?[part], "Missing \(row) \(part.rawValue)")
        }

        func header(_ provider: ProviderID) throws -> CGRect {
            try #require(frames[provider.raw]?[.cardMark])
        }

        func card(_ provider: ProviderID) throws -> CGRect {
            try #require(frames[provider.raw]?[.cardBounds])
        }

        func dragOrigin(_ origin: DragOrigin) throws -> CGPoint {
            switch origin {
            case .detail:
                let text = try frame(.detailLabel, provider: .claude)
                return CGPoint(x: text.midX, y: text.midY)
            case .emptyArea:
                let row = try frame(.nameLine, provider: .claude)
                return CGPoint(x: row.maxX - PDS.Space.xs, y: row.midY)
            case .name:
                let text = try frame(.name, provider: .claude)
                return CGPoint(x: text.midX, y: text.midY)
            }
        }

        func mouse(_ type: NSEvent.EventType, at point: CGPoint) async throws {
            let location = CGPoint(x: point.x, y: window.frame.height - point.y)
            let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: false)
            await settle()
        }

        func escape() async throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                     isARepeat: false, keyCode: 53))
            NSApp.postEvent(event, atStart: false)
            await settle()
        }

        private func settle() async {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(45))
        }

        func close() {
            reorder.close()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    @Test(arguments: [1, 2], UsagePercentageMode.allCases)
    func readingHeadingsFitEveryDemoWindow(columns: Int, mode: UsagePercentageMode) async throws {
        let fixture = DemoFixture.multiFixture(for: .sixProviders)
        #expect(fixture.accounts.map(\.providerID) == DemoFixture.registeredProviderOrder)
        let expectedLabels = [
            "fiveHour": "5h", "weekly": "Week", "other:Weekly (Fable)": "Fable",
            "billing:Weekly": "Week", "billing:Monthly": "Month",
            "billing:Cursor Models": "Models", "billing:Other Models": "Models",
            "other:Gemini 5h": "Gemini 5h", "other:Gemini weekly": "Gemini wk",
            "other:Other 5h": "Other 5h", "other:Other weekly": "Other wk",
        ]
        var snapshots = [DemoFixture.claudeSnapshot]
        for provider in fixture.providers {
            snapshots.append(await provider.fetchSnapshot())
        }
        var checkedKinds = Set<String>()
        for snapshot in snapshots {
            if snapshot.windows.count > 1 {
                try checkReadingHeadings(snapshot, pace: "Pace", columns: columns, mode: mode)
            }
            // Hiding sibling limits moves any of these labels into the card header.
            for window in snapshot.windows {
                let id = window.kind.persistentID
                let label = try #require(expectedLabels[id], "Add a heading expectation for \(id)")
                checkedKinds.insert(id)
                try checkReadingHeadings(snapshot.replacingWindows([window]), pace: "Pace · \(label)",
                                         columns: columns, mode: mode)
            }
        }
        #expect(checkedKinds == Set(expectedLabels.keys))
    }

    @Test(arguments: [1, 2], UsagePercentageMode.allCases)
    func unknownBillingPeriodAndLongNamesFit(columns: Int, mode: UsagePercentageMode) throws {
        let snapshot = DemoFixture.grokSnapshot
        let deadline = now.addingTimeInterval(3_600)
        let period = BillingPeriodWindowClassifier.kind(periodType: nil, durationSeconds: nil)
        let window = UsageWindow(kind: period, utilization: 44, resetsAt: deadline)
        try checkReadingHeadings(snapshot.replacingWindows([window]), pace: "Pace",
                                 columns: columns, mode: mode)
        try checkReadingHeadings(snapshot.replacingWindows([window], freshness: .stale(.transient("Retrying"))),
                                 pace: "Pace", columns: columns, mode: mode)

        let longName = WindowKind.other("A provider-supplied window name too long for the header")
        let longWindow = UsageWindow(kind: longName, utilization: 44, resetsAt: deadline)
        try checkReadingHeadings(snapshot.replacingWindows([longWindow]), pace: "Pace",
                                 columns: columns, mode: mode)
    }

    private func checkReadingHeadings(
        _ snapshot: UsageSnapshot, pace: String, columns: Int, mode: UsagePercentageMode
    ) throws {
        let reset = "Resets"
        let provider = snapshot.providerID
        let entry = ProviderAccountEntry(account: .builtIn(for: provider), snapshot: snapshot)
        let width = LedgerMetrics.columnWidth(for: columns)
        let section = LedgerSectionView(provider: provider, name: provider.displayName,
                                        entries: [entry], fragment: nil, capability: nil,
                                        percentageMode: mode, now: now, paceTolerance: .default, width: width)
        let (_, frames) = hostedCard(section, width: width)
        let percentage = mode == .used ? "Used" : "Left"
        let context = "\(provider.displayName), \(columns) columns, \(percentage), \(pace)"
        let paceFrame = try #require(frames[pace]?[.paceHeading], "\(context) rendered \(frames.keys.sorted())")
        let percentFrame = try #require(frames[percentage]?[.percentageHeading], "\(context)")
        let resetFrame = try #require(frames[reset]?[.resetHeading], "\(context)")
        let font = NSFont.systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        // The host can round to a whole point at 1x and a half point at 2x.
        let pixel = 1 / max(NSScreen.main?.backingScaleFactor ?? 1, 1)
        for (text, frame) in [(pace, paceFrame), (percentage, percentFrame), (reset, resetFrame)] {
            let naturalWidth = (text as NSString).size(withAttributes: [.font: font]).width
            #expect(frame.width + pixel >= naturalWidth, "\(context): \(text) has \(frame.width) pt, needs \(naturalWidth) pt")
        }
        #expect(percentFrame.minX - paceFrame.maxX + pixel >= PDS.Space.m, "\(context)")
        #expect(resetFrame.minX - percentFrame.maxX + pixel >= LedgerMetrics.rowGap, "\(context)")
    }

    @Test func signInFixtureStatusFitsEveryProvider() async throws {
        let fixture = DemoFixture.multiFixture(for: .signIn)
        for (account, provider) in zip(fixture.accounts, fixture.providers) {
            let entry = ProviderAccountEntry(account: account, snapshot: await provider.fetchSnapshot(),
                                             kind: .engine)
            let reading = presentation(entry)
            var frames: [LedgerFramePart: CGRect] = [:]
            let section = LedgerSectionView(provider: account.providerID, name: account.providerID.displayName,
                                            entries: [entry], fragment: nil, capability: nil, percentageMode: .remaining,
                                            now: now, paceTolerance: .default, readings: [account.key: reading])
                .frame(width: LedgerMetrics.columnWidth(for: 1))
                .environment(\.ledgerFrameProbe, LedgerFrameProbe { _, part, frame in frames[part] = frame })
            let host = NSHostingView(rootView: section)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()

            try #require(reading.wrapsNameLineMessage, "\(account.providerID) fixture should allow a wrapped status")
            try checkAccount(frames, reading: reading, key: account.key, name: account.compactAccountName)
        }
    }

    @Test(arguments: [ProviderSetupOutcome.grokRejectedAuth, .codexRejectedAuth])
    func reauthenticationSentenceFitsBelowTheName(_ outcome: ProviderSetupOutcome) throws {
        let provider: ProviderID = outcome == .grokRejectedAuth ? .grok : .codex
        let entry = entry(.stale(for: provider, reason: .providerSetup(outcome)), label: "Main")
        let reading = presentation(entry)
        let section = LedgerSectionView(
            provider: provider, name: provider.displayName, entries: [entry], fragment: nil,
            capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
            readings: [entry.account.key: reading]
        )
        let (_, rows) = hostedCard(section)
        let frames = try #require(rows[entry.account.key.description])
        let message = ProviderSignInCopy.status(for: provider, again: true)
        #expect(reading.helpLineMessage == message)
        #expect(reading.nameLineMessage == nil)
        try checkAccount(frames, reading: reading, key: entry.account.key, name: entry.account.compactAccountName)
        let name = try #require(frames[.name])
        let status = try #require(frames[.status])
        let action = try #require(frames[.recoveryChip])
        let textWidth = (message as NSString).size(withAttributes: [.font: LedgerMetrics.statusFont]).width
        #expect(status.minY >= name.maxY)
        #expect(status.width + 0.5 >= textWidth, "\(message) has \(status.width) pt, needs \(textWidth) pt")
        #expect(name.maxX <= action.minX)
        #expect(action.maxY <= status.minY)
    }

    // P17: Inspect rendered text and chip edges at both popover widths and backing scales.
    @Test(arguments: [1.0, 2.0] as [CGFloat], [1, 2])
    func lastAccountRowKeepsTheOpticalCardInset(scale: CGFloat, columns: Int) throws {
        let inline = entry(DemoFixture.codexSnapshot, label: "Main")
        let nameOnly = entry(.pending(for: .antigravity), label: "Main")
        let grok = entry(.stale(for: .grok, reason: .providerSetup(.grokTransientCapture)), label: "Main")
        let grouped = entry(DemoFixture.claudeSnapshot, label: "Work")
        let stale = entry(DemoFixture.codexSnapshot.markedStale(.transient("Unavailable")), label: "Stale")
        let signedOut = entry(.stale(for: .grok, reason: .providerSetup(.grokAuthAbsent)), label: "Grok")
        let returning = entry(.stale(for: .grok, reason: .providerSetup(.grokRejectedAuth)), label: "Main")
        let credit = entry(UsageSnapshot(
            providerID: .codex, windows: inline.snapshot.windows, planLabel: "Prolite",
            bankedResets: 4, capturedAt: now, freshness: .live
        ), label: "100")
        let reset = UsageStore.ManualResetStatus.available(.init(account: credit.account.key, generation: 0))
        let capability = try #require(capabilityRecoveryPresentation(state: .confirmedAbsent, hasActiveSetupSession: false))
        let setups = [
            presentation(signedOut),
            presentation(signedOut, recovery: .init(message: "Sign in", chips: [.tryAgain], wrapsStatus: true)),
            presentation(signedOut, recovery: .init(message: "Sign in again", canContinue: true)),
        ]
        // An empty status leaves only the name painted in the row.
        let nameOnlyReading = presentation(nameOnly, recovery: .init(message: ""))
        let grokReading = presentation(grok)
        try #require(grokReading.nameLineMessage == ProviderSetupOutcome.grokTransientCapture.message)
        try #require(grokReading.recovery.chips.map(\.label) == ["Check Now"])
        let examples: [(String, ProviderAccountEntry, LedgerAccountPresentation, [LedgerFramePart])] = [
            ("name only", nameOnly, nameOnlyReading, [.name]),
            ("Grok Check Now", grok, grokReading, [.name, .status, .badge, .recoveryChip]),
            ("one limit", inline, presentation(inline), [.name, .plan]),
            ("grouped limits", grouped, presentation(grouped), [.detailLabel, .limitRule]),
            ("last detail line", returning, presentation(returning), [.status]),
            ("stale reading", stale, presentation(stale), [.name, .badge]),
            ("plan and banked reset", credit, presentation(credit), [.name, .plan, .bankedChip]),
            ("banked reset feedback", credit, presentation(credit, resetStatus: reset, resetFeedback: "Try again."), [.resetFeedback]),
            ("hidden limits", inline, presentation(inline, hidden: Set(inline.snapshot.windows.map(\.kind.persistentID))), [.name, .plan]),
            ("help with action", inline, presentation(inline, recovery: .init(message: "Sign in again", canContinue: true)),
             [.status, .continueSetup]),
            ("wrapped sign-in", signedOut, setups[0], [.status, .recoveryChip, .overflow]),
            ("short sign-in in a wrapping slot", signedOut, setups[1], [.status, .recoveryChip]),
            ("setup", signedOut, setups[2], [.name, .status, .continueSetup]),
            ("capability recovery", grouped, presentation(grouped), [.detailLabel, .limitRule]),
        ]
        for (label, entry, reading, parts) in examples {
            let provider = entry.account.providerID
            let recoveryInHeader = label == "capability recovery" ? capability : nil
            let section = LedgerSectionView(
                provider: provider, name: provider.displayName, entries: [entry], fragment: nil,
                capability: recoveryInHeader, percentageMode: .remaining, now: now, paceTolerance: .default,
                readings: [entry.account.key: reading], width: LedgerMetrics.columnWidth(for: columns)
            )
            let (card, rows) = hostedCard(section, width: section.width, scale: scale)
            let mark = try #require(rows[provider.raw]?[.cardMark])
            let row = try #require(rows[entry.account.key.description])
            let name = try #require(row[.name])
            let firstGlyph = NSAttributedString(string: String(entry.account.compactAccountName.prefix(1)),
                                                 attributes: [.font: PopoverLedgerType.nameFont])
            let inkBearing = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(firstGlyph), .useGlyphPathBounds).minX
            let leading = name.minX + inkBearing - card.minX
            let top: CGFloat
            if recoveryInHeader != nil {
                top = try #require(rows["capability:\(provider.raw)"]?[.capabilitySecondary]).minY - card.minY
            } else {
                top = providerHeaderTop(provider, mark: mark) - card.minY
            }
            let bottom = try opticalBottom(of: parts, in: row)
            checkInsets(top: top, bottom: card.maxY - bottom, leading: leading, scale: scale, label: label)
            try checkNameChipCentres(row, scale: scale, label: label)
        }
    }

    // P17: Only a chip on the final line may add to the baseline card height.
    @Test(arguments: [1.0, 2.0] as [CGFloat], [1, 2])
    func providerPlanChipsPreserveNameAndDetailRhythm(scale: CGFloat, columns: Int) async throws {
        let fixture = DemoFixture.multiFixture(for: .sixProviders)
        let width = LedgerMetrics.columnWidth(for: columns)
        for provider in fixture.providers {
            let sample = await provider.fetchSnapshot()
            for windows in [Array(sample.windows.prefix(1)), sample.windows] {
                let cards = try [nil, "Pro"].map { plan in
                    let snapshot = UsageSnapshot(providerID: sample.providerID, windows: windows, planLabel: plan,
                                                 capturedAt: now, freshness: .live)
                    let account = entry(snapshot, label: "Main")
                    let reading = presentation(account)
                    let section = LedgerSectionView(provider: sample.providerID, name: sample.providerID.displayName,
                                                    entries: [account], fragment: nil, capability: nil,
                                                    percentageMode: .remaining, now: now, paceTolerance: .default,
                                                    readings: [account.account.key: reading], width: width)
                    let (card, rows) = hostedCard(section, width: width, scale: scale)
                    let row = try #require(rows[account.account.key.description])
                    let name = try #require(row[.name])
                    let mark = try #require(rows[sample.providerID.raw]?[.cardMark])
                    #expect(name.midY - mark.midY == 27, "\(sample.providerID) header to name")
                    #expect(row[.nameLine]?.height == 20, "\(sample.providerID) name line")
                    #expect((row[.plan] != nil) == (plan != nil), "\(sample.providerID)")
                    try checkNameChipCentres(row, scale: scale, label: sample.providerID.raw)
                    let bottom = try opticalBottom(of: finalParts(reading, frames: row), in: row)
                    #expect(abs(card.maxY - bottom - 12) <= 1 / scale, "\(sample.providerID)")
                    return (height: card.height, bottom: bottom, name: name.minY - mark.midY,
                            lastDetail: row[.detailLabel].map { $0.minY - mark.midY })
                }
                #expect(cards[0].name == cards[1].name, "\(sample.providerID)")
                #expect(cards[0].lastDetail == cards[1].lastDetail, "\(sample.providerID)")
                #expect(abs((cards[1].height - cards[0].height) - (cards[1].bottom - cards[0].bottom)) <= 1 / scale)
            }
        }
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func accountGroupsShareOneGapBetweenCompleteRows(scale: CGFloat) throws {
        let grouped = DemoFixture.claudeSnapshot
        let inline = grouped.replacingWindows(Array(grouped.windows.prefix(1)))
        let entries = [entry(inline, label: "Personal"), entry(grouped, label: "Work"), entry(inline, label: "Studio")]
        let readings = Dictionary(uniqueKeysWithValues: entries.map { ($0.account.key, presentation($0)) })
        let section = LedgerSectionView(provider: .claude, name: "Claude", entries: entries, fragment: nil,
                                        capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
                                        readings: readings)
        let (_, frames) = hostedCard(section, scale: scale)
        for (upper, lower) in zip(entries, entries.dropFirst()) {
            let upperName = try #require(frames[upper.account.key.description]?[.nameLine])
            let lowerName = try #require(frames[lower.account.key.description]?[.nameLine])
            let upperReading = try #require(readings[upper.account.key])
            #expect(abs(lowerName.minY - upperName.minY - upperReading.height - 8) <= 1 / scale)
        }
    }

    /// "200" is wider than "100", yet their Stale chips start at the same x, and a plan chip
    /// on one row does not move the other row's chips.
    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func chipsAfterNamesOfDifferentWidthsShareOneLeadingEdge(scale: CGFloat) throws {
        func stale(_ label: String, plan: String?) -> ProviderAccountEntry {
            entry(UsageSnapshot(providerID: .codex, windows: DemoFixture.codexSnapshot.windows, planLabel: plan,
                                bankedResets: 2, capturedAt: now.addingTimeInterval(-420),
                                freshness: .stale(.transient("Offline"))), label: label)
        }
        let entries = [stale("100", plan: nil), stale("200", plan: "Pro")]
        #expect(LedgerBankedColumnLayout.Presentation.nameWidth(for: "200")
                > LedgerBankedColumnLayout.Presentation.nameWidth(for: "100"))
        let readings = Dictionary(uniqueKeysWithValues: entries.map { ($0.account.key, presentation($0)) })
        let section = LedgerSectionView(provider: .codex, name: "ChatGPT", entries: entries, fragment: nil,
                                        capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
                                        readings: readings)
        let (_, frames) = hostedCard(section, scale: scale)
        let badges = try entries.map { try #require(frames[$0.account.key.description]?[.badge], "\($0.account.label)") }
        #expect(abs(badges[0].minX - badges[1].minX) <= 1 / scale,
                "Stale chips start \(badges[1].minX - badges[0].minX) pt apart at \(scale)x")
        let plan = try #require(frames[entries[1].account.key.description]?[.plan])
        #expect(plan.minX > badges[1].maxX)
    }

    /// The API spend card follows the account rows' rule: "Stale" after "OpenAI API" and after
    /// "Anthropic API" starts on one edge.
    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func spendBadgesAfterNamesOfDifferentWidthsShareOneLeadingEdge(scale: CGFloat) throws {
        let stale = Freshness.stale(.transient("Couldn’t reach the provider, retrying"))
        let snapshots = [
            APISpendSnapshot(providerID: .codex, displayName: "OpenAI API", amount: 58.90, currency: "usd",
                             periodLabel: APISpendPeriod.currentMonth.label,
                             capturedAt: now.addingTimeInterval(-7_200), freshness: stale),
            APISpendSnapshot(providerID: .claude, displayName: "Anthropic API", amount: 142.67, currency: "usd",
                             periodLabel: APISpendPeriod.currentMonth.label,
                             capturedAt: now.addingTimeInterval(-7_200), freshness: stale),
        ]
        #expect(LedgerBankedColumnLayout.Presentation.nameWidth(for: "Anthropic API")
                > LedgerBankedColumnLayout.Presentation.nameWidth(for: "OpenAI API"))
        let (_, rows) = hostedCard(LedgerSpendTable(snapshots: snapshots, period: "Current month", onOpenSettings: {}),
                                   scale: scale)
        let badges = try snapshots.map { try #require(rows["spend:\($0.providerID.raw)"]?[.badge], "\($0.displayName)") }
        #expect(abs(badges[0].minX - badges[1].minX) <= 1 / scale,
                "Spend Stale chips start \(badges[1].minX - badges[0].minX) pt apart at \(scale)x")
    }

    private nonisolated static let cardWidths = [LedgerMetrics.columnWidth(for: 2),
                                                 LedgerMetrics.columnWidth(for: 1),
                                                 LedgerMetrics.columnWidth(for: 1) + 1]

    @Test(arguments: cardWidths, [ColorScheme.light, .dark])
    func spendFallbackSharesTheBadgeColumn(width: CGFloat, scheme: ColorScheme) throws {
        let snapshots = [
            APISpendSnapshot(providerID: .codex, displayName: "OpenAI API", amount: 58.90, currency: "usd",
                             periodLabel: APISpendPeriod.currentMonth.label, capturedAt: now,
                             freshness: .stale(.transient("Offline"))),
            // The retained figure and Settings action compete with the name for room.
            APISpendSnapshot(providerID: .claude,
                             displayName: "Anthropic API for revenue operations and international billing",
                             amount: 142.67, currency: "usd", periodLabel: APISpendPeriod.currentMonth.label,
                             capturedAt: now, freshness: DemoFixture.anthropicSpendKeyRejectedRetained.freshness),
            APISpendSnapshot(providerID: .grok, displayName: "Grok API", amount: nil, currency: "usd",
                             periodLabel: APISpendPeriod.currentMonth.label, capturedAt: now,
                             freshness: .stale(.notLoggedIn("Missing key"))),
            APISpendSnapshot(providerID: .cursor, displayName: "Cursor API", amount: nil, currency: "usd",
                             periodLabel: APISpendPeriod.currentMonth.label, capturedAt: now,
                             freshness: .stale(.scopeDenied("Key denied"))),
        ]
        let view = LedgerSpendTable(snapshots: snapshots, period: "Current month", width: width, onOpenSettings: {})
        let (card, frames) = hostedCard(view.environment(\.colorScheme, scheme), width: width)
        let context = "spend fallback, \(width) pt, \(scheme)"
        let badges = try snapshots.map { snapshot in
            try #require(frames["spend:\(snapshot.providerID.raw)"]?[.badge], "\(context), \(snapshot.displayName)")
        }
        #expect((badges.map(\.minX).max() ?? 0) - (badges.map(\.minX).min() ?? 0) <= 0.5,
                "\(context): badge leading edges \(badges.map(\.minX))")
        for (snapshot, chip) in zip(snapshots, badges) {
            let parts = try #require(frames["spend:\(snapshot.providerID.raw)"])
            let name = try #require(parts[.spendName])
            let nameOnly = LedgerIdentityNameLine(title: snapshot.displayName, frameID: "reference", namePart: .spendName)
            let (_, referenceFrames) = hostedCard(nameOnly.environment(\.colorScheme, scheme), width: width)
            let naturalName = try #require(referenceFrames["reference"]?[.spendName]?.width)
            if snapshot.providerID == .claude {
                #expect(name.width < naturalName - 0.5, "\(context): long name frame \(name), ideal width \(naturalName)")
            } else {
                #expect(name.width >= naturalName - 0.5, "\(context), \(snapshot.displayName) truncated to \(name.width) pt")
            }
            let status = APISpendPresentation.rowStatus(freshness: snapshot.freshness, providerID: snapshot.providerID,
                                                       displayName: snapshot.displayName, kind: snapshot.kind)
            let badge = try #require(status.shortBadge)
            let naturalChip = LedgerIdentityNameLine.chipWidth(badge)
            #expect(chip.width >= naturalChip - 0.5, "\(context), \(badge) chip width \(chip.width), ideal \(naturalChip)")
        }
        try checkInvariantRows(card: card, frames: frames, rows: spendExpectations(snapshots), context: context)
    }

    @Test func emptyPopoverShowsItsSetupAction() async throws {
        let store = await demoGeometryStore(.empty)
        let hosted = HostedReorder(store: store)
        defer { hosted.close() }
        await hosted.mount(PopoverView(store: store, onOpenSettings: { _ in }, forceSolidSurface: true)
            .testHostDisplayScale())
        let tile = try hosted.frame(.cardBounds, row: LedgerEmptyTile.id)
        let heading = try hosted.frame(.emptyHeading, row: LedgerEmptyTile.id)
        let action = try hosted.frame(.emptyAction, row: LedgerEmptyTile.id)
        #expect(tile.contains(heading) && tile.contains(action))
        #expect(action.minY > heading.maxY)
    }

    @Test func thePopoverKeepsTheSummaryAndProviderCardGaps() async throws {
        let store = await demoGeometryStore(.ledgerGroups)
        store.setExpandAccountsHorizontally(false)
        store.popoverSummarySlot1 = .tightest
        store.popoverSummarySlot2 = .off
        let hosted = HostedReorder(store: store)
        defer { hosted.close() }
        await hosted.mount(PopoverView(store: store, onOpenSettings: { _ in }, forceSolidSurface: true)
            .testHostDisplayScale())
        let first = try #require(store.providerOrder.first)
        let second = try #require(store.providerOrder.dropFirst().first)
        let summary = try hosted.frame(.summaryBounds, row: "summary")
        let firstCard = try hosted.card(first)
        let secondCard = try hosted.card(second)
        let summaryGap = firstCard.minY - summary.maxY
        let cardGap = secondCard.minY - firstCard.maxY
        #expect(abs(summaryGap - LedgerMetrics.summaryToCards) <= 0.5, "Summary to first card: \(summaryGap) pt")
        #expect(abs(cardGap - LedgerMetrics.providerCardGap) <= 0.5, "\(first) to \(second): \(cardGap) pt")
    }

    @Test func loadingPopoverShowsRefreshWhileItsRequestIsHeld() async throws {
        let owner = LoadingDemoController(loading: true, automaticCompletion: false,
                                          probeDelay: .zero, spendDelay: .zero)
        let store = AppComposition.demoMultiAccountStore(scenario: .loading, controller: owner, defaults: DemoMemoryDefaults())
        owner.configure(store: store)
        let key = try #require(store.primaryAccount(for: .claude)?.key)
        let checkpoint = await owner.sources.checkpoint(for: key)
        await checkpoint.hold()
        let refresh = Task { await store.refreshAll() }
        let hosted = HostedReorder(store: store)
        defer { hosted.close() }
        do {
            for _ in 0..<200 {
                if await checkpoint.waiterCount > 0 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let waiters = await checkpoint.waiterCount
            try #require(waiters > 0, "Loading fixture did not reach the held request")
            await hosted.mount(PopoverView(store: store, onOpenSettings: { _ in }, forceSolidSurface: true)
                .testHostDisplayScale())
            let loading = try hosted.frame(.loadingStatus, row: "footer")
            #expect(!loading.isEmpty)
            #expect(store.visibleRefreshWork.isInFlight)
        } catch {
            await checkpoint.release()
            await refresh.value
            await owner.shutdown()
            throw error
        }
        await checkpoint.release()
        await refresh.value
        #expect(!store.visibleRefreshWork.isInFlight)
        await owner.shutdown()
    }

    @Test func longSpendNameUsesTheAvailableCommonTrack() throws {
        let names = ["A", "C", "An account with a long name for international operations and billing"]
        let ids: [ProviderID] = [.codex, .claude, .grok]
        let snapshots = zip(ids, names).map { id, name in
            APISpendSnapshot(providerID: id, displayName: name, amount: nil, currency: "usd",
                             periodLabel: APISpendPeriod.currentMonth.label, capturedAt: now,
                             freshness: .stale(.transient("Offline")))
        }
        let width = LedgerMetrics.columnWidth(for: 2)
        let scale = TestHostWindow.requestedScale ?? 2
        let (card, frames) = hostedCard(LedgerSpendTable(snapshots: snapshots, period: "Current month", width: width,
                                                        onOpenSettings: {}), width: width, scale: scale)
        try checkInvariantRows(card: card, frames: frames, rows: spendExpectations(snapshots), context: "short names and long spend name")
        let long = try #require(frames["spend:grok"])
        let badge = try requireFrame(.badge, in: long, context: "long spend name")
        let name = try requireFrame(.spendName, in: long, context: "long spend name")
        let available = card.width - 2 * PDS.Metrics.cardHorizontalInset - badge.width - LedgerMetrics.nameGap
        #expect(abs(card.maxX - PDS.Metrics.cardHorizontalInset - badge.maxX) <= 0.5)
        // A truncated SwiftUI Text uses only the prefix and ellipsis that fit the offered width.
        #expect(name.width > available - PDS.Space.l, "Long name uses \(name.width) pt of its \(available) pt track")
    }

    @Test(arguments: DemoFixture.MultiAccountScenario.allCases)
    func demoCardsPreserveRowGeometry(scenario: DemoFixture.MultiAccountScenario) async throws {
        if scenario == .empty || scenario == .loading { return }
        let scale = TestHostWindow.requestedScale ?? 2
        let store = await demoGeometryStore(scenario)
        let groups = store.providerOrder.map { ($0, PopoverView.accountEntries(for: $0, in: store)) }
        let spend = store.apiSpendProviderOrder.map { store.apiSpendSnapshot(for: $0) }
        let actions = LedgerAccountActions(retry: { _ in }, canMakeMain: { _ in false }, makeMain: { _ in }, settings: {})
        let hostWindow = TestHostWindow(size: CGSize(width: LedgerMetrics.width(for: 1), height: 300))
        defer { hostWindow.close() }
        for width in Self.cardWidths {
            for scheme in [ColorScheme.light, .dark] {
                let context = "\(scenario.rawValue), \(width) pt, \(scheme), \(scale)x"
                var providerRails: [CGFloat] = []
                var readingRails: [CGFloat] = []
                for (provider, rows) in groups {
                    let capability = store.providerCapabilities[provider].map { status in
                        capabilityRecoveryPresentation(state: status.state, hasActiveSetupSession: false,
                                                       hasRetainedReading: providerCardHasRetainedReading(entries: rows))
                    } ?? nil
                    let brand = store.subscriptionPresentation(for: provider)
                    let readings = Dictionary(uniqueKeysWithValues: rows.map {
                        ($0.account.key, LedgerAccountPresentation(entry: $0, store: store, now: now))
                    })
                    let connected = scenario == .bankedConnected ? Set(rows.map(\.account.key)) : []
                    let view = LedgerSectionView(provider: provider, name: brand.name, entries: rows,
                                                 fragment: nil, capability: capability, percentageMode: .remaining, now: now,
                                                 paceTolerance: .default, usesEmailAsName: true, providerPresentation: brand,
                                                 actions: actions, readings: readings, width: width, connectedAccounts: .constant(connected))
                    let (card, frames) = hostedCard(view.environment(\.colorScheme, scheme), width: width, scale: scale, window: hostWindow)
                    let expectations = try accountExpectations(rows, readings: readings, width: width, connected: connected)
                    try checkInvariantRows(card: card, frames: frames, rows: expectations, context: context)
                    if let capability, !rows.isEmpty {
                        let id = "capability:\(provider.raw)"
                        let header = try #require(frames[id], "\(context), missing \(id)")
                        let band = try requireFrame(.capabilityLine, in: header, context: "\(context), \(id)")
                        let actions: [LedgerFramePart] = capability.recovery.secondaryAction == nil
                            ? [.capabilityAction] : [.capabilityAction, .capabilitySecondary]
                        try checkBand([.capabilityStatus] + actions, frames: header, in: band, context: "\(context), \(id)")
                        for action in actions {
                            try checkCentered(action, frames: header, in: band, context: "\(context), \(id)")
                        }
                    }
                    providerRails += rows.compactMap { row in
                        let name = LedgerSectionView.identity(for: row, usesEmailAsName: true).title
                        return frames[row.account.key.description]?[.name].map {
                            $0.minX + PopoverLedgerType.nameBearing(name) - card.minX
                        }
                    }
                    readingRails += rows.compactMap { row in
                        frames[row.account.key.description]?[.resetRail].map { card.maxX - $0.maxX }
                    }
                }
                if !spend.isEmpty {
                    let view = LedgerSpendTable(snapshots: spend, period: "Current month", width: width, onOpenSettings: {})
                    let (card, frames) = hostedCard(view.environment(\.colorScheme, scheme), width: width, scale: scale, window: hostWindow)
                    try checkInvariantRows(card: card, frames: frames, rows: spendExpectations(spend), context: context)
                    for row in spend {
                        let parts = try #require(frames["spend:\(row.providerID.raw)"], "\(context), spend row")
                        let frame = try #require(parts[.spendName], "\(context), spend name")
                        let rail = frame.minX + PopoverLedgerType.nameBearing(row.displayName) - card.minX
                        for providerRail in Set(providerRails) {
                            #expect(abs(rail - providerRail) <= 0.5,
                                    "\(context), \(row.displayName) leading rail \(rail), account rail \(providerRail)")
                        }
                        if let amount = parts[.spendAmount], parts[.spendAction] == nil {
                            let inset = card.maxX - amount.maxX
                            for readingRail in Set(readingRails) {
                                #expect(abs(inset - readingRail) <= 0.5,
                                        "\(context), \(row.displayName) amount trailing inset \(inset), reading inset \(readingRail)")
                            }
                        }
                    }
                }
            }
        }
    }

    private struct RowExpectation {
        let id: String
        var isSpend = false
        var nameParts: [LedgerFramePart] = [.name]
        var helpParts: [LedgerFramePart] = []
        var hasTrailingAction = false
        var windows: [(window: LedgerRowRecipe.Window, lines: Int?)] = []
        var feedback = false
    }

    private func accountExpectations(
        _ rows: [ProviderAccountEntry], readings: [AccountKey: LedgerAccountPresentation],
        width: CGFloat, connected: Set<AccountKey>
    ) throws -> [RowExpectation] {
        let accounts = try rows.map { entry in
            (entry, try #require(readings[entry.account.key]))
        }
        let banked = accounts.map { entry, reading in reading.displayedBankedCount(isRemembered: entry.isRemembered) }
        let fit = LedgerSectionView.identityLayout(
            accounts: accounts, identities: rows.map { LedgerSectionView.identity(for: $0, usesEmailAsName: true) },
            banked: banked, width: width, connected: connected
        ).presentations
        return accounts.enumerated().map { index, pair in
            let (entry, reading) = pair
            var row = RowExpectation(id: entry.account.key.description)
            if fit[index].badge != nil { row.nameParts.append(.badge) }
            if fit[index].showsPlan { row.nameParts.append(.plan) }
            if banked[index] != nil, reading.nameLineMessage == nil || entry.isRemembered {
                row.nameParts.append(reading.resetStatus == nil ? .bankedChip : .resetButton)
            }
            if reading.nameLineMessage != nil { row.nameParts.append(.status) }
            if reading.helpLineMessage != nil { row.helpParts.append(.status) }
            if let window = reading.inlineWindow { row.windows.append((window, nil)) }
            else if reading.hiddenWindowsMessage != nil, !reading.putsRecoveryActionsOnNameLine, reading.nameLineMessage == nil {
                row.nameParts.append(.hiddenStatus)
            }
            row.windows += reading.detailWindows.map { ($0.window, $0.lines) }
            let recovery = reading.recovery
            var actions: [LedgerFramePart] = []
            if !recovery.chips.isEmpty { actions.append(.recoveryChip) }
            if recovery.chips.count > 1 { actions.append(.overflow) }
            if recovery.canContinue { actions.append(.continueSetup) }
            if recovery.canOpenTerminal { actions.append(.showTerminal) }
            if recovery.canStop { actions.append(.stopWaiting) }
            if reading.nameLineMessage != nil || reading.putsRecoveryActionsOnNameLine {
                row.nameParts += actions
            } else if reading.helpLineMessage != nil {
                row.helpParts += actions
            }
            row.feedback = reading.resetFeedback != nil
            return row
        }
    }

    private func spendExpectations(_ snapshots: [APISpendSnapshot]) -> [RowExpectation] {
        snapshots.map { snapshot in
            let status = APISpendPresentation.rowStatus(freshness: snapshot.freshness, providerID: snapshot.providerID,
                                                       displayName: snapshot.displayName, kind: snapshot.kind)
            let amount = APISpendPresentation.amountText(amount: snapshot.amount, currency: snapshot.currency)
            let offersSettings = status.showsCTA(hasAmount: amount != nil) && status.callToAction != nil
            var row = RowExpectation(id: "spend:\(snapshot.providerID.raw)", isSpend: true, nameParts: [.spendName])
            if status.shortBadge != nil { row.nameParts.append(.badge) }
            if amount != nil { row.nameParts.append(.spendAmount) }
            if (offersSettings || APISpendPresentation.isAwaitingFirstReading(snapshot)),
               let message = status.message, !message.isEmpty { row.helpParts.append(.status) }
            row.hasTrailingAction = offersSettings
            return row
        }
    }

    private func requireFrame(_ part: LedgerFramePart, in frames: [LedgerFramePart: CGRect], context: String) throws -> CGRect {
        try #require(frames[part].flatMap { $0.isEmpty ? nil : $0 }, "\(context), missing \(part.rawValue)")
    }

    private func checkBand(
        _ parts: [LedgerFramePart], frames: [LedgerFramePart: CGRect], in band: CGRect,
        card: CGRect? = nil, context: String
    ) throws {
        // The painted margin can intentionally extend past the layout edge of a text band.
        let bounds = CGRect(x: card?.minX ?? band.minX, y: band.minY,
                            width: card?.width ?? band.width, height: band.height)
        let visible = try parts.map { ($0, try requireFrame($0, in: frames, context: context)) }
        for (index, pair) in visible.enumerated() {
            let (part, frame) = pair
            #expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                    "\(context), \(part.rawValue) \(frame) exceeds band \(bounds)")
            for (other, sibling) in visible.dropFirst(index + 1) {
                let overlap = frame.intersection(sibling)
                #expect(overlap.isNull || overlap.width <= 0.5 || overlap.height <= 0.5,
                        "\(context), \(part.rawValue) \(frame) overlaps \(other.rawValue) \(sibling)")
            }
        }
    }

    private func checkCentered(
        _ part: LedgerFramePart, frames: [LedgerFramePart: CGRect], in band: CGRect, context: String
    ) throws {
        let frame = try requireFrame(part, in: frames, context: context)
        let top = frame.minY - band.minY
        let bottom = band.maxY - frame.maxY
        #expect(abs(top - bottom) <= 0.5, "\(context), \(part.rawValue) clearances \(top) and \(bottom) pt")
    }

    private func checkInvariantRows(
        card: CGRect, frames: [String: [LedgerFramePart: CGRect]], rows: [RowExpectation], context: String
    ) throws {
        var previousBottom: CGFloat?
        var chipEdges: [CGFloat] = []
        var trailingAmounts: [CGFloat] = []
        let actions: Set<LedgerFramePart> = [.recoveryChip, .continueSetup, .showTerminal, .overflow, .stopWaiting]
        for expected in rows {
            let context = "\(context), \(expected.id)"
            let row = try #require(frames[expected.id], "\(context), missing row")
            let line = try requireFrame(expected.isSpend ? .spendLine : .nameLine, in: row, context: context)
            let name = try requireFrame(expected.isSpend ? .spendName : .name, in: row, context: context)
            try checkBand(expected.nameParts, frames: row, in: line, card: card, context: context)
            let help = expected.helpParts.isEmpty ? nil : try requireFrame(.helpLine, in: row, context: context)
            if let help { try checkBand(expected.helpParts, frames: row, in: help, card: card, context: context) }
            if let previousBottom {
                let gap = line.minY - previousBottom
                #expect(abs(gap - LedgerMetrics.accountGroupGap) <= 0.5, "\(context) group gap \(gap)")
            }
            let block = expected.isSpend ? line.union(help ?? line) : try requireFrame(.accountBlock, in: row, context: context)
            previousBottom = block.maxY
            #expect(card.insetBy(dx: -0.5, dy: -0.5).contains(block), "\(context), block \(block) exceeds card \(card)")
            for action in expected.nameParts where actions.contains(action) {
                try checkCentered(action, frames: row, in: line, context: context)
            }
            for action in expected.helpParts where actions.contains(action) {
                try checkCentered(action, frames: row, in: try #require(help), context: context)
            }
            if expected.hasTrailingAction {
                try checkBand([.spendAction], frames: row, in: card, context: context)
                try checkCentered(.spendAction, frames: row, in: block, context: context)
                let action = try requireFrame(.spendAction, in: row, context: context)
                for part in expected.nameParts + expected.helpParts {
                    let content = try requireFrame(part, in: row, context: context)
                    #expect(content.maxX <= action.minX + 0.5, "\(context), \(part.rawValue) overlaps the Settings action")
                }
            }
            if expected.feedback {
                let band = try requireFrame(.resetLine, in: row, context: context)
                try checkBand([.resetFeedback], frames: row, in: band, context: context)
            }
            let capCentre = name.maxY - 3 - PopoverLedgerType.nameFont.capHeight / 2
            for part in expected.nameParts where [.badge, .plan, .bankedChip, .resetButton].contains(part) {
                let chip = try requireFrame(part, in: row, context: context)
                #expect(abs(chip.midY - capCentre) <= 0.5,
                        "\(context), \(part.rawValue) center \(chip.midY), name cap center \(capCentre)")
            }
            if expected.nameParts.contains(.badge) || expected.nameParts.contains(.plan) {
                chipEdges.append(try requireFrame(expected.nameParts.contains(.badge) ? .badge : .plan, in: row, context: context).minX)
            }
            if expected.nameParts.contains(.spendAmount), !expected.hasTrailingAction {
                trailingAmounts.append(try requireFrame(.spendAmount, in: row, context: context).maxX)
            }
            for (window, lines) in expected.windows {
                let key = "\(expected.id)/\(window.value.window.kind.persistentID)"
                let windowContext = "\(context), \(key)"
                let reading = try #require(frames[key], "\(windowContext), missing reading")
                let band = lines == nil ? line : try requireFrame(.windowBand, in: reading, context: windowContext)
                var parts = lines == nil ? [] : [LedgerFramePart.windowLabel]
                if !window.reset.isMissed {
                    parts.append(.windowPace)
                    if window.value.displayedPercentage != nil { parts.append(.windowPercentage) }
                }
                if window.reset.text != nil { parts.append(.windowReset) }
                try checkBand(parts, frames: reading, in: band, card: card, context: windowContext)
                if let lines {
                    let label = try requireFrame(.windowLabel, in: reading, context: windowContext)
                    #expect(abs(label.height - CGFloat(lines) * LedgerMetrics.statusText.lineHeight) <= 0.5,
                            "\(windowContext), detail frame \(label), expected \(lines) lines")
                } else {
                    try checkBand(expected.nameParts + parts, frames: row.merging(reading) { existing, _ in existing },
                                  in: band, card: card, context: windowContext)
                }
            }
        }
        for (name, edges) in [("chip leading", chipEdges), ("amount trailing", trailingAmounts)] {
            if let left = edges.min(), let right = edges.max() {
                #expect(right - left <= 0.5, "\(context), \(name) edge spread \(right - left) pt across \(edges)")
            }
        }
    }

    // P17: Connected uses the same cap centre as an interactive reset button.
    @Test(arguments: [1.0, 2.0] as [CGFloat], [1, 2])
    func connectedBadgeAndResetButtonShareTheNameCentre(scale: CGFloat, columns: Int) throws {
        let snapshot = UsageSnapshot(providerID: .codex, windows: DemoFixture.codexSnapshot.windows, planLabel: "Prolite",
                                     bankedResets: 4, capturedAt: now, freshness: .live)
        let account = entry(snapshot, label: "100")
        let key = account.account.key
        let reset = UsageStore.ManualResetStatus.available(.init(account: key, generation: 0))
        let width = LedgerMetrics.columnWidth(for: columns) - 2 * PDS.Metrics.cardHorizontalInset
        let chipWidth = LedgerSectionView.bankedWidth(4)
        let layout = LedgerBankedColumnLayout(identities: [
            .init(title: "100", plan: "Pro Lite", bankedChipWidth: chipWidth, showsStatus: false, badge: .connected),
        ], paceLeading: width - LedgerMetrics.readingWidth, hasBankedChips: true)
        let reading = presentation(account, resetStatus: reset)
        let actions = LedgerAccountActions(retry: { _ in }, canMakeMain: { _ in false }, makeMain: { _ in }, settings: {})
        let row = LedgerAccountRow(entry: account, identity: LedgerSectionView.identity(for: account, usesEmailAsName: false),
                                   presentation: reading, identityFit: layout.presentations[0], bankedColumn: layout.column,
                                   bankedCount: 4, percentageMode: .remaining, now: now, actions: actions,
                                   connected: .constant(true))
        let (_, rows) = hostedCard(row, width: width, scale: scale)
        let parts = try #require(rows[key.description])
        try checkParts([.badge, .resetButton], in: .nameLine, frames: parts, label: "Connected")
        try #require(parts[.paceBar] != nil)
        try checkNameChipCentres(parts, scale: scale, label: "Connected")
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func lastSpendRowKeepsTheOpticalCardInset(scale: CGFloat) throws {
        for (snapshot, parts) in [(DemoFixture.openAISpend, [LedgerFramePart.spendName]),
                                  (DemoFixture.openAISpendStaleRetained, [.spendName, .badge]),
                                  (DemoFixture.anthropicSpendKeyRejected, [.status, .spendAction])] {
            let (card, rows) = hostedCard(LedgerSpendTable(snapshots: [snapshot], period: "Current month", onOpenSettings: {}),
                                          scale: scale)
            let headerMark = try #require(rows[PopoverColumnSlot.spendID]?[.cardMark])
            let row = try #require(rows["spend:\(snapshot.providerID.raw)"])
            let name = try #require(row[.spendName])
            let leading = name.minX + PopoverLedgerType.nameBearing(snapshot.displayName) - card.minX
            let bottom = try opticalBottom(of: parts, in: row)
            checkInsets(top: titleCapTop(center: headerMark.midY) - card.minY,
                        bottom: card.maxY - bottom, leading: leading, scale: scale, label: snapshot.displayName)
            #expect(abs(headerMark.minX - card.minX - PDS.Metrics.cardHorizontalInset) <= 1 / scale)
            if let badge = row[.badge] {
                let capCentre = name.maxY - 3 - PopoverLedgerType.nameFont.capHeight / 2
                #expect(abs(badge.midY - capCentre) <= 1 / scale,
                        "\(snapshot.displayName) badge is \(badge.midY - capCentre) pt from the name cap centre at \(scale)x")
            }
        }
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat])
    func opticalRolesUseTheVisibleEdges(scale: CGFloat) {
        let text = LedgerMetrics.nameText
        let bandHeight = LedgerMetrics.rowHeight
        let baseline = text.baseline(in: bandHeight)
        let centeredControl = PDSOpticalLayout.centeredControl(height: 22, in: bandHeight)
        let band = PDSOpticalLayout.Band(height: bandHeight, edges: [
            text.capRail(firstBaseline: baseline), .textBaseline(baseline),
            centeredControl, .groupRuleEdge(26),
        ])
        #expect(band.top == 3)
        #expect(band.bottom == 26)
        let insets = PDSOpticalLayout.insets(for: band, target: 12, minimumBottom: 11)
        checkInsets(top: band.top + insets.top + insets.contentOffset,
                    bottom: band.bottomClearance + insets.bottom - insets.contentOffset,
                    leading: 12, scale: scale, label: "bands with controls and a group rule")
        #expect(insets.bottom == 11)
        #expect(insets.contentOffset == 1)
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat], [1, 2])
    func emptyAndSummaryTilesKeepMeasuredInsets(scale: CGFloat, columns: Int) throws {
        let width = LedgerMetrics.columnWidth(for: columns)
        let (empty, emptyFrames) = hostedCard(LedgerEmptyTile { _ in }, width: width, scale: scale)
        let emptyHeading = try #require(emptyFrames[LedgerEmptyTile.id]?[.emptyHeading])
        let emptyAction = try #require(emptyFrames[LedgerEmptyTile.id]?[.emptyAction])
        let emptyFont = PopoverLedgerType.nameFont
        checkInsets(top: emptyHeading.maxY - ceil(-emptyFont.descender) - emptyFont.capHeight - empty.minY,
                    bottom: empty.maxY - emptyAction.maxY, leading: PDS.Metrics.cardHorizontalInset,
                    scale: scale, label: "empty tile")
        #expect(abs(empty.height - LedgerMetrics.emptyHeight) <= 1 / scale)

        let billing = WindowKind.billingPeriod(label: "Gemini 3.1 Pro Preview", duration: 86_400)
        let window = UsageWindow(kind: billing, utilization: 80,
                                 resetsAt: now.addingTimeInterval(3_600))
        let key = ProviderAccount.builtIn(for: .codex).key
        let title = "operations-with-a-long-account-name@billing.example.com"
        let spend = [DemoFixture.openAISpend]
        let candidates = [PopoverSummaryRecipe.Candidate(key: key, title: title, window: window)]
        for slots: [PopoverSummarySlot] in [[.tightest, .nextReset], [.tightest, .apiSpend]] {
            let recipe = PopoverSummaryRecipe(slots: slots, candidates: candidates, spend: spend, now: now)
            let gridWidth = CGFloat(LedgerMetrics.columnMetrics(for: columns).gridWidth(columns: columns))
            let strip = LedgerSummaryStrip(recipe: recipe, period: .currentMonth, mode: .remaining, now: now,
                                           onAccount: { _ in }, onSpend: {})
            let (summary, summaryFrames) = hostedCard(strip, width: gridWidth, scale: scale)
            #expect(abs(summary.height - LedgerMetrics.summaryHeight) <= 1 / scale)
            for tile in recipe.tiles {
                let heading = try #require(summaryFrames[tile.slot.rawValue]?[.summaryHeading])
                let caption = try #require(summaryFrames[tile.slot.rawValue]?[.summaryCaption])
                let value = try #require(summaryFrames[tile.slot.rawValue]?[.summaryValue])
                checkInsets(top: titleCapTop(center: heading.midY) - summary.minY,
                            bottom: summary.maxY - (caption.maxY - 3), leading: PDS.Metrics.cardHorizontalInset,
                            scale: scale, label: tile.slot.rawValue)
                #expect(value.width > 0 && value.width < gridWidth / 2)
                if columns == 1, tile.slot == .nextReset { #expect(caption.height >= LedgerMetrics.statusText.lineHeight) }
            }
        }
    }

    @Test(arguments: [1, 2])
    func longRequiredLimitWrapsBeforeTheReadings(columns: Int) throws {
        let label = "Gemini 3.1 Pro Preview · Weekly"
        let window = UsageWindow(kind: .other("Gemini 3.1 Pro Preview Weekly"), utilization: 64,
                                 resetsAt: now.addingTimeInterval(3_600))
        let second = UsageWindow(kind: .other("Gemini 3.1 Flash Preview Weekly"), utilization: 50,
                                 resetsAt: now.addingTimeInterval(3_600))
        let snapshot = DemoFixture.claudeSnapshot.replacingWindows([second, window])
        let entry = entry(snapshot, label: "Work")
        let reading = presentation(entry)
        let row = try #require(reading.detailWindows.first { $0.window.detailLabel == label })
        #expect(row.lines == 2)
        let width = LedgerMetrics.columnWidth(for: columns)
        let section = LedgerSectionView(provider: .claude, name: "Claude", entries: [entry],
                                        fragment: nil, capability: nil, percentageMode: .remaining,
                                        now: now, paceTolerance: .default,
                                        readings: [entry.account.key: reading], width: width)
        let (_, parts) = hostedCard(section, width: width)
        let detail = try #require(parts[entry.account.key.description]?[.detailLabel])
        #expect(detail.height == 2 * LedgerMetrics.statusText.lineHeight)
        #expect(detail.maxX + LedgerMetrics.rowGap <= width - PDS.Metrics.cardHorizontalInset - LedgerMetrics.readingWidth + 0.5)
    }

    private func hostedCard(
        _ view: some View, width: CGFloat = LedgerMetrics.columnWidth(for: 1), scale: CGFloat = 2,
        window: TestHostWindow? = nil
    ) -> (CGRect, [String: [LedgerFramePart: CGRect]]) {
        var card = CGRect.zero
        var rows: [String: [LedgerFramePart: CGRect]] = [:]
        let host = NSHostingView(rootView: view
            .frame(width: width)
            .environment(\.displayScale, scale)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { card = $0 }
            .environment(\.ledgerFrameProbe, LedgerFrameProbe { key, part, frame in
                if part == .detailLabel, frame.minY < rows[key]?[.firstDetailLabel]?.minY ?? .infinity {
                    rows[key, default: [:]][.firstDetailLabel] = frame
                }
                if part != .detailLabel || frame.maxY > rows[key]?[part]?.maxY ?? 0 {
                    rows[key, default: [:]][part] = frame
                }
            }))
        let size = host.fittingSize
        host.frame.size = size
        window?.setContentSize(size)
        window?.contentView = host
        host.layoutSubtreeIfNeeded()
        window?.contentView = nil
        return (card, rows)
    }

    private func titleCapTop(center: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        // SwiftUI reports a baseline at 11 in its centered 14 pt section-label line.
        return center + (11 - 14 / 2) - font.capHeight
    }

    private func providerHeaderTop(_ provider: ProviderID, mark: CGRect) -> CGFloat {
        let height = PacemarkBrandMark.markSize(for: provider.raw, slot: mark.height).height
        return min(titleCapTop(center: mark.midY), mark.midY - height / 2)
    }

    private func opticalBottom(of parts: [LedgerFramePart], in row: [LedgerFramePart: CGRect]) throws -> CGFloat {
        let edges = try parts.map { part in
            let frame = try #require(row[part], "Missing \(part)")
            switch part {
            case .name, .spendName, .status, .resetFeedback, .detailLabel:
                // These SwiftUI text roles leave three points below their final baseline.
                return frame.maxY - 3
            default:
                return frame.maxY
            }
        }
        return try #require(edges.max())
    }

    private func checkInsets(top: CGFloat, bottom: CGFloat, leading: CGFloat, scale: CGFloat, label: String) {
        let pixel = 1 / scale
        for (side, actual) in [("top", top), ("bottom", bottom), ("leading", leading)] {
            #expect(abs(actual - 12) <= pixel, "\(label) \(side) inset was \(actual) pt at \(scale)x")
        }
        #expect(abs(top - bottom) <= pixel, "\(label) top \(top) pt and bottom \(bottom) pt at \(scale)x")
    }

    // P17: Compare the painted footer to the card rails in both layouts and backing scales.
    @Test(arguments: [1.0, 2.0] as [CGFloat], [1, 2])
    func footerInkFollowsTheCardRailsAndStatusCapCentre(scale: CGFloat, columns: Int) throws {
        for status in ["Updated just now", "1 needs sign-in"] {
            try checkFooterInk(scale: scale, columns: columns, status: status)
        }
    }

    private func checkFooterInk(scale: CGFloat, columns: Int, status: String) throws {
        let width = LedgerMetrics.width(for: columns)
        let cardWidth = LedgerMetrics.columnWidth(for: columns)
        let sample = entry(DemoFixture.claudeSnapshot)
        let section = LedgerSectionView(
            provider: .claude, name: "Claude", entries: [sample], fragment: nil,
            capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
            readings: [sample.account.key: presentation(sample)], width: cardWidth
        )
        let (card, parts) = hostedCard(section, width: cardWidth, scale: scale)
        let mark = try #require(parts["claude"]?[.cardMark])
        let heading = try #require(parts["Resets"]?[.resetHeading])
        let headingBearing = OpticalLeading.trailingInkBearing(
            for: "Resets", size: PDS.Typography.secondarySize, weight: .semibold
        )
        let leftRail = LedgerMetrics.margin + mark.minX - card.minX
        let rightRail = width - LedgerMetrics.margin - (card.maxX - heading.maxX + headingBearing)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        let footer = PopoverFooter(store: store, anchors: .init(snapshots: []), now: now,
                                   setup: .init(text: status), ledgerStaleNames: [],
                                   openGeneralSettings: {}, settingsShortcut: {})
        let host = NSHostingView(rootView: footer
            .padding(.horizontal, LedgerMetrics.margin)
            .padding(.vertical, LedgerMetrics.footerClearance)
            .frame(width: width)
            .background(.white)
            .environment(\.colorScheme, .light)
            .environment(\.displayScale, scale))
        host.frame.size = host.fittingSize
        let window = TestHostWindow(size: host.frame.size)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale),
            pixelsHigh: Int(host.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        image.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: image)
        func ink(in columns: Range<Int>, darkerThan limit: CGFloat) throws -> CGRect {
            var ink = CGRect.null
            for y in 0..<image.pixelsHigh {
                for x in columns where (image.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 1) < limit {
                    ink = ink.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale))
                }
            }
            try #require(!ink.isNull)
            return ink
        }
        let firstCap = try ink(in: 0..<Int((leftRail + 7) * scale), darkerThan: 0.8)
        let last = image.pixelsWide - Int(LedgerMetrics.margin * scale)
        let hit = Int(PopoverFooterActions.hitSize * scale)
        let stride = hit + Int(PDS.Space.xs * scale)
        let symbols = try (0..<3).map { index in
            let trailing = last - index * stride
            return try ink(in: (trailing - hit)..<trailing, darkerThan: 0.65)
        }
        let pixel = 1 / scale
        #expect(abs(firstCap.minX - leftRail) <= pixel, "Footer text ink \(firstCap), mark rail \(leftRail)")
        // A rasterized stroke can round on either side of the font's cap-height rail.
        let capCentre = host.bounds.midY
        #expect(abs(firstCap.midY - capCentre) <= pixel)
        for symbol in symbols {
            #expect(abs(symbol.midY - capCentre) <= pixel, "Symbol \(symbol), status cap centre \(capCentre)")
        }
        #expect(abs(symbols[0].maxX - rightRail) <= pixel, "Power ink \(symbols[0]), reset rail \(rightRail)")
    }

    @Test(arguments: [nil, .claude, .cursor] as [ProviderID?], [1.0, 2.0] as [CGFloat])
    func renderedCardsMatchThePlan(splitProvider: ProviderID?, scale: CGFloat) throws {
        let single = entry(DemoFixture.codexSnapshot)
        let longName = "An account with a long name for the operations team"
        let multi = entry(DemoFixture.claudeSnapshot.withAccountEmail(nil), label: longName)
        let retained = entry(DemoFixture.claudeSnapshot.markedStale(.providerSetup(.claudeLoginRequired)), label: "Retained")
        let wrapped = entry(.stale(for: .grok, reason: .providerSetup(.grokAuthAbsent)))
        let waiting = entry(.pending(for: .cursor))
        let blocked = entry(.pending(for: .cursor), label: "Blocked")
        let singleChip = entry(.pending(for: .opencode))
        let hidden = entry(DemoFixture.claudeSnapshot, label: "Hidden limits")
        let credits = UsageSnapshot(
            providerID: .codex, windows: single.snapshot.windows, planLabel: nil,
            accountEmail: "operations-with-a-long-account-name@billing.example.com",
            bankedResets: 4, capturedAt: now, freshness: .live
        )
        let banked = entry(credits, label: "Banked")
        let remembered = entry(credits, label: "Remembered", kind: .remembered)
        let capability = try #require(capabilityRecoveryPresentation(
            state: .confirmedAbsent, hasActiveSetupSession: false
        ))
        let byProvider: [ProviderID: [ProviderAccountEntry]] = [
            .codex: [single, banked, remembered], .claude: [multi, retained, hidden],
            .grok: [wrapped], .cursor: [waiting, blocked], .opencode: [singleChip],
        ]
        let feedback = "Couldn’t use the reset. Try again."
        let resetStatus = UsageStore.ManualResetStatus.available(.init(account: banked.account.key, generation: 0))
        let activeSetup = LedgerAccountRow.Recovery(message: "Waiting for sign-in…", waitingStart: now,
                                                    canOpenTerminal: true, canStop: true)
        let overrides: [AccountKey: LedgerAccountPresentation] = [
            banked.account.key: presentation(banked, resetStatus: resetStatus, resetFeedback: feedback),
            waiting.account.key: presentation(waiting, recovery: activeSetup),
            blocked.account.key: presentation(blocked, recovery: .init(message: "Finish setup", canContinue: true)),
            hidden.account.key: presentation(hidden, hidden: Set(hidden.snapshot.windows.map(\.kind.persistentID)),
                                             recovery: activeSetup),
            singleChip.account.key: presentation(singleChip, recovery: .init(message: "Update needed", chips: [.tryAgain])),
        ]
        let entries = byProvider.values.flatMap { $0 }
        let readings = Dictionary(uniqueKeysWithValues: entries.map { entry in
            (entry.account.key, overrides[entry.account.key] ?? presentation(entry))
        })
        let singleReading = try #require(readings[single.account.key])
        try #require(singleReading.inlineWindow != nil)
        try #require((readings[multi.account.key]?.detailWindows.count ?? 0) > 1)
        try #require(readings[retained.account.key]?.showsSignedOutReading == true)
        try #require(readings[wrapped.account.key]?.wrapsNameLineMessage == true)
        try #require(readings[banked.account.key]?.resetFeedback == feedback)
        try #require(readings[remembered.account.key]?.health == .remembered)
        try #require(readings[hidden.account.key]?.hidesAllWindows == true)
        try #require(LedgerSectionView.identity(for: multi, usesEmailAsName: true).title == longName)
        try #require(LedgerSectionView.identity(for: banked, usesEmailAsName: true).isEmailTitle)
        #expect(presentation(banked, resetFeedback: feedback).resetFeedback == nil)

        let spend = [DemoFixture.anthropicSpendKeyRejected, DemoFixture.openAISpend]
        let order: [ProviderID] = [.codex, .claude, .grok, .cursor, .opencode]
        let slots = order.flatMap { provider in
            LedgerSectionView.slots(provider: provider, entries: byProvider[provider] ?? [], readings: readings,
                                    capability: provider == .cursor ? capability : nil)
        } + [LedgerSpendTable.slot(snapshots: spend)]
        // Use a held split so both a quota card and a capability card are exercised in two pieces.
        let splitIndex = try splitProvider.map { provider in
            try #require(slots.firstIndex { $0.providerID == provider }) + 1
        }
        let plan = AccountColumnsPlan(columnCount: splitIndex == nil ? 1 : 2,
                                      splitIndex: splitIndex ?? slots.count, itemIDs: slots.map(\.id), generation: 0)
        let width = LedgerMetrics.columnWidth(for: plan.columnCount)
        let fragments = PopoverCardFragment.fragments(slots: slots, plan: plan) { fragment in
            guard let entries = fragment.providerID.flatMap({ byProvider[$0] }) else { return 0 }
            return LedgerSectionView.bottomAllowance(entries: fragment.accountRange.map { entries[$0] } ?? entries[...],
                                                     readings: readings, width: width, usesEmailAsName: true)
        }
        if let splitProvider {
            let pieces = fragments.filter { $0.providerID == splitProvider }
            #expect(pieces.map(\.column) == [0, 1])
            #expect(pieces.map(\.isFirstFragment) == [true, false])
        }
        let metrics = LedgerMetrics.columnMetrics(for: plan.columnCount)
        let candidates = PopoverSummaryRecipe.Candidate.readings(
            key: single.account.key, title: single.account.compactAccountName, row: singleReading.recipe
        )
        let summary = PopoverSummaryRecipe(slots: [.tightest, .nextReset], candidates: candidates, spend: spend, now: now)
        let cardsTop = LedgerMetrics.summaryHeight + LedgerMetrics.summaryToCards
        let gridWidth = metrics.gridWidth(columns: plan.columnCount)
        var frames: [String: CGRect] = [:]
        var rowFrames: [String: [LedgerFramePart: CGRect]] = [:]
        let actions = LedgerAccountActions(retry: { _ in }, canMakeMain: { _ in false }, makeMain: { _ in }, settings: {})
        let stack = VStack(spacing: LedgerMetrics.summaryToCards) {
            LedgerSummaryStrip(recipe: summary, period: .currentMonth, mode: .remaining, now: now,
                               onAccount: { _ in }, onSpend: {})
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("ledger")) } action: { frames["summary"] = $0 }
            PopoverColumnsLayout(columnCount: plan.columnCount, metrics: metrics, fixedFragments: fragments) {
                ForEach(fragments) { fragment in
                    Group {
                        if let provider = fragment.providerID {
                            LedgerSectionView(provider: provider, name: provider.displayName,
                                              entries: byProvider[provider] ?? [], fragment: fragment.accountRange,
                                              capability: provider == .cursor && fragment.isFirstFragment ? capability : nil,
                                              percentageMode: .remaining, now: now, paceTolerance: .default,
                                              usesEmailAsName: true, actions: actions, readings: readings, width: metrics.columnWidth)
                        } else {
                            LedgerSpendTable(snapshots: spend, period: "Current month", onOpenSettings: {})
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("ledger")) } action: { frames[fragment.id] = $0 }
                }
            }
        }
        .frame(width: gridWidth)
        .environment(\.displayScale, scale)
        .coordinateSpace(name: "ledger")
        .environment(\.ledgerFrameProbe, LedgerFrameProbe { row, part, frame in
            if part != .detailLabel || frame.maxY > rowFrames[row]?[part]?.maxY ?? 0 {
                rowFrames[row, default: [:]][part] = frame
            }
        })
        let host = NSHostingView(rootView: stack)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()

        check(try #require(frames["summary"]), against: CGRect(x: 0, y: 0, width: gridWidth, height: LedgerMetrics.summaryHeight),
              label: "summary")
        let summaryFrame = try #require(frames["summary"])
        var leadCards: [CGRect] = []
        for column in 0..<plan.columnCount {
            let columnCards = fragments.filter { $0.column == column }
            let first = try #require(columnCards.first)
            let firstFrame = try #require(frames[first.id])
            leadCards.append(firstFrame)
            let gap = firstFrame.minY - summaryFrame.maxY
            #expect(abs(gap - LedgerMetrics.summaryToCards) <= 0.5, "Summary to column \(column): \(gap) pt")
            for (previous, next) in zip(columnCards, columnCards.dropFirst()) {
                let previousFrame = try #require(frames[previous.id])
                let nextFrame = try #require(frames[next.id])
                let measured = nextFrame.minY - previousFrame.maxY
                let expected = next.providerID == nil ? PDS.Space.s : LedgerMetrics.providerCardGap
                #expect(abs(measured - expected) <= 0.5, "\(previous.id) to \(next.id): \(measured) pt, expected \(expected)")
            }
        }
        if leadCards.count == 2 {
            let gap = leadCards[1].minX - leadCards[0].maxX
            #expect(abs(gap - LedgerMetrics.columnGap) <= 0.5, "Split-column gap \(gap) pt")
        }
        for fragment in fragments {
            let frame = try #require(frames[fragment.id])
            let bounds = try #require(fragment.fixedBounds)
            check(frame, against: CGRect(x: metrics.columnX(fragment.column), y: cardsTop + bounds.lowerBound,
                                         width: metrics.columnWidth, height: bounds.upperBound - bounds.lowerBound),
                  label: fragment.id)
            let providerEntries = fragment.providerID.flatMap { byProvider[$0] } ?? []
            if let last = (fragment.accountRange.map { providerEntries[$0] } ?? providerEntries[...]).last {
                let reading = try #require(readings[last.account.key])
                let row = try #require(rowFrames[last.account.key.description])
                let header = LedgerSectionView.headerFrameID(provider: last.account.providerID, fragment: fragment.accountRange)
                let mark = try #require(rowFrames[header]?[.cardMark])
                let nameFrame = try #require(row[.name])
                let name = LedgerSectionView.identity(for: last, usesEmailAsName: true).title
                let leading = nameFrame.minX + PopoverLedgerType.nameBearing(name) - frame.minX
                let top = last.account.providerID == .cursor && fragment.isFirstFragment
                    ? try #require(rowFrames["capability:cursor"]?[.capabilitySecondary]).minY
                    : providerHeaderTop(last.account.providerID, mark: mark)
                let bottom = try opticalBottom(of: finalParts(reading, frames: row), in: row)
                checkInsets(top: top - frame.minY, bottom: frame.maxY - bottom,
                            leading: leading, scale: scale, label: fragment.id)
            }
        }
        for entry in entries {
            let key = entry.account.key
            let reading = try #require(readings[key])
            let row = try #require(rowFrames[key.description])
            try checkAccount(row, reading: reading, key: key,
                             name: LedgerSectionView.identity(for: entry, usesEmailAsName: true).title)
            try checkNameChipCentres(row, scale: scale, label: key.description)
        }
        let wrappedStatus = try #require(rowFrames[wrapped.account.key.description]?[.status])
        #expect(abs(wrappedStatus.height - LedgerMetrics.wrappedStatusHeight) <= 0.5)
        let stopWaiting = try #require(rowFrames[waiting.account.key.description]?[.stopWaiting])
        #expect(stopWaiting.size == CGSize(width: PDS.Metrics.compactGlyphTarget, height: PDS.Metrics.compactGlyphTarget))
        let bankedParts = try #require(rowFrames[banked.account.key.description])
        try checkParts([.resetButton], in: .nameLine, frames: bankedParts, label: "interactive reset")
        let rememberedParts = try #require(rowFrames[remembered.account.key.description])
        try checkParts([.bankedChip], in: .nameLine, frames: rememberedParts, label: "remembered reset count")
        #expect(rememberedParts[.resetButton] == nil)
        let capabilityParts = try #require(rowFrames["capability:cursor"])
        let capabilityChildren: [LedgerFramePart] = [.capabilityStatus, .capabilityAction]
            + (capability.recovery.secondaryAction == nil ? [] : [.capabilitySecondary])
        try checkParts(capabilityChildren, in: .capabilityLine, frames: capabilityParts, label: "capability")
        let spendParts = try #require(rowFrames["spend:claude"])
        try checkParts([.spendName, .badge], in: .spendLine, frames: spendParts, label: "API spend")
        try checkParts([.status], in: .helpLine, frames: spendParts, label: "API spend")
        // The action sits at the trailing edge, centred on the name line and its explanation.
        let spendAction = try #require(spendParts[.spendAction])
        let spendBlock = try #require(spendParts[.spendLine]).union(try #require(spendParts[.helpLine]))
        #expect(abs(spendAction.midY - spendBlock.midY) <= 1 / scale,
                "API spend action is \(spendAction.midY - spendBlock.midY) pt off its row centre at \(scale)x")
        let spendStatus = try #require(spendParts[.status])
        #expect(spendAction.minX >= spendStatus.maxX - 0.5, "API spend action overlaps its explanation")
        let spendName = try #require(spendParts[.spendName])
        let spendBadge = try #require(spendParts[.badge])
        let spendCapCentre = spendName.maxY - 3 - PopoverLedgerType.nameFont.capHeight / 2
        #expect(abs(spendBadge.midY - spendCapCentre) <= 1 / scale,
                "API spend badge is \(spendBadge.midY - spendCapCentre) pt from the name cap centre at \(scale)x")
    }

    private func finalParts(_ reading: LedgerAccountPresentation, frames: [LedgerFramePart: CGRect]) -> [LedgerFramePart] {
        if reading.resetFeedback != nil { return [.resetFeedback] }
        let controls: [LedgerFramePart] = [.recoveryChip, .continueSetup, .showTerminal, .overflow, .stopWaiting]
        if reading.helpLineMessage != nil {
            return [.status] + (reading.putsRecoveryActionsOnNameLine ? [] : controls.filter { frames[$0] != nil })
        }
        if !reading.detailWindows.isEmpty { return reading.groupsLimits ? [.detailLabel, .limitRule] : [.detailLabel] }
        return ([.name, .status, .badge, .plan, .bankedChip, .resetButton] + controls).filter { frames[$0] != nil }
    }

    private func checkNameChipCentres(_ row: [LedgerFramePart: CGRect], scale: CGFloat, label: String) throws {
        let name = try #require(row[.name])
        let capCentre = name.maxY - 3 - PopoverLedgerType.nameFont.capHeight / 2
        for (part, frame) in row where [.badge, .plan, .bankedChip, .resetButton].contains(part) {
            #expect(abs(frame.midY - capCentre) <= 1 / scale,
                    "\(label) \(part.rawValue) is \(frame.midY - capCentre) pt from the name cap centre at \(scale)x")
            let next = [row[.firstDetailLabel], row[.resetFeedback], row[.status]]
                .compactMap { $0 }.filter { $0.midY > (row[.nameLine]?.maxY ?? name.maxY) }
                .min { $0.minY < $1.minY }
            if let next {
                #expect(frame.maxY <= next.minY, "\(label) \(part.rawValue) overlaps the next line")
            }
            // P11: Measure the visible reset box against the painted pace track.
            if part == .bankedChip || part == .resetButton, let paceBar = row[.paceBar] {
                #expect(abs(paceBar.minX - frame.maxX - 12) <= 1 / scale, "\(label) reset chip column")
            }
        }
    }

    private func entry(_ snapshot: UsageSnapshot, label: String? = nil, kind: DisplayAccountKind = .engine) -> ProviderAccountEntry {
        let provider = snapshot.providerID
        let account = label.map { ProviderAccount(id: AccountID($0.lowercased()), providerID: provider, label: $0) }
            ?? .builtIn(for: provider)
        return ProviderAccountEntry(account: account, snapshot: snapshot, kind: kind)
    }

    private func presentation(
        _ entry: ProviderAccountEntry, hidden: Set<String> = [], recovery: LedgerAccountRow.Recovery? = nil,
        resetStatus: UsageStore.ManualResetStatus? = nil, resetFeedback: String? = nil
    ) -> LedgerAccountPresentation {
        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining, now: now, paceTolerance: .default)
        let recovery = recovery ?? LedgerAccountRow.recovery(for: entry, health: recipe.health, capabilityMessage: nil)
        return LedgerAccountPresentation(recipe: recipe, hidden: hidden, recovery: recovery,
                                         resetStatus: resetStatus, resetFeedback: resetFeedback)
    }

    private func checkAccount(_ frames: [LedgerFramePart: CGRect], reading: LedgerAccountPresentation,
                              key: AccountKey, name: String) throws {
        var frames = frames
        if let frame = frames[.name] {
            let bearing = PopoverLedgerType.nameBearing(name)
            frames[.name] = CGRect(x: frame.minX + bearing, y: frame.minY, width: frame.width - bearing, height: frame.height)
        }
        let nameParts: [LedgerFramePart] = [.name] + (reading.hidesAllWindows ? [.hiddenStatus] : [])
            + [.badge, .plan, .bankedChip].filter { frames[$0] != nil }
        try checkParts(nameParts, in: .nameLine, frames: frames, label: key.description)
        if reading.message != nil {
            let recovery = reading.recovery
            var parts: [LedgerFramePart] = []
            if !recovery.chips.isEmpty { parts.append(.recoveryChip) }
            if recovery.chips.count > 1 { parts.append(.overflow) }
            if recovery.canContinue { parts.append(.continueSetup) }
            if recovery.canOpenTerminal { parts.append(.showTerminal) }
            if recovery.canStop { parts.append(.stopWaiting) }
            let statusLine: LedgerFramePart = reading.helpLineMessage == nil ? .nameLine : .helpLine
            try checkParts([.status], in: statusLine, frames: frames, label: key.description)
            try checkParts(parts, in: reading.putsRecoveryActionsOnNameLine ? .nameLine : statusLine,
                           frames: frames, label: key.description)
        }
        if reading.resetFeedback != nil {
            try checkParts([.resetFeedback], in: .resetLine, frames: frames, label: key.description)
        }
    }

    private func checkParts(
        _ children: [LedgerFramePart], in parent: LedgerFramePart, frames: [LedgerFramePart: CGRect], label: String
    ) throws {
        let bounds = try #require(frames[parent], "\(label) is missing \(parent.rawValue)")
        for child in children {
            let frame = try #require(frames[child], "\(label) is missing \(child.rawValue)")
            #expect(!frame.isEmpty, "\(label) \(child.rawValue) has no rendered area")
            #expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                    "\(label) \(child.rawValue) \(frame) exceeds \(parent.rawValue) \(bounds)")
        }
    }

    private func check(_ actual: CGRect, against expected: CGRect, label: String) {
        for (edge, measured, planned) in [("left", actual.minX, expected.minX), ("top", actual.minY, expected.minY),
                                          ("right", actual.maxX, expected.maxX), ("bottom", actual.maxY, expected.maxY)] {
            #expect(abs(measured - planned) <= 0.5, "\(label) \(edge) edge was \(measured), planned \(planned)")
        }
    }
}
