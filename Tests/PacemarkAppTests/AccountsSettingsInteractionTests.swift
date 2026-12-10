import AppKit
import Foundation
import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

@MainActor
@Suite(.sharedAppState, .serialized)
struct AccountsSettingsInteractionTests {
    @Test func cancelledPreparationCannotClearTheSuccessorTerminalsRemovalGuard() async throws {
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        let environment = configureIsolatedSetupSessions(store: store)
        let workspace = environment.supportRoot.appendingPathComponent("ClaudeProbe")
        let account = ProviderAccount.builtIn(for: .codex)
        let marker = AccountStorage.setupCompletionMarker(
            for: try #require(SetupCapableAccount(account)), builtInClaudeWorkspace: workspace
        )
        let preparationStarted = AsyncStream<Void>.makeStream()
        let successorOpened = AsyncStream<Void>.makeStream()
        let discardFinished = AsyncStream<Void>.makeStream()
        var releasePreparation: CheckedContinuation<Void, Never>?
        var attempts = 0
        let coordinator = SetupSessionCoordinator(
            prepare: { account, mode, purpose in
                attempts += 1
                if attempts == 1 {
                    await withCheckedContinuation {
                        releasePreparation = $0
                        preparationStarted.continuation.yield(())
                    }
                }
                return await SetupSessions.prepareHandoff(
                    for: account, mode: mode, purpose: purpose, builtInClaudeWorkspace: workspace,
                    codexExecutableResolver: { "/fixture/codex" },
                    codexDefaultHome: environment.supportRoot.appendingPathComponent("codex")
                )
            },
            open: { handoff in
                let result = await SetupSessions.openPreparedHandoff(
                    handoff, resolveTerminalApplication: { _ in URL(fileURLWithPath: "/fixture/Terminal.app") },
                    openScript: { _, _ in
                        let statePath = marker.pendingPath + ".state"
                        guard let state = try? String(contentsOfFile: statePath, encoding: .utf8),
                              let generation = state.split(separator: ":").dropFirst().first else { return false }
                        let claimed = URL(fileURLWithPath: marker.pendingPath + "." + generation)
                        do {
                            try Data("setup:standard:\(generation):\(getpid())\n".utf8).write(to: claimed)
                            return true
                        } catch {
                            Issue.record("Could not claim the successor’s fixture marker")
                            return false
                        }
                    },
                    copy: { _ in false }
                )
                successorOpened.continuation.yield(())
                return result
            },
            discard: { handoff in
                await SetupSessions.discardPreparedHandoff(handoff)
                discardFinished.continuation.yield(())
            },
            accountExists: { _ in true }, requestRefresh: { _ in }
        )
        defer {
            releasePreparation?.resume()
            coordinator.forceCancel(account.key)
            SetupSessions.forceCancel(for: account)
            environment.cleanup()
        }

        coordinator.begin(for: account)
        var started = preparationStarted.stream.makeAsyncIterator()
        _ = await started.next()
        coordinator.forceCancel(account.key)
        SetupSessions.forceCancel(for: account)
        coordinator.begin(for: account)
        var opened = successorOpened.stream.makeAsyncIterator()
        _ = await opened.next()
        let storage = DefaultAccountStorage(builtInClaudeWorkspace: workspace)
        let capable = try #require(SetupCapableAccount(account))
        #expect(await storage.setupHandoffIsActive(for: capable))

        releasePreparation?.resume()
        releasePreparation = nil
        var discarded = discardFinished.stream.makeAsyncIterator()
        _ = await discarded.next()
        #expect(await storage.setupHandoffIsActive(for: capable))
        #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
    }

    @Test func aReopenedSurfaceCanPresentTheBuiltInOpenCodeWarning() {
        final class VisibleWindow: NSWindow {
            override var isVisible: Bool { true }
        }

        let center = BuiltInSignInConfirmation()
        let window = VisibleWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                                   styleMask: [.borderless], backing: .buffered, defer: true)
        let view = NSView()
        window.contentView = view
        let registration = BuiltInSignInPresenterRegistration()
        let account = ProviderAccount.builtIn(for: .opencode)

        registration.appeared(in: center)
        registration.resolved(view, in: center)
        center.request(account: account, purpose: .setup, onRetry: {})
        #expect(center.pending?.presenter == registration.id)

        registration.disappeared(in: center)
        center.request(account: account, purpose: .setup, onRetry: {})
        #expect(center.pending?.presenter == nil)

        registration.appeared(in: center)
        center.request(account: account, purpose: .setup, onRetry: {})
        #expect(center.pending?.presenter == registration.id)
    }

    // P7: both sizes keep a shared source/read axis and reserve room for fixed copy.
    @Test(arguments: [CGFloat(1), 2], [CGFloat(1), 1.3])
    func accountColumnsFitBothSettingsWidthsAndRoundTheirBreakpoint(scale: CGFloat, textScale: CGFloat) throws {
        let columns = AccountsSettingsMetrics.widths(textScale: textScale).columns(scale: scale)
        let breakpoint = columns.minimumWidth(for: .inline)
        #expect(columns.resolve(width: breakpoint - 1 / scale).mode == .compactInline)
        #expect(columns.resolve(width: breakpoint).mode == .inline)
        #expect(columns.resolve(width: breakpoint + 1 / scale).mode == .inline)

        let text = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold))
        for window in [SettingsView.minimumWindowWidth, SettingsView.windowWidth] {
            let available = window - 216 - PDS.Metrics.dividerSlot - 2 * PDS.Space.xl - 2 * PDS.Metrics.cardHorizontalInset
            let plan = columns.resolve(width: available)
            let source = try #require(plan[.source])
            let lastRead = try #require(plan[.lastRead])
            let actions = try #require(plan[.actions])
            #expect(source.width >= text.width(AccountsSettingsMetrics.sourceHeading) * textScale)
            #expect(lastRead.width >= text.width(AccountsSettingsMetrics.readHeading) * textScale)
            #expect(source.x + source.width + columns.spacing == lastRead.x)
            #expect(actions.x + actions.width <= available)
        }
    }

    @Test(arguments: [CGFloat(1), 2]) func importNoticeKeepsItsOpticalFooterInset(scale: CGFloat) {
        let bottom = PacemarkImportNotice.footerBand.bottomClearance + PacemarkImportNotice.footerInset
        #expect(abs(bottom - 20) <= 1 / scale)
        let notice = NSHostingController(rootView: PacemarkImportNotice(
            running: true, loginChoice: ImportLoginChoice(), finish: { _ in }
        ).environment(\.displayScale, scale))
        #expect(notice.sizeThatFits(in: CGSize(width: 380, height: 600)).width == 380)
    }

    // P1: closing the one-time notice applies the displayed selection.
    @Test func importedLoginItemUsesTheChoiceShownAtClose() throws {
        let choice = ImportLoginChoice()
        let registration = DemoLaunchAtLogin()
        #expect(choice.enabled)
        #expect(!registration.isEnabled)
        try choice.apply(to: registration)
        #expect(registration.isEnabled)
        choice.enabled = false
        try choice.apply(to: registration)
        #expect(!registration.isEnabled)
    }

    @Test func productionProviderProvisionsBuiltInClaudeWorkspaceBeforePolling() {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-provider-workspace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let workspace = parent.appendingPathComponent("ClaudeProbe", isDirectory: true)
        let account = ProviderAccount.builtIn(for: .claude)

        _ = AppComposition.provider(
            for: account,
            builtInClaudeWorkspace: workspace
        )

        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test func guidedSetupProvisionsBuiltInClaudeWorkspaceBeforeWritingScript() async {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-setup-workspace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let workspace = parent.appendingPathComponent("ClaudeProbe", isDirectory: true)
        let result = await SetupSessions.prepareHandoff(
            for: .builtIn(for: .claude),
            mode: .standard,
            builtInClaudeWorkspace: workspace,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true")
        )

        guard case .success(let handoff) = result else {
            Issue.record("Expected setup preparation to succeed from an absent workspace")
            return
        }
        await SetupSessions.discardPreparedHandoff(handoff)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test func guidedSetupKeepsInconclusiveClaudeDiscoveryRetryable() async {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-setup-inconclusive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let result = await SetupSessions.prepareHandoff(
            for: .builtIn(for: .claude),
            mode: .standard,
            builtInClaudeWorkspace: workspace,
            claudeExecutableLocator: FixedExecutableLocator(location: .inconclusive(.shellTimeout))
        )

        #expect(result == .failure(.providerCapability(.inconclusive(.shellTimeout))))
    }

    @Test func guidedSetupForcesFreshClaudeDiscoveryBeforePreparingScript() async {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-setup-forced-discovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let locator = RecordingExecutableLocator(location: .available(path: "/usr/bin/true", source: .loginShell))

        let result = await SetupSessions.prepareHandoff(
            for: .builtIn(for: .claude),
            mode: .standard,
            builtInClaudeWorkspace: workspace,
            claudeExecutableLocator: locator
        )

        guard case .success(let handoff) = result else {
            Issue.record("Expected setup preparation to succeed")
            return
        }
        await SetupSessions.discardPreparedHandoff(handoff)
        #expect(await locator.forceRefreshes == [true])
    }

    @Test func guidedClaudeResetPreparesResetPurposeAndOfficialAuthCommands() async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-reset-preparation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let account = ProviderAccount.builtIn(for: .claude)

        let result = await SetupSessions.prepareHandoff(
            for: account,
            mode: .standard,
            purpose: .reset,
            builtInClaudeWorkspace: workspace,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true")
        )
        guard case .success(let handoff) = result else {
            Issue.record("Expected reset preparation to succeed")
            return
        }
        let prepared = try #require(SetupSessions.stagedHandoff(for: account.key))
        let script = try String(contentsOf: prepared.scriptURL, encoding: .utf8)

        #expect(handoff.purpose == .reset)
        #expect(script.contains("'/usr/bin/true' auth logout && '/usr/bin/true' auth login"))
        await SetupSessions.discardPreparedHandoff(handoff)
    }

    // MARK: - U5 (OpenCode plan): staging the sign-in handoff

    /// KTD3: a 1.x client is refused at staging with the usage read's own outcome. No script
    /// is written, so no Terminal can open.
    @Test func openCodeStagingRefusesAnOldClientBeforeAnyTerminal() async {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-oc-stage-old-\(UUID().uuidString)/ClaudeProbe", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent()) }
        let account = ProviderAccount.builtIn(for: .opencode)
        for version in ["1.1.53\n", "opencode v2.1.0"] {
            let result = await SetupSessions.prepareHandoff(
                for: account,
                mode: .standard,
                builtInClaudeWorkspace: workspace,
                openCodeExecutableResolver: { "/fake/bin/opencode" },
                openCodeExecutableOverride: nil,
                openCodeVersionReader: { _, _ in version }
            )
            #expect(result == .failure(.provider(.opencodeUpdateRequired)))
            #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
        }
        let missing = await SetupSessions.prepareHandoff(
            for: account,
            mode: .standard,
            builtInClaudeWorkspace: workspace,
            openCodeExecutableResolver: { nil },
            openCodeExecutableOverride: nil,
            openCodeVersionReader: { _, _ in "2.2.5" }
        )
        #expect(missing == .failure(.executableMissing))
    }

    /// KTD18: the built-in home never takes the DEBUG override; the version read and the
    /// script both use the resolved client, and the clipboard fallback names its path.
    @Test(arguments: [SetupHandoffPurpose.setup, .reset])
    func openCodeBuiltInStagingUsesTheResolvedClientAndItsDefaultHome(_ purpose: SetupHandoffPurpose) async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-oc-stage-\(UUID().uuidString)/ClaudeProbe", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent()) }
        let account = ProviderAccount.builtIn(for: .opencode)
        let reads = VersionReadRecorder()

        let result = await SetupSessions.prepareHandoff(
            for: account,
            mode: .standard,
            purpose: purpose,
            builtInClaudeWorkspace: workspace,
            openCodeExecutableResolver: { "/resolved/bin/opencode" },
            openCodeExecutableOverride: "/override/opencode",
            openCodeVersionReader: { path, home in
                await reads.record(path, home)
                return "opencode v2.2.5"
            }
        )
        guard case .success(let handoff) = result else {
            Issue.record("Expected OpenCode staging to succeed, got \(result)")
            return
        }
        let prepared = try #require(SetupSessions.stagedHandoff(for: account.key))
        let script = try String(contentsOf: prepared.scriptURL, encoding: .utf8)

        #expect(await reads.calls == ["/resolved/bin/opencode builtIn"])
        #expect(script.contains("unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME"))
        #expect(script.contains("'/resolved/bin/opencode' auth login --standalone opencode --method device"))
        #expect(script.contains("'/resolved/bin/opencode' auth logout --standalone opencode") == (purpose == .reset))
        #expect(!script.contains("/override/opencode"))
        #expect(script.contains("trap pacemark_setup_completed EXIT"))
        #expect(prepared.manualCommand.contains("/resolved/bin/opencode"))
        #expect(handoff.purpose == purpose)
        await SetupSessions.discardPreparedHandoff(handoff)
    }

    // MARK: - U5/AE7: the built-in sign-in warning

    /// Covers AE7: Sign In, Sign In Again (the same `openSetup`), Try Again and reset on the
    /// built-in account ask before anything is staged, every time, including after an earlier
    /// confirmed start. Cancel opens nothing.
    @Test func builtInOpenCodeSignInAsksEveryTimeAndCancelOpensNothing() async {
        let fixture = makeFixture()
        let harness = AppSetupHarness(store: fixture.store)
        let coordinator = harness.makeCoordinator()
        let builtIn = ProviderAccount.builtIn(for: .opencode)
        let center = BuiltInSignInConfirmation.shared
        center.reset()
        defer { center.reset() }

        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.performRecovery(.connectOpenCode, for: builtIn, onRetry: {})
        }
        #expect(center.pending?.account.key == builtIn.key)
        #expect(center.pending?.purpose == .setup)
        #expect(coordinator.state(for: builtIn.key) == .idle)

        if let request = center.pending { center.cancel(request) }
        await settleTasks()
        #expect(center.pending == nil)
        #expect(harness.preparedKeys.isEmpty)
        #expect(harness.openedKeys.isEmpty)

        // Confirm: the start runs for real.
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.openSetup(for: builtIn, onRetry: {})
            if let request = center.pending { center.confirm(request) }
        }
        #expect(center.pending == nil)
        #expect(coordinator.state(for: builtIn.key) == .preparing)
        await settleTasks()
        #expect(harness.preparedKeys == [builtIn.key])
        coordinator.forceCancel(builtIn.key)
        SetupSessions.forceCancel(for: builtIn)

        // Asked again after an earlier confirmed start: nothing is remembered.
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.tryAgain(for: builtIn, route: .startNewHandoff(.setup), onRetry: {})
        }
        #expect(center.pending?.purpose == .setup)
        if let request = center.pending { center.cancel(request) }

        // Reset, from Try Again's reset branch and from the direct entry point.
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.tryAgain(for: builtIn, route: .startNewHandoff(.reset), onRetry: {})
        }
        #expect(center.pending?.purpose == .reset)
        if let request = center.pending { center.cancel(request) }
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.resetSetup(for: builtIn)
        }
        #expect(center.pending?.purpose == .reset)
        SetupSessions.withCoordinator(coordinator) {
            if let request = center.pending { center.confirm(request) }
        }
        #expect(coordinator.sessionPurpose(for: builtIn.key) == .reset)
        await settleTasks()
        #expect(harness.preparedKeys == [builtIn.key, builtIn.key])
        coordinator.forceCancel(builtIn.key)
        SetupSessions.forceCancel(for: builtIn)
    }

    /// AE7: an extra account, and every other provider's built-in, start with no dialog.
    @Test func extraOpenCodeAccountsAndOtherProvidersNeverAsk() async {
        let fixture = makeFixture()
        let harness = AppSetupHarness(store: fixture.store)
        let coordinator = harness.makeCoordinator()
        let center = BuiltInSignInConfirmation.shared
        center.reset()
        defer { center.reset() }
        let extra = ProviderAccount(id: AccountID("oc-extra-\(UUID().uuidString)"), providerID: .opencode,
                                    label: "Work", isBuiltIn: false)
        let claude = ProviderAccount.builtIn(for: .claude)

        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.openSetup(for: extra, onRetry: {})
            SetupSessions.openSetup(for: claude, onRetry: {})
        }
        #expect(center.pending == nil)
        await settleTasks()
        #expect(harness.preparedKeys == [extra.key, claude.key])
        for account in [extra, claude] {
            coordinator.forceCancel(account.key)
            SetupSessions.forceCancel(for: account)
        }
    }

    /// The Settings reset dialog is the built-in warning itself, so it asks once, not twice.
    @Test func settingsResetDialogCarriesTheOpenCodeWarning() {
        let builtIn = ProviderAccount.builtIn(for: .opencode)
        let message = AccountsSettingsInteractions.resetDialogMessage(for: builtIn, providerDisplayName: "OpenCode")
        #expect(message == SettingsCopy.opencodeBuiltInResetWarning)
        #expect(AccountsSettingsInteractions.resetDialogMessage(
            for: .builtIn(for: .codex), providerDisplayName: "Codex"
        ).contains("switches the Codex CLI login"))
    }

    /// U12 (b): a Console login adds an OAuth credential and makes it active; a stored key is
    /// kept. The copy says so, never that the key is replaced or removed, and the Terminal
    /// claim stays modest for users who moved OpenCode's data (KTD10).
    @Test func builtInWarningCopyMatchesWhatALoginDoesToAStoredKey() {
        let signIn = SettingsCopy.opencodeBuiltInSignInWarning
        #expect(signIn.contains("A saved API key stays saved"))
        #expect(signIn.contains("makes it the active login"))
        for text in [signIn, SettingsCopy.opencodeBuiltInResetWarning] {
            #expect(!text.localizedCaseInsensitiveContains("replace"))
            #expect(text.contains("Terminal normally uses"))
            #expect(!text.contains("'"))
            #expect(!text.localizedCaseInsensitiveContains("connect"))
        }
        #expect(BuiltInSignInConfirmation.title(for: .setup) == "Sign in to OpenCode Console?")
        #expect(BuiltInSignInConfirmation.title(for: .reset) == "Sign out and set up again?")
        #expect(BuiltInSignInConfirmation.confirmLabel(for: .setup) == "Sign In")
    }

    @Test func builtInResetAlertTreatsEscapeAsCancelAndHasNoReturnActionAfterLayout() throws {
        let (alert, confirmation) = BuiltInSignInConfirmation.makeAlert(for: .reset)
        alert.layout()
        let cancel = try #require(alert.buttons.first)
        let reset = try #require(alert.buttons.dropFirst().first)
        #expect(cancel.title == "Cancel")
        #expect(cancel.keyEquivalent == "\u{1b}")
        #expect(alert.window.defaultButtonCell == nil)
        #expect(reset.keyEquivalent.isEmpty)
        #expect(reset.hasDestructiveAction)
        #expect(confirmation == .alertSecondButtonReturn)
    }

    @Test func borrowedCodexStagesTheExactHomeAndExecutableForBothSources() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("pacemark-codex-\(UUID())", isDirectory: true)
        let home = root.appendingPathComponent("Work's Codex")
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let path = try #require(BorrowedHomePaths.existingDirectory(home))
        let executable = "/fixture/Work's Codex/codex"
        let manual = ProviderAccount(
            borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Manual"
        )
        let t3 = ProviderAccount(
            borrowing: .init(path: path, source: .t3Instance(instanceID: "fixture", displayName: nil)),
            providerID: .codex, label: "Managed"
        )
        for account in [manual, t3] {
            let result = await SetupSessions.prepareHandoff(
                for: account, mode: .standard, builtInClaudeWorkspace: root.appendingPathComponent("ClaudeProbe"),
                borrowedCodexExecutableResolver: { _ in executable }
            )
            guard case .success(let handoff) = result else {
                Issue.record("Codex folder login could not be staged")
                return
            }
            let staged = try #require(SetupSessions.stagedHandoff(for: account.key))
            let escapedHome = path.rawPath.replacingOccurrences(of: "'", with: "'\\''")
            let escapedExecutable = executable.replacingOccurrences(of: "'", with: "'\\''")
            #expect(staged.manualCommand == "CODEX_HOME='\(escapedHome)' '\(escapedExecutable)' login")
            let script = try String(contentsOf: staged.scriptURL, encoding: .utf8)
            #expect(script.contains("export CODEX_HOME='\(escapedHome)'"))
            #expect(script.contains("'\(escapedExecutable)' login"))
            #expect(!script.contains("cli_auth_credentials_store"))
            await SetupSessions.discardPreparedHandoff(handoff)
        }

        #expect(SetupSessions.recoveryRoute(for: .connectCodex, account: manual) == .setup(.standard))
        #expect(SetupSessions.recoveryRoute(for: .connectCodex, account: t3) == .setup(.standard))
        let presentation = ProviderSetupOutcome.codexAPIKeyHome.recoveryPresentation(for: t3)
        #expect(presentation.primaryLabel == "Sign In")
        #expect(presentation.primaryAction == .connectCodex)
    }

    @Test func defaultCodexHandoffPinsItsHomeAndCleansUpIfTerminalRejectsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pacemark-codex-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("Default's Codex", isDirectory: true)
        let account = ProviderAccount.builtIn(for: .codex)
        let executable = "/fixture/codex"
        let result = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, builtInClaudeWorkspace: root.appendingPathComponent("ClaudeProbe"),
            codexExecutableResolver: { executable }, codexDefaultHome: home
        )
        guard case .success(let handoff) = result else { Issue.record("Could not stage CLI login"); return }
        let staged = try #require(SetupSessions.stagedHandoff(for: account.key))
        #expect(staged.manualCommand == CodexCLI.accountLoginCommand(codexHome: home.path, executablePath: executable))
        var copied: String?
        let terminal = URL(fileURLWithPath: "/fixture/Terminal.app", isDirectory: true)
        let opened = await SetupSessions.openPreparedHandoff(
            handoff,
            resolveTerminalApplication: { bundleID in
                #expect(bundleID == "com.apple.Terminal")
                return terminal
            },
            openScript: { script, application in
                #expect(script == staged.scriptURL)
                #expect(application == terminal)
                return false
            },
            copy: { copied = $0; return true }
        )
        guard case .failure(.terminalRejected) = opened else {
            Issue.record("Expected Terminal rejection")
            return
        }
        #expect(copied == staged.manualCommand)
        #expect(!FileManager.default.fileExists(atPath: staged.scriptURL.path))
        #expect(!AccountStorage.setupHandoffIsActive(marker: staged.completionMarker))
    }

    @Test(arguments: [".codex", ".codex-custom"])
    func codexFixtureSignInStagesTheSameHomesAsUsageIncludingUntrackedLocal(defaultFolder: String) async throws {
        let temp = try #require(BorrowedHomePaths.existingDirectory(FileManager.default.temporaryDirectory))
        let root = temp.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuredHome = root.appendingPathComponent(defaultFolder).path
        let fixture = try RealShapeFixture(home: root, configuredCodexHome: configuredHome)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let builtInHome = CodexCLI.defaultHome(userHome: root, configuredHome: configuredHome)
        let accounts = store.accounts(for: .codex) + store.availableCodexLogins()
        let expectedFolders = ["Main": defaultFolder, "100": ".codex-t3/pro100",
                               "200": ".codex-t3/pro200", "Local": ".codex-local"]
        #expect(CodexSetupSession.loginCommand(codexDefaultHome: builtInHome).hasPrefix("CODEX_HOME='\(builtInHome.path)' "))
        for (label, folder) in expectedFolders {
            let account = try #require(accounts.first { $0.label == label })
            let expected = root.appendingPathComponent(folder).path
            let configuration = ProviderAccountConfiguration.make(
                for: account, userHome: root, configuredCodexHome: configuredHome
            )
            let usageHome = try #require(configuration.codexHomeDirectory)
            #expect(BorrowedHomePaths.existingDirectory(usageHome)?.rawPath == expected)
            let result = await SetupSessions.prepareHandoff(
                for: account, mode: .standard, builtInClaudeWorkspace: root.appendingPathComponent("ClaudeProbe"),
                borrowedCodexExecutableResolver: { _ in "/fixture/bin/codex" },
                codexExecutableResolver: { "/fixture/bin/codex" }, codexDefaultHome: builtInHome
            )
            guard case .success(let handoff) = result else {
                Issue.record("Could not stage fixture sign-in for \(label)")
                continue
            }
            let staged = SetupSessions.stagedHandoff(for: account.key)
            #expect(staged?.manualCommand.hasPrefix("CODEX_HOME='\(usageHome.path)' ") == true)
            if let staged {
                let script = try String(contentsOf: staged.scriptURL, encoding: .utf8)
                #expect(script.contains("export CODEX_HOME='\(usageHome.path)'"))
            }
            await SetupSessions.discardPreparedHandoff(handoff)
        }
    }

    @Test func confirmationUsesOnlyVisibleWindows() {
        let a = UUID(), b = UUID(), c = UUID()
        typealias Candidate = BuiltInSignInConfirmation.PresenterCandidate
        #expect(BuiltInSignInConfirmation.choosePresenter(from: [
            Candidate(id: a, isKey: false, isVisible: true),
            Candidate(id: b, isKey: true, isVisible: true),
            Candidate(id: c, isKey: false, isVisible: false),
        ]) == b)
        #expect(BuiltInSignInConfirmation.choosePresenter(from: [
            Candidate(id: a, isKey: false, isVisible: true),
            Candidate(id: c, isKey: false, isVisible: false),
        ]) == a)
        #expect(BuiltInSignInConfirmation.choosePresenter(from: [
            Candidate(id: a, isKey: false, isVisible: false),
            Candidate(id: c, isKey: true, isVisible: false),
        ]) == nil)
        #expect(BuiltInSignInConfirmation.choosePresenter(from: []) == nil)
    }

    @Test func openCodeInstallRouteIsTheDocsPageAndTheNoGoRowCarriesTheWorkspaceNote() {
        #expect(SetupSessions.recoveryRoute(for: .installOpenCodeCLI) == .documentation(OpenCodeCLI.installationURL))
        #expect(PlanStatusActionRow.primaryHelp(for: .seeOpenCodeGoPlans) == SettingsCopy.opencodeWorkspaceScope)
        #expect(PlanStatusActionRow.primaryHelp(for: .checkNow) == nil)
        #expect(SetupSessions.failureMessage(
            for: .executableMissing, account: .builtIn(for: .opencode)
        ) == "OpenCode CLI wasn’t found. Install or update it, then try again.")
    }

    @Test func addFlowReachesPreparingWaitingAndLiveForEachProviderWithoutMountedViews() async {
        for providerID in [ProviderID.claude, .codex] {
            let fixture = makeFixture()
            let harness = AppSetupHarness(store: fixture.store)
            let coordinator = harness.makeCoordinator()

            guard let account = AccountsSettingsInteractions.addAccount(
                for: providerID,
                to: fixture.store,
                openSetup: { coordinator.begin(for: $0) }
            ) else {
                Issue.record("Expected an additional \(providerID.raw) account")
                continue
            }

            #expect(coordinator.state(for: account.key) == .preparing)
            await settleTasks()
            #expect(coordinator.state(for: account.key) == .waiting(attempt: 0))
            #expect(harness.preparedKeys == [account.key])
            #expect(harness.openedKeys == [account.key])
            if providerID == .codex {
                coordinator.handoffDidEnd(account.key, completion: .succeeded)
                #expect(coordinator.state(for: account.key) == .verifying)
            }

            coordinator.receive(
                .init(
                    providerID: providerID,
                    windows: [],
                    planLabel: nil,
                    capturedAt: Date(),
                    freshness: .live
                ),
                for: account.key
            )
            #expect(coordinator.state(for: account.key) == .connected)

            let builtIn = fixture.store.accounts(for: providerID).first(where: \.isBuiltIn)!
            #expect(coordinator.state(for: builtIn.key) == .idle)
        }
    }

    @Test func addOpensOnlyTheCreatedAccountAndHonorsTheProviderCap() {
        let fixture = makeFixture()
        var opened: [AccountKey] = []

        let extras = AccountRegistry.testedEnvelope - 1
        for _ in 0..<extras {
            let added = AccountsSettingsInteractions.addAccount(
                for: .claude,
                to: fixture.store,
                openSetup: { opened.append($0.key) }
            )
            #expect(added != nil)
        }

        #expect(fixture.store.accounts(for: .claude).count == AccountRegistry.testedEnvelope)
        #expect(Set(opened).count == extras)
        #expect(AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: fixture.store,
            openSetup: { opened.append($0.key) }
        ) == nil)
        #expect(opened.count == extras)
    }

    @Test func everyProviderHasADefaultCLIPath() {
        let providers: [ProviderID] = [.codex, .claude, .antigravity, .grok, .cursor, .copilot, .opencode]
        #expect(providers.compactMap(AccountsSettingsInteractions.defaultCLIPath(for:))
                == ["~/.codex", "~/.claude", "~/.gemini", "~/.grok", "~/.cursor", "~/.config/gh", "~/.local/share/opencode"])
    }

    @Test func renameCommitsTrimmedFocusLossDraftAndRejectsBlankDraft() {
        let fixture = makeFixture()
        guard let account = AccountsSettingsInteractions.addAccount(
            for: .codex,
            to: fixture.store,
            openSetup: { _ in }
        ) else {
            Issue.record("Expected an additional Codex account")
            return
        }

        #expect(AccountsSettingsInteractions.commitLabel(
            "  Work Account \n",
            for: account,
            in: fixture.store
        ))
        #expect(fixture.store.accounts(for: .codex).first(where: { $0.key == account.key })?.label == "Work Account")

        let renamed = fixture.store.accounts(for: .codex).first(where: { $0.key == account.key })!
        #expect(!AccountsSettingsInteractions.commitLabel("   ", for: renamed, in: fixture.store))
        #expect(fixture.store.accounts(for: .codex).first(where: { $0.key == account.key })?.label == "Work Account")
    }

    @Test func committedRenameIgnoresLateFieldWriteAfterFocusMoves() {
        let work = ProviderAccount(
            id: AccountID("work"),
            providerID: .claude,
            label: "Work QA"
        )
        let studio = ProviderAccount(
            id: AccountID("studio"),
            providerID: .claude,
            label: "Studio"
        )

        #expect(!acceptsAccountLabelDraftChange(
            for: work.key,
            focusedAccountKey: studio.key
        ))
        #expect(accountLabelFieldValue(
            for: work,
            savedName: work.label,
            draft: "Work",
            focusedAccountKey: studio.key
        ) == "Work QA")
        #expect(acceptsAccountLabelDraftChange(
            for: work.key,
            focusedAccountKey: work.key
        ))
        #expect(accountLabelFieldValue(
            for: work,
            savedName: work.label,
            draft: "Work QA Draft",
            focusedAccountKey: work.key
        ) == "Work QA Draft")
    }

    // P1: a fallback identifies the row but the name editor opens with an empty field.
    @Test func unnamedAccountUsesADimNativePromptWhenEditing() throws {
        let account = ProviderAccount.builtIn(for: .codex)
        let value = accountLabelFieldValue(for: account, savedName: "", draft: nil, focusedAccountKey: account.key)
        #expect(value.isEmpty)
        let host = NSHostingView(rootView: TextField("Account name", text: .constant(value),
                                                      prompt: accountNamePrompt(visible: true)))
        host.frame = NSRect(x: 0, y: 0, width: 180, height: 40)
        host.layoutSubtreeIfNeeded()
        func findField(in view: NSView) -> NSTextField? {
            (view as? NSTextField) ?? view.subviews.lazy.compactMap { findField(in: $0) }.first
        }
        let editor = try #require(findField(in: host))
        #expect(editor.stringValue.isEmpty)
        let prompt = try #require(editor.placeholderAttributedString)
        #expect(prompt.string == "Account name")
        let ink = try #require(prompt.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(ink.alphaComponent < 1)
    }

    // P1: typing the same text as a displayed fallback is still a real edit.
    @Test func typingTheFallbackNameSavesItAsAnExplicitName() throws {
        let fixture = makeFixture()
        let rows = fixture.store.displayAccounts(for: .claude)
        let row = try #require(rows.first)
        #expect(fixture.store.accountNameForEditing(row.account).isEmpty)
        let draft = ProviderAccount.builtInDefaultLabel
        let pending = AccountsSettingsInteractions.pendingLabelCommits(drafts: [row.key: draft], rows: rows, in: fixture.store)
        #expect(pending.map(\.key) == [row.key])
        #expect(AccountsSettingsInteractions.commitLabel(draft, for: row, in: fixture.store))
        #expect(fixture.store.accountNameForEditing(row.account) == draft)
    }

    @Test func removalFailureKeepsTheSelectedRowAndRetryRemovesOnlyThatAccount() async {
        let storage = InteractionStorage(removals: [.failure(.removeFailed), .success(())])
        let fixture = makeFixture(storage: storage)
        guard let account = AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: fixture.store,
            openSetup: { _ in }
        ) else {
            Issue.record("Expected an additional Claude account")
            return
        }

        #expect(await AccountsSettingsInteractions.removeAccount(account, from: fixture.store) == .failed)
        #expect(fixture.store.accounts(for: .claude).contains(where: { $0.key == account.key }))
        #expect(fixture.store.accountRemovalStates[account.key] == .failed)

        #expect(await AccountsSettingsInteractions.removeAccount(account, from: fixture.store) == .removed)
        #expect(!fixture.store.accounts(for: .claude).contains(where: { $0.key == account.key }))
        #expect(fixture.store.accounts(for: .claude).contains(where: { $0.isBuiltIn }))
        #expect(storage.removedKeys == [account.key, account.key])
    }

    @Test func builtInRemovalRoutesToStopTrackingWithoutTouchingDisk() async {
        let storage = InteractionStorage()
        let fixture = makeFixture(storage: storage)
        guard let extra = AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: fixture.store,
            openSetup: { _ in }
        ) else {
            Issue.record("Expected an additional Claude account")
            return
        }
        let builtIn = fixture.store.accounts(for: .claude).first(where: \.isBuiltIn)!

        #expect(await AccountsSettingsInteractions.removeAccount(builtIn, from: fixture.store) == .removed)
        #expect(fixture.store.accounts(for: .claude).map(\.key) == [extra.key])
        // Stop-tracking is registry-only: the CLI's own config home is never deleted.
        #expect(storage.removedKeys.isEmpty)
        #expect(fixture.store.isBuiltInTrackingStopped(for: .claude))

        let resumed = AccountsSettingsInteractions.resumeTrackingBuiltIn(for: .claude, in: fixture.store)
        #expect(resumed?.id == .primary)
        #expect(fixture.store.accounts(for: .claude).first?.isBuiltIn == true)
        #expect(!fixture.store.isBuiltInTrackingStopped(for: .claude))
        await settleTasks()
    }

    /// Resume is the undo for stop-tracking, so the resurfaced row has to poll now
    /// rather than at the next timer tick — and only that row: each Claude fetch is a
    /// 20–30s CLI session, so a fan-out here would be an expensive silent regression.
    @Test func resumeTrackingRefreshesOnlyTheResumedBuiltInRow() async {
        let fetches = AccountFetchRecorder()
        let defaults = DemoMemoryDefaults()

        let store = UsageStore(
            providers: [
                CountingAccountProvider(id: .claude, accountID: .primary, fetches: fetches),
                CountingAccountProvider(id: .codex, accountID: .primary, fetches: fetches),
            ],
            preferences: Preferences(defaults: defaults),
            accountRegistry: AccountRegistry(defaults: defaults),
            accountStorage: InteractionStorage(),
            providerFactory: { account in
                CountingAccountProvider(id: account.providerID, accountID: account.id, fetches: fetches)
            }
        )
        guard let extra = AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: store,
            openSetup: { _ in }
        ) else {
            Issue.record("Expected an additional Claude account")
            return
        }
        let builtIn = store.accounts(for: .claude).first(where: \.isBuiltIn)!
        #expect(await AccountsSettingsInteractions.removeAccount(builtIn, from: store) == .removed)
        await settleTasks()
        await fetches.reset()

        #expect(AccountsSettingsInteractions.resumeTrackingBuiltIn(for: .claude, in: store)?.id == .primary)
        await settleTasks()

        #expect(await fetches.count(for: builtIn.key) == 1)
        #expect(await fetches.count(for: extra.key) == 0)
        #expect(await fetches.count(for: AccountKey(providerID: .codex, accountID: .primary)) == 0)
    }

    @Test func everyRecoveryActionHasOneAppBoundaryRoute() {
        let expected: [(SetupRecoveryAction, SetupSessions.RecoveryRoute)] = [
            (.installClaudeCLI, .documentation(URL(string: "https://code.claude.com/docs/en/installation")!)),
            (.openClaudeSetup, .setup(.standard)),
            (.installCodexCLI, .documentation(URL(string: "https://developers.openai.com/codex/cli/")!)),
            (.connectCodex, .setup(.standard)),
            (.connectCodexDeviceCode, .setup(.deviceCode)),
            (.reconnectCodex, .setup(.standard)),
            (.installGrokCLI, .documentation(URL(string: "https://grok.com/news/cursor-is-now-grok-build")!)),
            (.connectGrok, .setup(.standard)),
            (.connectGrokDeviceCode, .setup(.deviceCode)),
            (.reconnectGrok, .setup(.standard)),
            (.installCursorAgent, .documentation(URL(string: "https://grok.com/news/cursor-is-now-grok-build")!)),
            (.connectCursor, .setup(.standard)),
            (.installCopilotCLI, .documentation(CopilotCLI.installationURL)),
            (.connectCopilot, .setup(.standard)),
            (.installOpenCodeCLI, .documentation(URL(string: "https://opencode.ai/docs/")!)),
            (.updateOpenCode, .documentation(URL(string: "https://anoma.ly/notes/opencode-2-0")!)),
            (.connectOpenCode, .setup(.standard)),
            (.seeOpenCodeGoPlans, .documentation(URL(string: "https://opencode.ai/go")!)),
            // KTD21: the same feedback email as Settings › About.
            (.contactSupport, .feedbackIssue),
            // KTD5 (2026-09-19 sign-in plan): Claude's approval handoff shares Cursor's
            // trust route; only Sign In still routes to `.setup(.standard)`.
            (.openClaudeWorkspace, .workspaceTrust),
            // A startup question is answered in the same interactive launch.
            (.answerClaudeQuestion, .workspaceTrust),
            (.openCursorWorkspace, .workspaceTrust),
            (.reviewCursorTools, .cursorTools),
            (.showPrivacyGuidance, .privacyGuidance(URL(string: "https://support.apple.com/guide/mac-help/control-access-to-files-and-folders-on-mac-mchld5a35146/mac")!)),
            (.resolveCodexStorage, .setup(.standard)),
            (.checkNow, .checkNow),
        ]

        for (action, route) in expected {
            #expect(SetupSessions.recoveryRoute(for: action) == route)
        }
    }

    @Test func stopWaitingClearsSetupActiveRemovalRefusalAndRoutesForceCancel() async {
        let storage = InteractionStorage(setupHandoffActive: true)
        let fixture = makeFixture(storage: storage)
        let account = try! #require(AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: fixture.store,
            openSetup: { _ in }
        ))
        #expect(await fixture.store.removeAccount(account.key) == .setupActive)
        #expect(fixture.store.accountRemovalStates[account.key] == .setupActive)
        var cancelled: [AccountKey] = []

        AccountsSettingsInteractions.stopWaiting(
            for: account,
            in: fixture.store,
            forceCancel: { cancelled.append($0.key) }
        )

        #expect(cancelled == [account.key])
        #expect(fixture.store.accountRemovalStates[account.key] == nil)
    }

    // MARK: - R9/R10/R11: the provider group's subscription switch (KTD6)

    @Test func providerSwitchStaysEnabledWhileNoAccountHasAnOpenHandoff() {
        let accounts = [
            ProviderAccount.builtIn(for: .claude),
            ProviderAccount(id: AccountID("work"), providerID: .claude, label: "Work"),
        ]

        let presentation = AccountsSettingsInteractions.subscriptionSwitchPresentation(
            providerDisplayName: "Claude",
            accounts: accounts,
            isSurfaceEnabled: true,
            hasActiveHandoff: { _ in false }
        )

        #expect(presentation.isEnabled)
        #expect(presentation.helpText == nil)
        #expect(presentation.accessibilityLabel == "Claude subscription")
    }

    @Test func providerSwitchDisablesWithANamedReasonWhileASignInIsOpen() {
        let builtIn = ProviderAccount.builtIn(for: .claude)
        let work = ProviderAccount(id: AccountID("work"), providerID: .claude, label: "Work")

        let whileOn = AccountsSettingsInteractions.subscriptionSwitchPresentation(
            providerDisplayName: "Claude",
            accounts: [builtIn, work],
            isSurfaceEnabled: true,
            hasActiveHandoff: { $0.key == work.key }
        )
        #expect(!whileOn.isEnabled)
        #expect(whileOn.helpText == "Finish or stop the sign-in in progress before turning Claude off.")

        let whileOff = AccountsSettingsInteractions.subscriptionSwitchPresentation(
            providerDisplayName: "Claude",
            accounts: [builtIn, work],
            isSurfaceEnabled: false,
            hasActiveHandoff: { $0.key == work.key }
        )
        #expect(!whileOff.isEnabled)
        #expect(whileOff.helpText == "Finish or stop the sign-in in progress before turning Claude on.")
    }

    @Test func providerOffDimsRowsAndHidesFetchStateWhileManagementStaysLive() {
        let accounts = [
            ProviderAccount.builtIn(for: .grok),
            ProviderAccount(id: AccountID("second"), providerID: .grok, label: "Second"),
        ]

        let off = AccountsSettingsInteractions.providerGroupPresentation(
            providerDisplayName: "Grok",
            accounts: accounts,
            isSurfaceEnabled: false,
            hasActiveHandoff: { _ in false }
        )

        #expect(off.dimsAccountRows)
        // R11: "off" means "not fetched", never "unmanageable" — fetch-derived status
        // hides, but a sign-in the user starts anyway still reports itself.
        #expect(off.hidesAccountStatus(isSetupState: false))
        #expect(!off.hidesAccountStatus(isSetupState: true))
        #expect(off.hidesFetchRecovery)
        #expect(off.hidesCapabilityBanner)
        // R2B1: one constant behind the Accounts help line and the Menu Bar Off tooltip, and
        // no trailing stop — the two sites used to disagree on exactly that.
        #expect(off.offHelpText == "Not read while this provider is off")
        #expect(off.offHelpText == SettingsCopy.providerOffNotice)
        #expect(SettingsCopy.providerOffAccessibilityLabel
                == "Off: not read while this provider is off")
        #expect(off.subscriptionSwitch.isEnabled)

        let on = AccountsSettingsInteractions.providerGroupPresentation(
            providerDisplayName: "Grok",
            accounts: accounts,
            isSurfaceEnabled: true,
            hasActiveHandoff: { _ in false }
        )
        #expect(!on.dimsAccountRows)
        #expect(!on.hidesAccountStatus(isSetupState: false))
        #expect(!on.hidesAccountStatus(isSetupState: true))
        #expect(!on.hidesFetchRecovery)
        #expect(!on.hidesCapabilityBanner)
        #expect(on.offHelpText == nil)
    }

    @Test func leavingAccountsCommitsOnlyTheDraftsThatWouldChangeALabel() {
        let fixture = makeFixture()
        let account = try! #require(AccountsSettingsInteractions.addAccount(
            for: .codex,
            to: fixture.store,
            openSetup: { _ in }
        ))
        let builtIn = try! #require(fixture.store.accounts(for: .codex).first { $0.isBuiltIn })

        let pending = AccountsSettingsInteractions.pendingLabelCommits(
            drafts: [
                account.key: "  Studio  ",
                builtIn.key: "   ",
            ],
            rows: fixture.store.displayAccounts(for: .codex),
            in: fixture.store
        )

        // Blank drafts are not renames; the unchanged built-in label stays put.
        #expect(pending.map(\.key) == [account.key])

        for pendingAccount in pending {
            AccountsSettingsInteractions.commitLabel(
                "  Studio  ",
                for: pendingAccount,
                in: fixture.store
            )
        }
        #expect(fixture.store.accounts(for: .codex).first { $0.key == account.key }?.label == "Studio")
        #expect(fixture.store.accounts(for: .codex).first { $0.key == builtIn.key }?.label == builtIn.label)

        // A draft identical to the stored label is not a pending commit either.
        let settled = try! #require(fixture.store.accounts(for: .codex).first { $0.key == account.key })
        #expect(AccountsSettingsInteractions.pendingLabelCommits(
            drafts: [settled.key: "Studio"],
            rows: fixture.store.displayAccounts(for: .codex),
            in: fixture.store
        ).isEmpty)
    }

    @Test func forceCancelClearsDurableMarkersAndRelaunchRestoresNoGhostSession() throws {
        let fixture = makeFixture()
        let supportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-force-cancel-relaunch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportRoot) }
        let workspace = supportRoot.appendingPathComponent("ClaudeProbe", isDirectory: true)
        let account = ProviderAccount.builtIn(for: .claude)
        let marker = AccountStorage.setupCompletionMarker(
            for: SetupCapableAccount(account)!,
            builtInClaudeWorkspace: workspace
        )
        try AccountStorage.prepareSetupCompletionMarker(marker)
        try Data("complete:1\n".utf8).write(to: URL(fileURLWithPath: marker.completedPath))
        SetupSessions.configure(
            store: fixture.store,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true"),
            builtInClaudeWorkspace: workspace
        )
        #expect(SetupSessions.hasActiveHandoff(for: account))

        SetupSessions.forceCancel(for: account)

        #expect(!FileManager.default.fileExists(atPath: marker.pendingPath))
        #expect(!FileManager.default.fileExists(atPath: marker.completedPath))
        #expect(!SetupSessions.hasActiveHandoff(for: account))

        SetupSessions.configure(
            store: fixture.store,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true"),
            builtInClaudeWorkspace: workspace
        )
        #expect(SetupSessions.state(for: account) == .idle)
        #expect(!SetupSessions.hasActiveHandoff(for: account))
    }

    @Test func lateCompletionAfterForceCancelDoesNotRestoreGhostSessionOnRelaunch() throws {
        let fixture = makeFixture()
        let supportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-force-cancel-late-completion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportRoot) }
        let workspace = supportRoot.appendingPathComponent("ClaudeProbe", isDirectory: true)
        let account = ProviderAccount.builtIn(for: .claude)
        let marker = AccountStorage.setupCompletionMarker(
            for: SetupCapableAccount(account)!,
            builtInClaudeWorkspace: workspace
        )
        try AccountStorage.prepareSetupCompletionMarker(marker)

        // Deterministically model the wrapper's EXIT trap after it has accepted the
        // pending owner but before it publishes completion.
        #expect(AccountStorage.setupHandoffIsActive(marker: marker))
        SetupSessions.configure(
            store: fixture.store,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true"),
            builtInClaudeWorkspace: workspace
        )
        SetupSessions.forceCancel(for: account)
        try Data("complete:setup:0\n".utf8)
            .write(to: URL(fileURLWithPath: marker.completedPath))

        SetupSessions.configure(
            store: fixture.store,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true"),
            builtInClaudeWorkspace: workspace
        )

        #expect(SetupSessions.state(for: account) == .idle)
        #expect(!SetupSessions.hasActiveHandoff(for: account))
    }

    @Test func relaunchRestoresResetPurposeFromCompletedMarkerBeforeVerification() async throws {
        let fixture = makeFixture()
        await fixture.store.refreshAll()
        let supportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-reset-relaunch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportRoot) }
        let workspace = supportRoot.appendingPathComponent("ClaudeProbe", isDirectory: true)
        let account = ProviderAccount.builtIn(for: .claude)
        let marker = AccountStorage.setupCompletionMarker(
            for: SetupCapableAccount(account)!,
            builtInClaudeWorkspace: workspace
        )
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: marker.completedPath).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("complete:reset:0\n".utf8)
            .write(to: URL(fileURLWithPath: marker.completedPath))
        #expect(fixture.store.snapshot(for: account.key).freshness == .live)

        SetupSessions.configure(
            store: fixture.store,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true"),
            builtInClaudeWorkspace: workspace
        )

        #expect(SetupSessions.state(for: account) == .verifying)
        #expect(fixture.store.snapshot(for: account.key).freshness == .pending)
        #expect(!FileManager.default.fileExists(atPath: marker.completedPath))
    }

    @Test func builtInResetPresentationCoversLoneExtraAndDemoStores() {
        let fixture = makeFixture()
        let builtIn = ProviderAccount.builtIn(for: .claude)
        #expect(AccountsSettingsInteractions.builtInRowActions(
            for: builtIn,
            in: fixture.store
        ) == .resetOnly)

        _ = fixture.store.addAccount(for: .claude)
        #expect(AccountsSettingsInteractions.builtInRowActions(
            for: builtIn,
            in: fixture.store
        ) == .resetAndStopTracking)

        let demoStore = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
            ],
            preferences: Preferences(defaults: DemoMemoryDefaults()),
            accounts: [builtIn]
        )
        #expect(AccountsSettingsInteractions.builtInRowActions(
            for: builtIn,
            in: demoStore
        ) == .unavailable)
    }

    @Test(arguments: [AntigravitySourcePreference.systemCLI, .t3Managed])
    func antigravityOffersStopTrackingWithoutAReset(source: AntigravitySourcePreference) async {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        preferences.antigravitySourcePreference = source
        let provider = DemoUsageProvider(id: .antigravity, displayName: "Antigravity", snapshot: .pending(for: .antigravity))
        let store = UsageStore(providers: [provider], preferences: preferences, accountRegistry: AccountRegistry(defaults: defaults),
                               accountStorage: InteractionStorage(), providerFactory: { _ in provider })
        let account = ProviderAccount.builtIn(for: .antigravity)
        let row = DisplayAccount(account: account, kind: .engine)

        #expect(store.accounts(for: .antigravity).contains(account))
        #expect(!store.canResetBuiltInAccount(for: .antigravity))
        #expect(AccountsSettingsInteractions.builtInRowActions(for: account, in: store) == .unavailable)
        let resetStarted = AccountsSettingsInteractions.resetBuiltIn(account, in: store, beginReset: { _ in
            Issue.record("Antigravity should not open a reset handoff")
        })
        #expect(!resetStarted)
        #expect(await AccountsSettingsInteractions.stopTrackingSource(row, in: store) == .removed)
        #expect(store.isBuiltInTrackingStopped(for: .antigravity))
    }

    @Test func builtInResetRoutesOnlyConfiguredBuiltInAccountToCoordinatorEntryPoint() {
        let fixture = makeFixture()
        let builtIn = ProviderAccount.builtIn(for: .codex)
        let extra = ProviderAccount(
            id: AccountID("extra"),
            providerID: .codex,
            label: "Extra",
            isBuiltIn: false
        )
        var resetKeys: [AccountKey] = []

        let resetBuiltIn = AccountsSettingsInteractions.resetBuiltIn(
            builtIn,
            in: fixture.store,
            beginReset: { resetKeys.append($0.key) }
        )
        let resetExtra = AccountsSettingsInteractions.resetBuiltIn(
            extra,
            in: fixture.store,
            beginReset: { resetKeys.append($0.key) }
        )

        #expect(resetBuiltIn)
        #expect(!resetExtra)
        #expect(resetKeys == [builtIn.key])
    }

    @Test func promotionPresentationDistinguishesPrimaryAvailableAndDemoRows() {
        let fixture = makeFixture()
        let builtIn = ProviderAccount.builtIn(for: .claude)
        let extra = try! #require(fixture.store.addAccount(for: .claude))

        #expect(AccountsSettingsInteractions.promotionState(for: builtIn, in: fixture.store) == .primary)
        #expect(AccountsSettingsInteractions.promotionState(for: extra, in: fixture.store) == .available)

        let demoStore = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot, accountID: extra.id),
            ],
            preferences: Preferences(defaults: DemoMemoryDefaults()),
            accounts: [builtIn, extra]
        )
        #expect(AccountsSettingsInteractions.promotionState(for: extra, in: demoStore) == .unavailable)
    }

    @Test func makeMainReturnsFocusAndVoiceOverContextForTheMovedRow() {
        let fixture = makeFixture()
        let extra = try! #require(fixture.store.addAccount(for: .codex))

        let feedback = AccountsSettingsInteractions.makeMain(extra, in: fixture.store)

        #expect(feedback?.accountKey == extra.key)
        #expect(feedback?.announcement == "\(extra.label) is now Main")
        #expect(fixture.store.primaryAccount(for: .codex)?.key == extra.key)
    }

    @Test func capabilityRecoveryTargetsPromotedPrimary() {
        let fixture = makeFixture()
        let extra = try! #require(fixture.store.addAccount(for: .claude))
        _ = AccountsSettingsInteractions.makeMain(extra, in: fixture.store)
        var routed: [AccountKey] = []

        #expect(AccountsSettingsInteractions.performCapabilityRecovery(
            .openClaudeSetup,
            for: .claude,
            in: fixture.store,
            perform: { _, account, _ in routed.append(account.key) }
        ))
        #expect(routed == [extra.key])
    }

    @Test func checkNowForcesClaudeDiscoveryBeforeRefreshingOnlyTheSelectedAccount() async {
        let fixture = makeFixture()
        let locator = RecordingExecutableLocator(location: .confirmedAbsent)
        SetupSessions.configure(store: fixture.store, claudeExecutableLocator: locator)
        let accounts = fixture.store.accounts(for: .claude)
        guard let selected = AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: fixture.store,
            openSetup: { _ in }
        ) else {
            Issue.record("Expected an additional Claude account")
            return
        }
        var refreshed: [AccountKey] = []
        await locator.setLocation(.available(path: "/installed/claude", source: .loginShell))

        SetupSessions.performRecovery(
            .checkNow,
            for: selected,
            onRetry: { refreshed.append(selected.key) }
        )

        while refreshed.isEmpty { await Task.yield() }

        #expect(refreshed == [selected.key])
        #expect(!accounts.contains(where: { refreshed.contains($0.key) }))
        #expect(await locator.forceRefreshes == [true])
    }

    @Test func repeatedCheckNowSharesForcedDiscoveryWithSelectedAccountRefresh() async {
        let defaults = DemoMemoryDefaults()

        let shell = GatedCheckNowShellSearch()
        let locator = CLIExecutableLocator(
            executableName: "claude",
            fallbackPaths: [],
            hintStore: TestCheckNowHintStore(),
            shellSearch: { await shell.search() },
            validate: { _ in .missing }
        )
        let fetches = CheckNowFetchRecorder()
        let account = ProviderAccount.builtIn(for: .claude)
        let store = UsageStore(
            providers: [CheckNowUsageProvider(locator: locator, fetches: fetches)],
            preferences: Preferences(defaults: defaults),
            accounts: [account]
        )
        SetupSessions.configure(store: store, claudeExecutableLocator: locator)

        for _ in 0..<2 {
            SetupSessions.performRecovery(
                .checkNow,
                for: account,
                onRetry: { store.refreshAccountNow(account.key) }
            )
        }
        while await shell.count < 1 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        await shell.release()
        while await fetches.count < 1 { await Task.yield() }
        while store.isRefreshing { await Task.yield() }

        #expect(await fetches.count == 1)
        #expect(await shell.count == 1)
    }

    @Test func providerCapabilityRecoveryTargetsPrimaryAndRefreshesEveryProviderAccount() {
        let fixture = makeFixture()
        let extra = AccountsSettingsInteractions.addAccount(
            for: .claude,
            to: fixture.store,
            openSetup: { _ in }
        )
        var performedFor: [AccountKey] = []
        var refreshed: [AccountKey] = []

        let routed = AccountsSettingsInteractions.performCapabilityRecovery(
            .checkNow,
            for: .claude,
            in: fixture.store,
            perform: { action, account, retry in
                #expect(SetupSessions.recoveryRoute(for: action) == .checkNow)
                performedFor.append(account.key)
                retry()
            },
            refresh: { refreshed.append($0) }
        )

        let primary = AccountKey(providerID: .claude, accountID: .primary)
        #expect(routed)
        #expect(performedFor == [primary])
        #expect(refreshed == fixture.store.accounts(for: .claude).map(\.key))
        #expect(refreshed.contains(try! #require(extra?.key)))
        #expect(extra?.key != primary)
    }

    @Test func inconclusiveCapabilityOffersBothProviderScopedSettingsActions() {
        let presentation = capabilityRecoveryPresentation(
            state: .inconclusive(.shellTimeout),
            hasActiveSetupSession: false
        )

        #expect(presentation?.recovery.primaryLabel == "Check Now")
        #expect(presentation?.recovery.primaryAction == .checkNow)
        #expect(presentation?.recovery.secondaryLabel == "Open Guided Setup")
        #expect(presentation?.recovery.secondaryAction == .openClaudeSetup)
    }

    @Test func codexDeviceCodeIsAnAccountScopedSecondarySettingsAction() {
        let account = ProviderAccount(
            id: AccountID("codex-work"),
            providerID: .codex,
            label: "Work",
            isBuiltIn: false
        )
        let actions = AccountsSettingsInteractions.recoveryRowActions(
            snapshot: .stale(for: .codex, reason: .providerSetup(.codexAuthAbsent)),
            account: account
        )

        #expect(actions?.usesSecondLine == true)
        #expect(actions?.secondaryLabel == "Use Device Code")
        #expect(actions?.secondaryAccessibilityLabel == "Use Device Code for Work")
        #expect(actions?.secondaryAction == .connectCodexDeviceCode)
        #expect(actions?.secondaryAction.map(SetupSessions.recoveryRoute(for:)) == .setup(.deviceCode))
    }

    @Test func grokDeviceCodeSettingsActionsLaunchConcurrentAccountBoundSessions() async throws {
        let accountsBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-grok-settings-device-code-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: accountsBase) }
        let accounts = [
            ProviderAccount(id: AccountID("grok-personal"), providerID: .grok, label: "Personal", isBuiltIn: false),
            ProviderAccount(id: AccountID("grok-work"), providerID: .grok, label: "Work", isBuiltIn: false),
        ]
        let harness = GrokDeviceCodeSetupHarness(accounts: accounts, accountsBase: accountsBase)
        let coordinator = harness.makeCoordinator()

        for account in accounts {
            let actions = AccountsSettingsInteractions.recoveryRowActions(
                snapshot: .stale(for: .grok, reason: .providerSetup(.grokAuthAbsent)),
                account: account
            )
            #expect(actions?.primaryLabel == ProviderSignInCopy.button)
            #expect(actions?.secondaryLabel == "Use Device Code")
            #expect(actions?.secondaryAccessibilityLabel == "Use Device Code for \(account.label)")
            #expect(actions?.secondaryAction == .connectGrokDeviceCode)
            guard let action = actions?.secondaryAction,
                  case .setup(let mode) = SetupSessions.recoveryRoute(for: action)
            else {
                Issue.record("Expected the Grok settings secondary action to route to setup")
                continue
            }
            coordinator.begin(for: account, mode: mode)
        }

        await settleTasks()

        #expect(harness.bindings.count == 2)
        #expect(accounts.allSatisfy { coordinator.state(for: $0.key) == .waiting(attempt: 0) })
        #expect(accounts.allSatisfy { coordinator.sessionMode(for: $0.key) == .deviceCode })
        let first = try #require(harness.bindings[accounts[0].key])
        let second = try #require(harness.bindings[accounts[1].key])
        #expect(first.home != second.home)
        #expect(first.script.contains("export GROK_HOME='\(first.home.path)'"))
        #expect(second.script.contains("export GROK_HOME='\(second.home.path)'"))
        #expect(!first.script.contains(second.home.path))
        #expect(!second.script.contains(first.home.path))
    }

    /// R14/KTD13 (2026-09-19 sign-in plan): Show Terminal activates the app recorded for the
    /// open handoff exactly once. It is an activation, not another entry point into setup, so
    /// nothing may be staged, begun, or re-stated by it.
    @Test func showTerminalActivatesTheRecordedHandlerOnceAndStartsNoHandoff() {
        let fixture = makeFixture()
        let account = ProviderAccount.builtIn(for: .claude)
        let environment = configureIsolatedSetupSessions(store: fixture.store)
        defer { environment.cleanup() }
        let recorder = ActivationRecorder(isRunning: true)
        let restore = SetupSessions.activateApplication
        defer {
            SetupSessions.activateApplication = restore
            SetupSessions.noteHandoffTerminalApp(nil, for: account.key)
        }
        SetupSessions.activateApplication = { recorder.activate($0) }
        SetupSessions.noteHandoffTerminalApp("com.apple.Terminal", for: account.key)

        #expect(SetupSessions.showTerminal(for: account))

        #expect(recorder.activated == ["com.apple.Terminal"])
        #expect(SetupSessions.state(for: account) == .idle)
        #expect(!SetupSessions.hasActiveHandoff(for: account))
        #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
    }

    /// R14/KTD13: with nothing recorded, or with the recorded handler no longer running, the
    /// button is silent — it reports that it activated nothing and leaves the session alone.
    @Test func showTerminalIsASilentNoOpWithoutARunningRecordedHandler() {
        let fixture = makeFixture()
        let account = ProviderAccount.builtIn(for: .claude)
        let environment = configureIsolatedSetupSessions(store: fixture.store)
        defer { environment.cleanup() }
        let recorder = ActivationRecorder(isRunning: false)
        let restore = SetupSessions.activateApplication
        defer {
            SetupSessions.activateApplication = restore
            SetupSessions.noteHandoffTerminalApp(nil, for: account.key)
        }
        SetupSessions.activateApplication = { recorder.activate($0) }
        SetupSessions.noteHandoffTerminalApp(nil, for: account.key)

        // No handler known: the AppKit seam is never reached.
        #expect(!SetupSessions.showTerminal(for: account))
        #expect(recorder.activated.isEmpty)

        // Handler known but no instance of it is running.
        SetupSessions.noteHandoffTerminalApp("com.apple.Terminal", for: account.key)
        #expect(!SetupSessions.showTerminal(for: account))

        #expect(recorder.activated == ["com.apple.Terminal"])
        #expect(SetupSessions.state(for: account) == .idle)
        #expect(!SetupSessions.hasActiveHandoff(for: account))
        #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
    }

    /// R14/KTD13: the handler is saved per handoff when it opens, so changing the default
    /// `.command` app mid-handoff still fronts the app that actually holds the older one. The
    /// later handoff's identifier stands in for the changed default; neither is a real
    /// LaunchServices lookup, which is the point — Show Terminal never repeats one.
    @Test func showTerminalActivatesTheSavedAppAfterTheDefaultHandlerChanges() throws {
        let fixture = makeFixture()
        let opened = ProviderAccount.builtIn(for: .claude)
        let environment = configureIsolatedSetupSessions(store: fixture.store)
        defer { environment.cleanup() }
        let later = try #require(fixture.store.addAccount(for: .claude))
        let recorder = ActivationRecorder(isRunning: true)
        let restore = SetupSessions.activateApplication
        defer {
            SetupSessions.activateApplication = restore
            SetupSessions.noteHandoffTerminalApp(nil, for: opened.key)
            SetupSessions.noteHandoffTerminalApp(nil, for: later.key)
        }
        SetupSessions.activateApplication = { recorder.activate($0) }
        SetupSessions.noteHandoffTerminalApp("org.pacemark.tests.OpeningTerminal", for: opened.key)
        SetupSessions.noteHandoffTerminalApp("org.pacemark.tests.NewDefaultTerminal", for: later.key)

        #expect(SetupSessions.showTerminal(for: opened))

        #expect(recorder.activated == ["org.pacemark.tests.OpeningTerminal"])
        #expect(SetupSessions.handoffTerminalApp(for: opened.key) == "org.pacemark.tests.OpeningTerminal")
    }

    @Test func oneActionRecoveryStaysSingleLine() {
        let account = ProviderAccount.builtIn(for: .codex)
        let actions = AccountsSettingsInteractions.recoveryRowActions(
            snapshot: .stale(for: .codex, reason: .providerSetup(.codexCredentialIO)),
            account: account
        )

        #expect(actions?.usesSecondLine == false)
        #expect(actions?.primaryLabel == "Check Now")
        #expect(actions?.secondaryAction == nil)
    }

    @Test func catalogExplainsBlockedSignInAndCanContinueOrCancel() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let local = try #require(store.availableCodexLogins().first { $0.label == "Local" })
        let active = ProviderAccount.builtIn(for: .codex).key
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.stagingFailed) },
            accountExists: { $0 == active || $0 == local.key },
            requestRefresh: { _ in }
        )

        SetupSessions.withCoordinator(coordinator) {
            coordinator.restoreActiveHandoff(active)
            SetupSessions.openSetup(for: local, onRetry: {})
            #expect(codexCatalogStatus(for: local) == "Another Codex sign-in is open")
            #expect(!coordinator.acceptsNewStart(for: local.key, purpose: .setup))

            SetupSessions.cancel(for: local)
            #expect(codexCatalogStatus(for: local) == "Not tracked")
            SetupSessions.openSetup(for: local, onRetry: {})
            coordinator.handoffDidEnd(active)
            SetupSessions.continueSetup(for: local)
            #expect(coordinator.state(for: local.key) == .preparing)
            #expect(codexCatalogStatus(for: local) == "Waiting for sign-in…")
            coordinator.forceCancel(local.key)
            coordinator.forceCancel(active)
        }
    }

    private func makeFixture(
        storage: InteractionStorage = InteractionStorage()
    ) -> InteractionFixture {
        let defaults = DemoMemoryDefaults()

        let registry = AccountRegistry(defaults: defaults)
        let store = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot),
            ],
            preferences: Preferences(defaults: defaults),
            accountRegistry: registry,
            accountStorage: storage,
            providerFactory: { account in
                DemoUsageProvider(
                    id: account.providerID,
                    displayName: account.providerID == .claude ? "Claude" : "Codex",
                    snapshot: .pending(for: account.providerID),
                    accountID: account.id
                )
            }
        )
        return InteractionFixture(store: store)
    }

    private func settleTasks() async {
        for _ in 0..<20 { await Task.yield() }
    }

    /// Configure the shared session routing against a throwaway Claude workspace, so a test
    /// that only needs a live coordinator never reads or writes the real support directory.
    private func configureIsolatedSetupSessions(store: UsageStore) -> IsolatedSetupEnvironment {
        let supportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-setup-environment-\(UUID().uuidString)", isDirectory: true)
        SetupSessions.configure(
            store: store,
            claudeExecutableLocator: FixedExecutableLocator(path: "/usr/bin/true"),
            builtInClaudeWorkspace: supportRoot.appendingPathComponent("ClaudeProbe", isDirectory: true)
        )
        return IsolatedSetupEnvironment(supportRoot: supportRoot)
    }
}

private struct IsolatedSetupEnvironment {
    let supportRoot: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: supportRoot)
    }
}

/// U5: records which client and home staging asked for a version, without running one.
private actor VersionReadRecorder {
    private(set) var calls: [String] = []

    func record(_ path: String, _ home: OpenCodeAccountHome) {
        switch home {
        case .builtIn: calls.append("\(path) builtIn")
        case .isolated(let root): calls.append("\(path) \(root)")
        }
    }
}

/// Stands in for the one AppKit call Show Terminal makes, recording every identifier it was
/// asked to front and reporting whether an instance of it was running.
@MainActor
private final class ActivationRecorder {
    private let isRunning: Bool
    private(set) var activated: [String] = []

    init(isRunning: Bool) { self.isRunning = isRunning }

    func activate(_ bundleIdentifier: String) -> Bool {
        activated.append(bundleIdentifier)
        return isRunning
    }
}

/// Shared by `ClaudeExecutableDiscoveryInteractionTests`, so file-internal rather than private.
struct FixedExecutableLocator: CLIExecutableLocating {
    let location: CLIExecutableLocation

    init(path: String) {
        self.location = .available(path: path, source: .memoryHint)
    }

    init(location: CLIExecutableLocation) {
        self.location = location
    }

    func locate(forceRefresh: Bool) async -> CLIExecutableLocation {
        location
    }

    func invalidate(path: String, reason: CLIExecutableInvalidationReason) async {}
}

private actor RecordingExecutableLocator: CLIExecutableLocating {
    private var location: CLIExecutableLocation
    private(set) var forceRefreshes: [Bool] = []

    init(location: CLIExecutableLocation) { self.location = location }

    func locate(forceRefresh: Bool) async -> CLIExecutableLocation {
        forceRefreshes.append(forceRefresh)
        return location
    }

    func invalidate(path: String, reason: CLIExecutableInvalidationReason) async {}

    func setLocation(_ location: CLIExecutableLocation) {
        self.location = location
    }
}

private struct CheckNowUsageProvider: UsageProvider {
    let id = ProviderID.claude
    let displayName = "Claude"
    let locator: any CLIExecutableLocating
    let fetches: CheckNowFetchRecorder

    func fetchSnapshot() async -> UsageSnapshot {
        await fetches.record()
        _ = await locator.locate()
        return .stale(for: .claude, reason: .providerSetup(.claudeLoginRequired))
    }
}

/// Counts fetches per account, so an interaction can be held to the exact set of
/// accounts it should have refreshed. Shared across provider instances because the
/// factory rebuilds one on every attach.
private actor AccountFetchRecorder {
    private var counts: [AccountKey: Int] = [:]

    func record(_ key: AccountKey) { counts[key, default: 0] += 1 }
    func count(for key: AccountKey) -> Int { counts[key] ?? 0 }
    func reset() { counts.removeAll() }
}

private struct CountingAccountProvider: UsageProvider {
    let id: ProviderID
    let accountID: AccountID
    let fetches: AccountFetchRecorder
    var displayName: String { id == .claude ? "Claude" : "Codex" }

    func fetchSnapshot() async -> UsageSnapshot {
        await fetches.record(AccountKey(providerID: id, accountID: accountID))
        return .stale(for: id, reason: .notLoggedIn("Not signed in"))
    }
}

private actor CheckNowFetchRecorder {
    private(set) var count = 0

    func record() { count += 1 }
}

private actor GatedCheckNowShellSearch {
    private(set) var count = 0
    private var isReleased = false
    private var continuations: [CheckedContinuation<CLIExecutableShellResult, Never>] = []

    func search() async -> CLIExecutableShellResult {
        count += 1
        if isReleased { return .completed(candidates: []) }
        return await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        isReleased = true
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume(returning: .completed(candidates: []))
        }
    }
}

private final class TestCheckNowHintStore: CLIExecutableHintStoring, @unchecked Sendable {
    func hint(for executableName: String) -> String? { nil }
    func setHint(_ path: String?, for executableName: String) {}
}

@MainActor
private struct InteractionFixture {
    let store: UsageStore

}

private final class InteractionStorage: AccountStorageManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var removals: [Result<Void, AccountStorageFailure>]
    private var _removedKeys: [AccountKey] = []
    private let setupHandoffActive: Bool

    init(
        removals: [Result<Void, AccountStorageFailure>] = [],
        setupHandoffActive: Bool = false
    ) {
        self.removals = removals
        self.setupHandoffActive = setupHandoffActive
    }

    var removedKeys: [AccountKey] { lock.withLock { _removedKeys } }

    func ensureDirectories(for account: PacemarkOwnedHome) -> Result<Void, AccountStorageFailure> {
        .success(())
    }

    func setupHandoffIsActive(for account: SetupCapableAccount) async -> Bool { setupHandoffActive }

    func removeDirectories(for account: PacemarkOwnedHome) async -> Result<Void, AccountStorageFailure> {
        lock.withLock {
            _removedKeys.append(account.account.key)
            return removals.isEmpty ? .success(()) : removals.removeFirst()
        }
    }
}

@MainActor
private final class AppSetupHarness {
    let store: UsageStore
    var preparedKeys: [AccountKey] = []
    var openedKeys: [AccountKey] = []
    var refreshedKeys: [AccountKey] = []

    init(store: UsageStore) {
        self.store = store
    }

    func makeCoordinator() -> SetupSessionCoordinator {
        SetupSessionCoordinator(
            retryDelays: [.seconds(60)],
            prepare: { [weak self] account, mode in
                self?.preparedKeys.append(account.key)
                await Task.yield()
                return .success(PreparedSetupHandoff(accountKey: account.key, mode: mode))
            },
            open: { [weak self] handoff in
                self?.openedKeys.append(handoff.accountKey)
                return .success(())
            },
            accountExists: { [weak self] key in
                self?.store.accounts(for: key.providerID).contains(where: { $0.key == key }) == true
            },
            requestRefresh: { [weak self] key in
                self?.refreshedKeys.append(key)
            }
        )
    }
}

@MainActor
private final class GrokDeviceCodeSetupHarness {
    struct Binding {
        let home: URL
        let script: String
    }

    let accounts: [ProviderAccount]
    let accountsBase: URL
    var bindings: [AccountKey: Binding] = [:]

    init(accounts: [ProviderAccount], accountsBase: URL) {
        self.accounts = accounts
        self.accountsBase = accountsBase
    }

    func makeCoordinator() -> SetupSessionCoordinator {
        SetupSessionCoordinator(
            retryDelays: [.seconds(60)],
            prepare: { [weak self] account, mode in
                guard let self else { return .failure(.stagingFailed) }
                do {
                    guard let home = ProviderAccountConfiguration.make(
                        for: account,
                        accountsBase: self.accountsBase
                    ).grokHomeDirectory else { return .failure(.stagingFailed) }
                    try FileManager.default.createDirectory(
                        at: home,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                    let script = GrokCLI.loginScript(
                        executablePath: "/opt/homebrew/bin/grok",
                        grokHome: home.path,
                        mode: mode
                    )
                    self.bindings[account.key] = Binding(home: home, script: script)
                    await Task.yield()
                    return .success(PreparedSetupHandoff(accountKey: account.key, mode: mode))
                } catch {
                    return .failure(.stagingFailed)
                }
            },
            open: { _ in .success(()) },
            accountExists: { [accounts] key in accounts.contains(where: { $0.key == key }) },
            requestRefresh: { _ in }
        )
    }
}

/// Pins the P1 "grey dashed circle" regression: every registered subscription provider
/// must resolve a real brand mark + accent + non-fallback symbol through `ProviderStyle`,
/// in both color schemes, rather than hitting the `default:` identity arm.
@Suite(.sharedAppState) struct ProviderStyleIdentityTests {
    @Test func everyRegisteredProviderHasABrandIdentity() {
        for id in [ProviderID.claude, .codex, .grok, .cursor, .copilot, .opencode, .antigravity] {
            #expect(ProviderStyle.svgResourceName(for: id, scheme: .light) != nil, "\(id.raw) light mark")
            #expect(ProviderStyle.svgResourceName(for: id, scheme: .dark) != nil, "\(id.raw) dark mark")
            #expect(ProviderStyle.accent(for: id) != Color.secondary, "\(id.raw) accent")
            #expect(ProviderStyle.symbol(for: id) != "circle.dashed", "\(id.raw) symbol")
        }
    }

    @Test func googleAIKeepsItsColourMarkInBothSchemes() {
        #expect(ProviderStyle.svgResourceName(for: .antigravity, scheme: .light) == "gemini-color")
        #expect(ProviderStyle.svgResourceName(for: .antigravity, scheme: .dark) == "gemini-color")
        #expect(ProviderStyle.svgResourceName(for: ProviderID.antigravity.subscriptionGlyph, scheme: .dark) == "gemini-color")
    }

    @Test func monochromeProvidersSelectSchemeSpecificMarks() {
        #expect(ProviderStyle.svgResourceName(for: .grok, scheme: .light) == "grok-light")
        #expect(ProviderStyle.svgResourceName(for: .grok, scheme: .dark) == "grok-dark")
        #expect(ProviderStyle.svgResourceName(for: .cursor, scheme: .light) == "grok-light")
        #expect(ProviderStyle.svgResourceName(for: .cursor, scheme: .dark) == "grok-dark")
        #expect(ProviderStyle.svgResourceName(for: .copilot, scheme: .light) == "copilot-light")
        #expect(ProviderStyle.svgResourceName(for: .copilot, scheme: .dark) == "copilot-dark")
        #expect(ProviderStyle.svgResourceName(for: .opencode, scheme: .light) == "opencode-light")
        #expect(ProviderStyle.svgResourceName(for: .opencode, scheme: .dark) == "opencode-dark")
    }

}

@Suite(.sharedAppState) struct ProviderCardCapabilityTests {
    @MainActor @Test func ordinaryWaitingHandoffExposesStopActionOnSettingsAndPopover() async {
        let account = ProviderAccount.builtIn(for: .claude)
        let coordinator = SetupSessionCoordinator(
            retryDelays: [.seconds(60)],
            prepare: { account, mode in
                .success(PreparedSetupHandoff(accountKey: account.key, mode: mode))
            },
            open: { _ in .success(()) },
            accountExists: { $0 == account.key },
            requestRefresh: { _ in }
        )

        coordinator.beginReset(for: account)
        for _ in 0..<20 { await Task.yield() }

        #expect(coordinator.state(for: account.key) == .waiting(attempt: 0))
        let hasActiveHandoff: @MainActor (ProviderAccount) -> Bool = {
            coordinator.hasActiveHandoff(for: $0.key)
        }
        #expect(settingsStopWaitingAccount(
            account,
            removalState: nil,
            setupState: coordinator.state(for: account.key),
            hasActiveHandoff: hasActiveHandoff
        ) == account)

        // A built-in reset can retain live usage while Terminal is still open. The
        // popover action therefore keys off handoff ownership, not snapshot freshness.
        let liveSnapshot = UsageSnapshot(
            providerID: .claude,
            windows: [],
            planLabel: nil,
            capturedAt: Date(),
            freshness: .live
        )
        #expect(providerCardStopWaitingAccount(
            entries: [ProviderAccountEntry(account: account, snapshot: liveSnapshot)],
            offersStopWaiting: {
                setupSessionOffersStopWaiting(
                    state: coordinator.state(for: $0.key),
                    hasActiveHandoff: hasActiveHandoff($0)
                )
            }
        ) == account)
    }

    @MainActor @Test func providerBlockedRowDoesNotOwnStopWaitingAction() async {
        let active = ProviderAccount.builtIn(for: .codex)
        let blocked = ProviderAccount(
            id: AccountID("codex-extra"),
            providerID: .codex,
            label: "Work",
            isBuiltIn: false
        )
        let coordinator = SetupSessionCoordinator(
            retryDelays: [.seconds(60)],
            prepare: { account, mode in
                .success(PreparedSetupHandoff(accountKey: account.key, mode: mode))
            },
            open: { _ in .success(()) },
            accountExists: { $0 == active.key || $0 == blocked.key },
            requestRefresh: { _ in }
        )

        coordinator.begin(for: active)
        for _ in 0..<20 { await Task.yield() }
        coordinator.begin(for: blocked)

        guard case .blockedByProviderLogin = coordinator.state(for: blocked.key) else {
            Issue.record("Expected the second Codex account to be provider-blocked")
            return
        }
        #expect(settingsStopWaitingAccount(
            blocked,
            removalState: nil,
            setupState: coordinator.state(for: blocked.key),
            hasActiveHandoff: { coordinator.hasActiveHandoff(for: $0.key) }
        ) == nil)
    }

    @MainActor @Test func capabilityRefusalEndsWhenWrapperClosesAndVerificationBegins() async {
        let account = ProviderAccount(
            id: AccountID("claude-extra"),
            providerID: .claude,
            label: "Work",
            isBuiltIn: false
        )
        let entries = [ProviderAccountEntry(account: account, snapshot: .pending(for: .claude))]
        let coordinator = SetupSessionCoordinator(
            retryDelays: [.seconds(60)],
            prepare: { account, mode in
                .success(PreparedSetupHandoff(accountKey: account.key, mode: mode))
            },
            open: { _ in .success(()) },
            accountExists: { $0 == account.key },
            requestRefresh: { _ in }
        )

        coordinator.begin(for: account)
        for _ in 0..<20 { await Task.yield() }

        #expect(coordinator.state(for: account.key) == .waiting(attempt: 0))
        let hasActiveWrapper = providerCardHasActiveSetupSession(
            entries: entries,
            hasActiveHandoff: { coordinator.hasActiveHandoff(for: $0.key) }
        )
        #expect(hasActiveWrapper)

        coordinator.handoffDidEnd(account.key)

        #expect(coordinator.state(for: account.key) == .verifying)
        let hasPostWrapperHandoff = providerCardHasActiveSetupSession(
            entries: entries,
            hasActiveHandoff: { coordinator.hasActiveHandoff(for: $0.key) }
        )
        #expect(!hasPostWrapperHandoff)
    }

    @MainActor @Test func activeSetupSessionKeepsCapabilityRecoveryVisibleWithRefusalState() {
        #expect(capabilityRecoveryPresentation(
            state: .inconclusive(.shellTimeout),
            hasActiveSetupSession: false
        ) != nil)
        let active = capabilityRecoveryPresentation(
            state: .inconclusive(.shellTimeout),
            hasActiveSetupSession: true
        )
        #expect(active != nil)
        #expect(active?.state(for: .checkNow) == .refused("Close setup, then try again"))
        #expect(active?.state(for: .openClaudeSetup) == .refused("Close setup, then try again"))
        #expect(capabilityRecoveryPresentation(
            state: .available,
            hasActiveSetupSession: false
        ) == nil)
    }

    @MainActor @Test func installActionsRemainAvailableWhileSetupIsOpen() {
        let active = capabilityRecoveryPresentation(
            state: .confirmedAbsent,
            hasActiveSetupSession: true
        )

        #expect(active?.state(for: .installClaudeCLI) == .enabled)
        #expect(active?.state(for: .checkNow) == .refused("Close setup, then try again"))
    }
}

@Suite(.sharedAppState) struct OpenHandoffRefusalPresentationTests {
    @MainActor @Test func blockedRowsExposeRefusalCopyWithoutRecoveryActions() {
        let account = ProviderAccount.builtIn(for: .codex)
        let snapshot = UsageSnapshot.stale(
            for: .codex,
            reason: .providerSetup(.codexAuthAbsent)
        )
        let setupState = SetupSessionState.blockedByOpenHandoff
        let recoveryActions = settingsRecoveryActions(
            snapshot: snapshot,
            account: account,
            setupState: setupState
        )
        let status = AccountsSettingsTile.AccountStatus(health: AccountHealth(reading: snapshot.readingHealth, setup: setupState))

        #expect(setupHandoffRefusalMessage(for: setupState) == "Close setup, then try again")
        #expect(recoveryActions == nil)
        #expect(!status.needsRecovery)
        #expect(setupHandoffRefusalMessage(for: .verifying) == nil)
    }

    /// Review #6 (2026-09-19 sign-in plan): a reset blanks the row to `.pending`, and an
    /// exit-signalled handoff runs no check until Terminal closes, so the row would read
    /// "Checking usage…" for the whole browser login.
    @Test func blankedRowWithAnOpenSessionReadsWaitingNotFetching() {
        func status(waiting: Bool) -> AccountsSettingsTile.AccountStatus {
            let setup: SetupSessionState = waiting ? .waiting(attempt: 0) : .idle
            return AccountsSettingsTile.AccountStatus(health: AccountHealth(reading: UsageSnapshot.pending(for: .claude).readingHealth, setup: setup))
        }

        #expect(status(waiting: true).health == .pending(.setup))
        #expect(status(waiting: true).isSetupState)
        #expect(status(waiting: false).health == .pending(.checkingUsage))
    }
}

@Suite(.sharedAppState) struct AccountsCapabilityPresentationTests {
    @MainActor @Test func capabilityFailureDemoDrivesStoreNoticeWithRetainedAndBareRows() async {
        let fixture = DemoFixture.multiFixture(for: .capabilityFailure)
        let defaults = DemoMemoryDefaults()

        let continuityCache = UsageContinuityCache(defaults: defaults)
        for (key, snapshot) in fixture.continuitySnapshots {
            continuityCache.save(snapshot, for: key)
        }
        let store = UsageStore(
            providers: fixture.providers,
            preferences: Preferences(defaults: defaults),
            accounts: fixture.accounts,
            continuityCache: continuityCache
        )

        await store.refreshAll()
        let snapshots = fixture.accounts.map { store.snapshot(for: $0.key) }

        #expect(fixture.accounts.count == 2)
        #expect(store.providerCapabilities[.claude]?.state == .confirmedAbsent)
        #expect(snapshots.contains { !$0.windows.isEmpty })
        #expect(snapshots.contains { $0.windows.isEmpty })
        let notice = capabilityRecoveryPresentation(
            state: store.providerCapabilities[.claude]?.state,
            hasActiveSetupSession: false
        )
        #expect(snapshots.map {
            AccountsSettingsInteractions.capabilityRowPresentation(
                snapshot: $0,
                capability: notice
            )
        }.contains(.retainedUsage))
        #expect(snapshots.map {
            AccountsSettingsInteractions.capabilityRowPresentation(
                snapshot: $0,
                capability: notice
            )
        }.contains(.waitingForClaudeCode))
    }

    @Test func capabilityFailureDerivesBareAndRetainedRowsWithoutMutatingSnapshots() {
        let pending = UsageSnapshot.pending(for: .claude)
        let retained = UsageSnapshot(
            providerID: .claude,
            windows: [UsageWindow(kind: .weekly, utilization: 62, resetsAt: Date(timeIntervalSince1970: 20))],
            planLabel: "Max",
            capturedAt: Date(timeIntervalSince1970: 10),
            freshness: .stale(.transient("will retry"))
        )
        let notice = capabilityRecoveryPresentation(
            state: .confirmedAbsent,
            hasActiveSetupSession: false
        )

        #expect(AccountsSettingsInteractions.capabilityRowPresentation(
            snapshot: pending,
            capability: notice
        ) == .waitingForClaudeCode)
        #expect(AccountsSettingsInteractions.capabilityRowPresentation(
            snapshot: retained,
            capability: notice
        ) == .retainedUsage)
        #expect(retained.windows.first?.utilization == 62)
        #expect(retained.capturedAt == Date(timeIntervalSince1970: 10))
    }

    @Test func nonFailureCapabilityStatesLeaveRowsUnchanged() {
        for state in [
            ProviderCapabilityState.unknown,
            .discovering,
            .available,
        ] {
            #expect(AccountsSettingsInteractions.capabilityRowPresentation(
                snapshot: .pending(for: .claude),
                capability: capabilityRecoveryPresentation(
                    state: state,
                    hasActiveSetupSession: false
                )
            ) == .standard)
        }
    }

    @Test func capabilityAnnouncementFiresOncePerFailureTransition() {
        var dedupe = CapabilityAnnouncementDedupe()

        #expect(dedupe.announcement(
            for: .claude,
            state: .confirmedAbsent
        ) == "Claude Code availability. Pacemark can’t find the Claude Code CLI on this Mac")
        #expect(dedupe.announcement(for: .claude, state: .confirmedAbsent) == nil)
        #expect(dedupe.announcement(for: .claude, state: .available) == nil)
        #expect(dedupe.announcement(
            for: .claude,
            state: .inconclusive(.shellTimeout)
        ) == "Claude Code availability. Couldn’t confirm where Claude Code is, retrying")
        #expect(dedupe.announcement(for: .claude, state: .inconclusive(.shellTimeout)) == nil)
    }
}

/// R13/KTD12 (2026-09-19 sign-in plan): the Settings row's controls while a handoff runs.
@Suite(.sharedAppState) struct SettingsWaitingRowTests {
    private var claudeSnapshot: UsageSnapshot {
        .stale(for: .claude, reason: .providerSetup(.claudeLoginRequired))
    }

    @MainActor @Test func waitingRowsOfferNoFetchRecoveryPair() {
        let account = ProviderAccount.builtIn(for: .claude)
        for state in [SetupSessionState.preparing, .waiting(attempt: 0), .waiting(attempt: 3), .verifying] {
            #expect(settingsRecoveryActions(
                snapshot: claudeSnapshot,
                account: account,
                setupState: state
            ) == nil, "\(state) still offers the outcome's recovery pair")
            #expect(setupRowRecovery(for: state) == .sessionOnly)
        }
    }

    /// KTD12/R6: both session-owned failures swap the row's primary to Try Again — the
    /// timeout to resume its still-open window, the too-old CLI to re-stage a handoff, which
    /// is the only thing that re-reads the installed version. Neither leaves the outcome's
    /// pair behind.
    @MainActor @Test func theTwoSessionOwnedFailuresReplaceTheRecoveryPair() {
        let account = ProviderAccount.builtIn(for: .claude)
        for state in [SetupSessionState.failed(.waitingTimedOut), .failed(.updateRequired)] {
            #expect(settingsRecoveryActions(
                snapshot: claudeSnapshot,
                account: account,
                setupState: state
            ) == nil)
        }
        #expect(setupRowRecovery(for: .failed(.waitingTimedOut)) == .tryAgain)
        #expect(setupRowRecovery(for: .failed(.updateRequired)) == .tryAgain)
        #expect(settingsStopWaitingAccount(
            account,
            removalState: nil,
            setupState: .failed(.waitingTimedOut),
            hasActiveHandoff: { _ in true }
        ) == account)
    }

    /// Every other failed state keeps the actions it returns today.
    @MainActor @Test func everyOtherFailedStateKeepsItsActionsUnchanged() {
        let account = ProviderAccount.builtIn(for: .codex)
        let snapshot = UsageSnapshot.stale(for: .codex, reason: .providerSetup(.codexAuthAbsent))
        for failure in [SetupSessionFailure.retryExhausted, .closedBeforeSignIn,
                        .terminalRejected, .stagingFailed, .executableMissing] {
            let actions = settingsRecoveryActions(
                snapshot: snapshot,
                account: account,
                setupState: .failed(failure)
            )
            #expect(actions?.primaryLabel == ProviderSignInCopy.button, "\(failure)")
            #expect(actions?.secondaryLabel == "Use Device Code", "\(failure)")
            #expect(setupRowRecovery(for: .failed(failure)) == .outcomeRecovery)
        }
        #expect(settingsRecoveryActions(
            snapshot: snapshot,
            account: account,
            setupState: .idle
        )?.primaryLabel == ProviderSignInCopy.button)
    }

    @MainActor @Test func stopWaitingSurvivesTheConfirmingPhase() {
        let account = ProviderAccount.builtIn(for: .claude)
        #expect(settingsStopWaitingAccount(
            account,
            removalState: nil,
            setupState: .verifying,
            hasActiveHandoff: { _ in false }
        ) == account)
        #expect(providerCardStopWaitingAccount(
            entries: [ProviderAccountEntry(account: account, snapshot: claudeSnapshot)],
            offersStopWaiting: {
                setupSessionOffersStopWaiting(state: .verifying, hasActiveHandoff: false)
                    && $0.key == account.key
            }
        ) == account)
    }

    /// Nothing that was not waiting starts offering Stop Waiting.
    @MainActor @Test func settledSessionsStillOfferNoStopWaiting() {
        let account = ProviderAccount.builtIn(for: .claude)
        for state in [SetupSessionState.idle, .connected, .cancelled,
                      .failed(.retryExhausted), .failed(.closedBeforeSignIn)] {
            #expect(settingsStopWaitingAccount(
                account,
                removalState: nil,
                setupState: state,
                hasActiveHandoff: { _ in false }
            ) == nil, "\(state) should not offer Stop Waiting")
        }
    }
}

/// KTD12/R10: Try Again is one handler with two branches, and the announcement it can
/// trigger speaks once per handoff rather than once per press.
@Suite(.sharedAppState) struct SetupSessionTryAgainTests {
    @MainActor @Test func tryAgainFrontsTheTerminalAppAndResumesWhenAHandoffIsOpen() {
        let account = ProviderAccount.builtIn(for: .claude)
        var activated: [String] = []
        let original = SetupSessions.activateApplication
        defer { SetupSessions.activateApplication = original }
        SetupSessions.activateApplication = { identifier in
            activated.append(identifier)
            return true
        }
        SetupSessions.noteHandoffTerminalApp("com.apple.Terminal", for: account.key)
        defer { SetupSessions.noteHandoffTerminalApp(nil, for: account.key) }

        // KTD12: with the window still open Try Again fronts it and resumes; it never
        // stages a second handoff for the same account. The route is passed in because the
        // coordinator that would decide it is process-wide shared state in this target.
        #expect(SetupSessions.tryAgainRoute(hasActiveHandoff: true, purpose: .setup)
            == .showTerminalAndResume)
        SetupSessions.tryAgain(for: account, route: .showTerminalAndResume, onRetry: {})
        #expect(activated == ["com.apple.Terminal"])
    }

    /// R10: with no handoff open Try Again starts a fresh one, of the purpose the session
    /// was already running — an approval restarts as an approval, not as a sign-in.
    @MainActor @Test func tryAgainStartsAFreshHandoffWhenNoneIsOpen() {
        #expect(SetupSessions.tryAgainRoute(hasActiveHandoff: false, purpose: .setup)
            == .startNewHandoff(.setup))
        #expect(SetupSessions.tryAgainRoute(hasActiveHandoff: false, purpose: .trust)
            == .startNewHandoff(.trust))
        #expect(SetupSessions.tryAgainRoute(hasActiveHandoff: false, purpose: nil)
            == .startNewHandoff(.setup))
    }

    /// R14: with no handler recorded nothing is fronted, and no handoff is begun or restaged.
    @MainActor @Test func showTerminalIsSilentWithNoRecordedHandler() {
        let account = ProviderAccount(
            id: AccountID("claude-no-handler"),
            providerID: .claude,
            label: "Work",
            isBuiltIn: false
        )
        let original = SetupSessions.activateApplication
        defer { SetupSessions.activateApplication = original }
        var activations = 0
        SetupSessions.activateApplication = { _ in
            activations += 1
            return true
        }
        #expect(!SetupSessions.showTerminal(for: account))
        #expect(activations == 0)
    }

    /// KTD12: a timeout, Try Again, timeout sequence announces the sentence once. The dedupe
    /// used to clear whenever the state left `.failed`, which Try Again does on every press.
    @MainActor @Test func aTryAgainLoopAnnouncesTheTimeoutOnce() {
        var announcer = SetupFailureAnnouncer()
        let key = AccountKey(providerID: .claude, accountID: .primary)

        let firstTimeout = announcer.shouldAnnounce(.waitingTimedOut, for: key, hasActiveHandoff: true)
        // Try Again returns the session to `.waiting` with the same window still open.
        let duringResume = announcer.shouldAnnounce(nil, for: key, hasActiveHandoff: true)
        let secondTimeout = announcer.shouldAnnounce(.waitingTimedOut, for: key, hasActiveHandoff: true)
        // A genuinely different failure is never silenced.
        let differentFailure = announcer.shouldAnnounce(.closedBeforeSignIn, for: key, hasActiveHandoff: true)
        // Once the handoff ends the claim is released, so a later handoff speaks again.
        let afterHandoffEnded = announcer.shouldAnnounce(nil, for: key, hasActiveHandoff: false)
        let laterHandoff = announcer.shouldAnnounce(.waitingTimedOut, for: key, hasActiveHandoff: true)

        #expect(firstTimeout)
        #expect(!duringResume)
        #expect(!secondTimeout)
        #expect(differentFailure)
        #expect(!afterHandoffEnded)
        #expect(laterHandoff)
    }
}

/// R2B1/R2C6/KTD12: `SetupSessions.failureMessage` lives in the app target, so the copy rules
/// Core enforces on `ProviderSetupOutcome` are asserted for it here.
@Suite(.sharedAppState) struct SetupFailureCopyTests {
    private let accounts: [ProviderAccount] = [
        .builtIn(for: .claude), .builtIn(for: .codex), .builtIn(for: .grok), .builtIn(for: .cursor),
    ]
    private let failures: [SetupSessionFailure] = [
        .executableMissing, .updateRequired, .stagingFailed, .terminalRejected,
        .pasteboardFailed, .retryExhausted, .waitingTimedOut, .closedBeforeSignIn,
        .provider(.claudeLoginRequired), .providerCapability(.confirmedAbsent),
        .providerCapability(.inconclusive(.shellTimeout)),
    ]

    @MainActor private var allStrings: [String] {
        var strings: [String] = []
        for account in accounts {
            for failure in failures {
                for purpose in [SetupHandoffPurpose.setup, .reset, .trust, .approval] {
                    for reason in ClaudeInteractiveLaunchReason.allCases.map(Optional.some) + [nil] {
                        strings.append(SetupSessions.failureMessage(
                            for: failure,
                            account: account,
                            purpose: purpose,
                            interactiveReason: reason
                        ))
                    }
                }
                if let detail = SetupSessions.failureDetail(for: failure) {
                    strings.append(detail)
                }
            }
        }
        return strings
    }

    @MainActor @Test func everyFailureSentenceUsesCurlyApostrophesAndNonBreakingDashes() {
        for text in allStrings {
            #expect(!text.isEmpty)
            #expect(!text.contains("'"), "\(text) carries a straight apostrophe")
            let characters = Array(text)
            for (index, character) in characters.enumerated() where character == "\u{2014}" {
                #expect(index > 0 && characters[index - 1] == "\u{00A0}",
                        "\(text) has a breaking space before its em dash")
                #expect(index + 1 < characters.count && characters[index + 1] == "\u{00A0}",
                        "\(text) has a breaking space after its em dash")
            }
        }
    }

    /// R2C6: "connect" is not a word for signing in. PA11: "Check Again" and "Refresh" are
    /// not words for a forced poll.
    @MainActor @Test func noFailureSentenceUsesARetiredSynonym() {
        for text in allStrings {
            #expect(!text.localizedCaseInsensitiveContains("connect"),
                    "\(text) still names signing in \"connect\"")
            #expect(!text.localizedCaseInsensitiveContains("Check Again"))
            #expect(!text.localizedCaseInsensitiveContains("Refresh"))
        }
    }

    /// KTD12: the timeout state offers Try Again and Stop Waiting only, so its sentence must
    /// not point at a button that is not there. `.retryExhausted` keeps its Check Now,
    /// because the providers that still reach it keep that chip.
    @MainActor @Test func theTimeoutSentenceNamesNoButtonAbsentFromItsState() {
        let account = ProviderAccount.builtIn(for: .claude)
        let present = Set(claudeWaitingCardActions(
            state: .failed(.waitingTimedOut),
            hasActiveHandoff: true
        ).map(\.label) + ["Stop Waiting"])
        let absent = ["Check Now", "Sign In", "Sign In Again", "Show Terminal",
                      "Continue Setup", "Open Claude Workspace"]
        for (purpose, reason) in [(SetupHandoffPurpose.setup, ClaudeInteractiveLaunchReason?.none),
                                  (.reset, nil), (.trust, nil), (.trust, .startupQuestion)] {
            let message = SetupSessions.failureMessage(
                for: .waitingTimedOut,
                account: account,
                purpose: purpose,
                interactiveReason: reason
            )
            let detail = SetupSessions.failureDetail(for: .waitingTimedOut) ?? ""
            for label in absent {
                #expect(!message.localizedCaseInsensitiveContains(label),
                        "the timeout sentence names \(label), which is not in its state")
                #expect(!detail.localizedCaseInsensitiveContains(label))
            }
            // The sentence states the cause; the detail may point only at what is on screen.
            #expect(!message.localizedCaseInsensitiveContains("try again"))
            #expect(present.contains("Try Again"))
        }
        #expect(SetupSessions.failureMessage(
            for: .retryExhausted,
            account: .builtIn(for: .codex),
            purpose: .setup
        ).contains("Check Now"))
    }

    /// KTD12: only the timeout carries a second line, and only because its window is still
    /// open — the fact a one-line sentence cannot hold.
    @MainActor @Test func onlyTheTimeoutCarriesASecondLine() {
        for failure in failures where failure != .waitingTimedOut {
            #expect(SetupSessions.failureDetail(for: failure) == nil, "\(failure)")
        }
        #expect(SetupSessions.failureDetail(for: .waitingTimedOut)
            == "Terminal is still open. Finish there, or try again to keep waiting.")
    }
}

// MARK: - Remembered rows (default-login plan U7, KTD8)

/// Returns whatever reading the test set; never touches a CLI.
private final class RememberedRowTestProvider: UsageProvider, @unchecked Sendable {
    let id: ProviderID = .codex
    let displayName = "Codex"
    private let lock = NSLock()
    private var snapshot: UsageSnapshot = .pending(for: .codex)

    func set(_ snapshot: UsageSnapshot) { lock.withLock { self.snapshot = snapshot } }
    func fetchSnapshot() async -> UsageSnapshot { lock.withLock { snapshot } }
}

/// Counts the phone captures the store submits (U8: a rename must reach the phone path).
/// A Codex built-in whose default login moved from one account to another, so the store
/// keeps the first as a remembered row. Real registry and record store on a throwaway suite.
@MainActor
private struct RememberedRowFixture {
    static let first = "aaaaaaaa-0000-4000-8000-000000000001"
    static let second = "bbbbbbbb-0000-4000-8000-000000000002"

    let defaults: UserDefaults
    let registry: AccountRegistry
    let provider = RememberedRowTestProvider()
    let store: UsageStore

    init() {
        let defaults = DemoMemoryDefaults()

        self.defaults = defaults
        registry = AccountRegistry(defaults: defaults)
        let provider = self.provider
        store = UsageStore(
            providers: [provider],
            preferences: Preferences(defaults: defaults),
            accountRegistry: registry,
            accountStorage: DemoAccountStorage(),
            providerFactory: { _ in provider },
            defaultLoginRecords: DefaultLoginRecordStore(defaults: defaults)
        )
    }

    func reading(_ account: String, used: Double) -> UsageSnapshot {
        UsageSnapshot(
            providerID: .codex,
            windows: [UsageWindow(kind: .weekly, utilization: used, resetsAt: Date().addingTimeInterval(5 * 86_400))],
            planLabel: "plus", accountEmail: "\(account)@example.com",
            capturedAt: Date(), freshness: .live,
            identity: .known(AccountIdentity.codex(accountID: account)!)
        )
    }

    func read(_ account: String, used: Double = 10) async {
        provider.set(reading(account, used: used))
        await store.refreshAll()
    }

    /// Reads the first account, renames the row "Work", then moves the login on.
    func switchAway() async -> DisplayAccount {
        await read(Self.first, used: 90)
        store.renameAccount(AccountKey(providerID: .codex, accountID: .primary), to: "Work")
        await read(Self.second, used: 3)
        return store.displayAccounts(for: .codex).first { $0.isRemembered }!
    }
}

@MainActor
@Suite(.sharedAppState, .serialized)
struct RememberedRowInteractionTests {
    private let builtInKey = AccountKey(providerID: .codex, accountID: .primary)

    @Test func makeMainSignOutAndSetupAreNotOfferedForARememberedRow() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()
        let main = fixture.store.displayAccounts(for: .codex)[0]

        #expect(AccountsSettingsInteractions.promotionState(for: row, in: fixture.store) == .unavailable)
        #expect(AccountsSettingsInteractions.promotionState(for: main, in: fixture.store) == .primary)
        #expect(AccountsSettingsInteractions.builtInRowActions(for: row.account, in: fixture.store) == .unavailable)
        #expect(AccountsSettingsInteractions.resetBuiltIn(row.account, in: fixture.store, beginReset: { _ in
            Issue.record("A remembered row must not start a reset")
        }) == false)
        #expect(AccountsSettingsInteractions.recoveryRowActions(
            snapshot: fixture.store.snapshot(for: row.key), account: row.account
        ) == nil)
        #expect(AccountsSettingsInteractions.makeMain(row.account, in: fixture.store) == nil)
        #expect(fixture.store.displayPrimaryKey(for: .codex) == builtInKey)
    }

    @Test func renamingARememberedRowInSettingsWritesTheRecordStoreNotTheRegistry() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()
        let registryBefore = fixture.defaults.data(forKey: "providerAccounts.v1")

        let pending = AccountsSettingsInteractions.pendingLabelCommits(
            drafts: [row.key: "Esper Labs"], rows: fixture.store.displayAccounts(for: .codex), in: fixture.store
        )
        #expect(pending.map(\.key) == [row.key])
        #expect(AccountsSettingsInteractions.commitLabel("  Esper Labs ", for: row, in: fixture.store))

        #expect(fixture.defaults.data(forKey: "providerAccounts.v1") == registryBefore)
        #expect(fixture.store.accounts(for: .codex).map(\.label) == ["Main"])
        #expect(fixture.store.displayAccounts(for: .codex).map(\.label) == ["Main", "Esper Labs"])
        // An unchanged draft commits nothing.
        let renamed = fixture.store.displayAccounts(for: .codex)[1]
        #expect(AccountsSettingsInteractions.commitLabel("Esper Labs", for: renamed, in: fixture.store) == false)
    }

    @Test func removingARememberedRowInSettingsHidesItWithoutATombstone() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()

        #expect(await AccountsSettingsInteractions.removeAccount(row, from: fixture.store) == .removed)

        #expect(fixture.store.displayAccounts(for: .codex).map(\.key) == [builtInKey])
        #expect(fixture.store.isBuiltInTrackingStopped(for: .codex) == false)
        #expect(fixture.store.accounts(for: .codex).map(\.key) == [builtInKey])
        #expect(fixture.store.rememberedAccounts(for: .codex, includingHidden: true).map(\.isHidden) == [true])
    }

    /// Stop-tracking the built-in needs an engine extra; a remembered row is not one.
    @Test func stopTrackingIsNotOfferedWhenOnlyARememberedRowSitsBesideTheBuiltIn() async {
        let fixture = RememberedRowFixture()
        _ = await fixture.switchAway()
        let main = fixture.store.displayAccounts(for: .codex)[0]
        #expect(AccountsSettingsInteractions.builtInRowActions(for: main.account, in: fixture.store) == .resetOnly)
    }

    /// The popover's card rows follow the engine rows, and the row's appearance is one
    /// account-set change for the column plan; a steady reading after it is none.
    @Test func aRememberedRowJoinsThePopoverCardAndReplansOnce() async {
        let fixture = RememberedRowFixture()
        await fixture.read(RememberedRowFixture.first, used: 90)
        let slots = {
            ProviderCardView.columnSlots(
                providerID: .codex,
                entries: PopoverView.accountEntries(for: .codex, in: fixture.store),
                capabilityStatus: nil
            )
        }
        let before = slots()
        #expect(before.count == 1)

        await fixture.read(RememberedRowFixture.second, used: 3)
        let entries = PopoverView.accountEntries(for: .codex, in: fixture.store)
        #expect(entries.map(\.kind) == [.engine, .remembered])
        #expect(entries.map(\.account.key)[0] == builtInKey)
        #expect(entries[1].snapshot.freshness != .live)
        let after = slots()
        #expect(after != before)
        #expect(after.map(\.id) == entries.map(\.account.key.description))

        await fixture.read(RememberedRowFixture.second, used: 4)
        #expect(slots() == after)
    }

    /// AE5: with no remembered row the popover's entries are the engine list exactly.
    @Test func withoutARememberedRowThePopoverEntriesAreTheEngineRows() async {
        let fixture = RememberedRowFixture()
        await fixture.read(RememberedRowFixture.first)
        await fixture.read(RememberedRowFixture.first, used: 20)
        let entries = PopoverView.accountEntries(for: .codex, in: fixture.store)
        #expect(entries.map(\.account) == fixture.store.accounts(for: .codex))
        #expect(entries.allSatisfy { !$0.isRemembered })
    }

    // MARK: U8

    /// Rename reaches every place the row's name shows: the popover's entry, the footer
    /// receipt, and the phone path (a fresh capture is submitted; whether the phone lists
    /// remembered rows is U9's, KTD14).
    @Test func renamingARememberedRowUpdatesThePopoverTheReceipt() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()

        #expect(AccountsSettingsInteractions.commitLabel("Esper Labs", for: row, in: fixture.store))

        let entries = PopoverView.accountEntries(for: .codex, in: fixture.store)
        #expect(entries.first { $0.account.key == row.key }?.account.label == "Esper Labs")
        #expect(fixture.store.desktopAccountName(for: entries[1].account) == "Esper Labs")
        #expect(fixture.store.refreshReceiptTitle(for: row.key).hasSuffix("Esper Labs"))
    }

    /// R11: Remove only hides it. The dialog says so in plain words, its button is not
    /// destructive, and the row leaves every display list with no registry tombstone.
    @Test func removingARememberedRowSaysItStaysHiddenAndDeletesNothing() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()
        let registryBefore = fixture.defaults.data(forKey: "providerAccounts.v1")

        #expect(AccountsSettingsInteractions.removalDialogTitle(for: row) == "Remove this account?")
        let message = AccountsSettingsInteractions.removalDialogMessage(for: row)
        #expect(message == "It stays hidden until your CLI is signed in to this account again. Nothing is deleted.")
        #expect(AccountsSettingsInteractions.removalIsDestructive(for: row) == false)

        #expect(await AccountsSettingsInteractions.removeAccount(row, from: fixture.store) == .removed)
        #expect(!fixture.store.displayAccounts(for: .codex).contains { $0.key == row.key })
        #expect(PopoverView.accountEntries(for: .codex, in: fixture.store).allSatisfy { !$0.isRemembered })
        #expect(fixture.store.isBuiltInTrackingStopped(for: .codex) == false)
        #expect(fixture.defaults.data(forKey: "providerAccounts.v1") == registryBefore)
    }

    /// The engine rows' dialogs keep their own words.
    @Test func engineRowRemovalDialogsAreUnchanged() async {
        let fixture = RememberedRowFixture()
        _ = await fixture.switchAway()
        let builtIn = fixture.store.displayAccounts(for: .codex)[0]
        let extra = DisplayAccount(
            account: ProviderAccount(id: AccountID("extra"), providerID: .codex, label: "Extra"), kind: .engine
        )
        #expect(AccountsSettingsInteractions.removalDialogTitle(for: builtIn) == "Stop tracking this account?")
        #expect(AccountsSettingsInteractions.removalDialogMessage(for: builtIn)
            == "Pacemark stops showing it. Your CLI stays signed in. Nothing on this Mac is deleted.")
        #expect(AccountsSettingsInteractions.removalIsDestructive(for: builtIn) == false)
        #expect(AccountsSettingsInteractions.removalDialogTitle(for: extra) == "Sign out and stop tracking this account?")
        #expect(AccountsSettingsInteractions.removalDialogMessage(for: extra)
            == "Its sign-in on this Mac is deleted with it. Your subscription is untouched.")
        #expect(AccountsSettingsInteractions.removalIsDestructive(for: extra))
        #expect(AccountsSettingsInteractions.removalActionTitle(for: extra) == "Sign Out and Stop Tracking")
        #expect(AccountsSettingsInteractions.removalActionTitle(for: builtIn) == "Stop Tracking")
    }

    /// R7: Settings prints the popover's own tag as the row's status line.
    @Test func theSettingsStatusLineSaysWhenTheRowWasLastRead() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()
        let summary = fixture.store.rememberedAccounts(for: .codex).first { $0.key == row.key }!
        let status = AccountsSettingsInteractions.rememberedStatus(
            lastReadAt: summary.lastReadAt,
            snapshot: fixture.store.snapshot(for: row.key),
            now: summary.lastReadAt!.addingTimeInterval(120)
        )
        #expect(status == "Last read 2m ago")
        #expect(AccountsSettingsInteractions.rememberedStatusHelp.contains("Add Source"))
    }

    /// R12: no Make Main, no Sign Out & Set Up Again, no sign-in or Try Again — in Settings
    /// and on the popover row.
    @Test func aRememberedRowOffersNoMakeMainSignOutOrTryAgain() async {
        let fixture = RememberedRowFixture()
        let row = await fixture.switchAway()
        #expect(AccountsSettingsInteractions.promotionState(for: row, in: fixture.store) == .unavailable)
        #expect(AccountsSettingsInteractions.builtInRowActions(for: row.account, in: fixture.store) == .unavailable)
        #expect(AccountsSettingsInteractions.recoveryRowActions(
            snapshot: fixture.store.snapshot(for: row.key), account: row.account
        ) == nil)
        let entry = PopoverView.accountEntries(for: .codex, in: fixture.store)[1]
        #expect(entry.isRemembered)
        #expect(entry.kind.offersRetry == false)
        #expect(row.kind.offersRetry == false)
    }
}

// MARK: - One account, one row (default-login plan U10)

private final class MergedRowTestProvider: UsageProvider, @unchecked Sendable {
    let id: ProviderID = .codex
    let accountID: AccountID
    let displayName = "Codex"
    private let lock = NSLock()
    private var snapshot: UsageSnapshot = .pending(for: .codex)

    init(accountID: AccountID) { self.accountID = accountID }

    func set(_ snapshot: UsageSnapshot) { lock.withLock { self.snapshot = snapshot } }
    func fetchSnapshot() async -> UsageSnapshot { lock.withLock { snapshot } }
}

/// Mock scenario B: the Codex built-in "Esper Labs" reads the work account, "Account 2"
/// has its own sign-in to gmail, and the default login then moves to gmail.
@MainActor
private struct MergedRowFixture {
    static let work = "aaaaaaaa-0000-4000-8000-000000000001"
    static let gmail = "bbbbbbbb-0000-4000-8000-000000000002"

    let builtIn = MergedRowTestProvider(accountID: .primary)
    let extra: MergedRowTestProvider
    let extraAccount: ProviderAccount
    let store: UsageStore

    init() {
        let defaults = DemoMemoryDefaults()

        let registry = AccountRegistry(defaults: defaults)
        let extraAccount = registry.addAccount(for: .codex, label: "Account 2")!
        self.extraAccount = extraAccount
        let extra = MergedRowTestProvider(accountID: extraAccount.id)
        self.extra = extra
        let builtIn = self.builtIn
        store = UsageStore(
            providers: [builtIn, extra],
            preferences: Preferences(defaults: defaults),
            accountRegistry: registry,
            accountStorage: DemoAccountStorage(),
            providerFactory: { account in account.isBuiltIn ? builtIn : extra },
            defaultLoginRecords: DefaultLoginRecordStore(defaults: defaults)
        )
    }

    static func reading(_ account: String, used: Double) -> UsageSnapshot {
        UsageSnapshot(
            providerID: .codex,
            windows: [UsageWindow(kind: .weekly, utilization: used, resetsAt: Date().addingTimeInterval(5 * 86_400))],
            planLabel: "plus", accountEmail: "\(account)@example.com",
            capturedAt: Date(), freshness: .live,
            identity: .known(AccountIdentity.codex(accountID: account)!)
        )
    }

    func merge() async {
        extra.set(Self.reading(Self.gmail, used: 31))
        builtIn.set(Self.reading(Self.work, used: 90))
        await store.refreshAll()
        store.renameAccount(AccountKey(providerID: .codex, accountID: .primary), to: "Esper Labs")
        builtIn.set(Self.reading(Self.gmail, used: 31))
        await store.refreshAll()
    }
}

@MainActor
@Suite(.sharedAppState, .serialized)
struct MergedRowInteractionTests {
    private let builtInKey = AccountKey(providerID: .codex, accountID: .primary)

    /// U10: Settings lists the merged pair as one row, "Account 2", with its own actions:
    /// it carries the Main badge and is not offered Make Main.
    @Test func theMergedPairIsOneRowWithTheExtrasActions() async {
        let fixture = MergedRowFixture()
        await fixture.merge()
        let rows = fixture.store.displayAccounts(for: .codex)
        #expect(rows.map(\.label) == ["Account 2", "Esper Labs"])
        let merged = rows[0]
        #expect(merged.key == fixture.extraAccount.key)
        #expect(merged.account.isBuiltIn == false)
        #expect(AccountsSettingsInteractions.promotionState(for: merged, in: fixture.store) == .primary)
        #expect(AccountsSettingsInteractions.makeMain(merged.account, in: fixture.store) == nil)
        // The popover card draws the same rows.
        #expect(PopoverView.accountEntries(for: .codex, in: fixture.store).map(\.account.key) == rows.map(\.key))
    }

    /// U10: the built-in's Sign Out & Set Up Again and stop-tracking stay reachable from the
    /// provider header while its row is merged away, and starting the reset shows the row.
    @Test func theProviderHeaderOffersTheMergedBuiltInsActions() async throws {
        let fixture = MergedRowFixture()
        #expect(AccountsSettingsInteractions.mergedBuiltIn(for: .codex, in: fixture.store) == nil)
        #expect(AccountsSettingsInteractions.mergedBuiltInActions(for: .codex, in: fixture.store) == .unavailable)

        await fixture.merge()
        let builtIn = try #require(AccountsSettingsInteractions.mergedBuiltIn(for: .codex, in: fixture.store))
        #expect(builtIn.key == builtInKey)
        #expect(AccountsSettingsInteractions.mergedBuiltInActions(for: .codex, in: fixture.store) == .resetAndStopTracking)

        var reset: ProviderAccount?
        let started = AccountsSettingsInteractions.resetBuiltIn(builtIn, in: fixture.store, beginReset: { reset = $0 })
        #expect(started)
        #expect(reset?.key == builtInKey)

        #expect(await AccountsSettingsInteractions.removeAccount(
            DisplayAccount(account: builtIn, kind: .engine), from: fixture.store
        ) == .removed)
        #expect(fixture.store.isBuiltInTrackingStopped(for: .codex))
        #expect(fixture.store.displayAccounts(for: .codex).map(\.label) == ["Account 2", "Esper Labs"])
        #expect(AccountsSettingsInteractions.mergedBuiltIn(for: .codex, in: fixture.store) == nil)
        #expect(fixture.store.displayProjection(for: .codex).mergeMap.isEmpty)
    }

    /// Covers AE5: two accounts kept apart on purpose draw as before, with no header menu.
    @Test func twoSeparateAccountsDrawAsBefore() async {
        let fixture = MergedRowFixture()
        fixture.extra.set(MergedRowFixture.reading(MergedRowFixture.gmail, used: 31))
        fixture.builtIn.set(MergedRowFixture.reading(MergedRowFixture.work, used: 90))
        await fixture.store.refreshAll()
        #expect(fixture.store.displayAccounts(for: .codex).map(\.account) == fixture.store.accounts(for: .codex))
        #expect(AccountsSettingsInteractions.mergedBuiltInActions(for: .codex, in: fixture.store) == .unavailable)
    }
}
