import Foundation
import Testing
@testable import PacemarkCore

@Suite struct AgentAppRegistrarTests {
    private let endpoint = URL(string: "http://127.0.0.1:32108/mcp")!
    private let oldEndpoint = URL(string: "http://127.0.0.1:32109/mcp")!
    private let missing = AgentCLIResult(exitCode: 1, codexEntryMissing: true)
    private let ok = AgentCLIResult(exitCode: 0)

    @Test func catalogOnlyResolvesVerifiedApps() async {
        let installed = await AgentAppCatalog.installed { _ in "/fixture/executable" }
        #expect(installed == [.claudeCode, .codex, .grokBuild, .antigravity])
        #expect(await AgentAppCatalog.installed { $0 == .codex ? "/fixture/codex" : nil } == [.codex])
    }

    @Test(arguments: AgentAppID.allCases)
    func commandsUseTheTrackedHome(app: AgentAppID) async throws {
        let fixture = try AgentRegistrationFixture()
        let target = try #require(fixture.targets(app).first)
        let address = endpoint.absoluteString
        let providerEnvironment: [String: String]
        let add: [String]
        let remove: [String]
        let status: [String]
        let before: AgentCLIResult
        let after: AgentCLIResult
        switch app {
        case .claudeCode:
            providerEnvironment = ["CLAUDE_CONFIG_DIR": fixture.extra.path]
            add = ["mcp", "add", "--transport", "http", "--scope", "user", "pacemark", address]
            remove = ["mcp", "remove", "--scope", "user", "pacemark"]
            status = []
            before = ok
            after = ok
        case .codex:
            providerEnvironment = ["CODEX_HOME": fixture.extra.path]
            add = ["mcp", "add", "pacemark", "--url", address]
            remove = ["mcp", "remove", "pacemark"]
            status = ["mcp", "get", "pacemark", "--json"]
            before = missing
            after = codexEntry(url: address)
        case .grokBuild:
            providerEnvironment = ["GROK_HOME": fixture.extra.path]
            add = ["mcp", "add", "--transport", "http", "--scope", "user", "pacemark", address]
            remove = ["mcp", "remove", "--scope", "user", "pacemark"]
            status = ["mcp", "list", "--json"]
            before = cliJSON("[]")
            after = cliJSON("""
                [{"name":"pacemark","scope":"user","url":"\(address)"}]
                """)
        case .antigravity:
            providerEnvironment = [:]
            add = ["mcp", "add", "pacemark", address]
            remove = ["mcp", "remove", "pacemark"]
            status = []
            before = ok
            after = ok
        case .geminiCLI:
            providerEnvironment = [:]
            add = ["mcp", "add", "--scope", "user", "--transport", "http", "pacemark", address]
            remove = ["mcp", "remove", "--scope", "user", "pacemark"]
            status = []
            before = ok
            after = ok
        case .copilotCLI:
            providerEnvironment = ["COPILOT_HOME": fixture.home.appendingPathComponent(".copilot").path]
            add = ["mcp", "add", "--transport", "http", "pacemark", address]
            remove = ["mcp", "remove", "pacemark"]
            status = ["mcp", "list", "--json"]
            before = cliJSON("[]")
            after = cliJSON("""
                [{"name":"pacemark","url":"\(address)"}]
                """)
        }
        let runner = FakeAgentCLIRunner(status.isEmpty ? [ok, ok] : [before, before, ok, after, after, after, ok])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.connect(app: app, targets: [target], url: endpoint) == .connected(connected: 1, total: 1))
        if status.isEmpty { try fixture.writeServer(url: address, target: target) }
        #expect(await registrar.status(app: app, targets: [target], url: endpoint) == .connected(connected: 1, total: 1))
        #expect(await registrar.remove(app: app, targets: [target]) == .notConnected)
        let arguments = status.isEmpty ? [add, remove] : [status, status, add, status, status, status, remove]
        let environment = providerEnvironment.merging(["HOME": fixture.home.path], uniquingKeysWith: { _, home in home })
        #expect(runner.calls == arguments.map {
            FakeAgentCLIRunner.Call(executable: "/fixture/agent", arguments: $0, environment: environment, timeout: 15)
        })
    }

    @Test func claudeBuiltInAndExtraAreSeparateAndUpdateRemovesBeforeAdding() async throws {
        let fixture = try AgentRegistrationFixture()
        let homes = [
            AgentTrackedHomeRef(provider: .claude, homeURL: fixture.home.appendingPathComponent(".claude"), isBuiltIn: true),
            AgentTrackedHomeRef(provider: .claude, homeURL: fixture.extra, isBuiltIn: false),
        ]
        let targets = AgentRegistrationTarget.make(app: .claudeCode, homes: homes, userHome: fixture.home)
        let builtIn = try #require(targets.first)
        #expect(targets.count == 2)
        #expect(builtIn.configFile == fixture.home.appendingPathComponent(".claude.json"))
        try fixture.writeServer(url: oldEndpoint.absoluteString, target: builtIn)
        let runner = FakeAgentCLIRunner([ok, ok, ok]) { call in
            if call.arguments.starts(with: ["mcp", "remove"]) {
                try? FileManager.default.removeItem(at: builtIn.configFile)
            }
        }
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .claudeCode, targets: targets, url: endpoint) == .needsUpdate)
        #expect(await registrar.connect(app: .claudeCode, targets: targets, url: endpoint) == .connected(connected: 2, total: 2))
        #expect(runner.calls.map(\.arguments) == [
            ["mcp", "remove", "--scope", "user", "pacemark"],
            ["mcp", "add", "--transport", "http", "--scope", "user", "pacemark", endpoint.absoluteString],
            ["mcp", "add", "--transport", "http", "--scope", "user", "pacemark", endpoint.absoluteString],
        ])
        #expect(runner.calls.map(\.environment) == [
            ["HOME": fixture.home.path], ["HOME": fixture.home.path],
            ["HOME": fixture.home.path, "CLAUDE_CONFIG_DIR": fixture.extra.path],
        ])
    }

    @Test(arguments: [true, false])
    func claudeUsesTheLegacyFileWhenBothLayoutsExist(builtIn: Bool) async throws {
        let fixture = try AgentRegistrationFixture()
        let home = builtIn ? fixture.home.appendingPathComponent(".claude") : fixture.extra
        let ref = AgentTrackedHomeRef(provider: .claude, homeURL: home, isBuiltIn: builtIn)
        let targets = AgentRegistrationTarget.make(app: .claudeCode, homes: [ref], userHome: fixture.home)
        let target = try #require(targets.first)
        let legacy = home.appendingPathComponent(".config.json")
        try fixture.writeServer(url: endpoint.absoluteString, target: target)
        let foreign = Data(#"{"mcpServers":{"pacemark":{"url":"https://fixture.test/mcp"}}}"#.utf8)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try foreign.write(to: legacy)
        let runner = FakeAgentCLIRunner([])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .claudeCode, targets: targets, url: endpoint) == .conflict)
        #expect(await registrar.connect(app: .claudeCode, targets: targets, url: endpoint) == .conflict)
        #expect(await registrar.remove(app: .claudeCode, targets: targets) == .conflict)
        #expect(runner.calls.isEmpty)
        #expect(try Data(contentsOf: legacy) == foreign)
    }

    @Test(arguments: ["credentials.json", ".claude.json"], [false, true])
    func claudeRejectsConfigSymlinksOutsideItsAllowedPath(name: String, legacy: Bool) async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.claudeCode)
        let target = try #require(targets.first)
        let foreign = fixture.home.appendingPathComponent(name)
        // If read, this sentinel would pass the ownership check and authorize a mutation.
        try Data("""
            {"mcpServers":{"pacemark":{"url":"\(endpoint.absoluteString)"}}}
            """.utf8).write(to: foreign)
        let config = legacy ? fixture.extra.appendingPathComponent(".config.json") : target.configFile
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: foreign)
        let runner = FakeAgentCLIRunner([])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .claudeCode, targets: targets, url: endpoint) == .conflict)
        #expect(await registrar.connect(app: .claudeCode, targets: targets, url: endpoint) == .conflict)
        #expect(await registrar.remove(app: .claudeCode, targets: targets) == .conflict)
        #expect(runner.calls.isEmpty)
    }

    @Test func claudeRechecksBeforeAddingAfterARemoval() async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.claudeCode)
        let target = try #require(targets.first)
        try fixture.writeServer(url: oldEndpoint.absoluteString, target: target)
        let foreign = Data(#"{"mcpServers":{"pacemark":{"url":"https://fixture.test/mcp"}}}"#.utf8)
        let runner = FakeAgentCLIRunner([ok]) { call in
            if call.arguments.starts(with: ["mcp", "remove"]) { try? foreign.write(to: target.configFile) }
        }
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.connect(app: .claudeCode, targets: targets, url: endpoint) == .conflict)
        #expect(runner.calls.map(\.arguments) == [["mcp", "remove", "--scope", "user", "pacemark"]])
        #expect(try Data(contentsOf: target.configFile) == foreign)
    }

    @Test func claudeRevalidatesEachWriteWhenReplacingAnOwnedRegistration() async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.claudeCode)
        let target = try #require(targets.first)
        try fixture.writeServer(url: oldEndpoint.absoluteString, target: target)
        let runner = FakeAgentCLIRunner([ok]) { call in
            if call.arguments.starts(with: ["mcp", "remove"]) {
                try? FileManager.default.removeItem(at: target.configFile)
            }
        }
        let registrar = DefaultAgentAppRegistrar(runner: runner)

        let result = await registrar.connect(app: .claudeCode, targets: targets, url: endpoint) { _ in
            runner.calls.isEmpty
        }
        #expect(result == .failed(message: "The agent access settings changed. Try connecting again."))
        #expect(runner.calls.map(\.arguments) == [["mcp", "remove", "--scope", "user", "pacemark"]])
    }

    @Test(arguments: [
        "https://127.0.0.1:32108/mcp", "http://localhost:32108/mcp", "http://127.0.0.1:32108/mcp/",
        "http://127.0.0.1:32108/mcp?abc", "http://127.0.0.1:32108/mcp\n", "http://127.0.0.1:/mcp",
    ])
    func nearMatchingURLsAreForeign(url: String) async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.codex)
        let runner = FakeAgentCLIRunner(Array(repeating: codexEntry(url: url), count: 3))
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .codex, targets: targets, url: endpoint) == .conflict)
        #expect(await registrar.connect(app: .codex, targets: targets, url: endpoint) == .conflict)
        #expect(await registrar.remove(app: .codex, targets: targets) == .conflict)
        #expect(runner.calls.map(\.arguments) == Array(repeating: ["mcp", "get", "pacemark", "--json"], count: 3))
    }

    @Test func aNamedStdioEntryAndEvenANullEntryAreConflicts() async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.claudeCode)
        let target = try #require(targets.first)
        let runner = FakeAgentCLIRunner([])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        for entry in ["null", #"{"type":"stdio","command":"another-tool"}"#] {
            try fixture.writeConfig("""
                {"oauthAccount":false,"mcpServers":{"pacemark":\(entry),"unrelated":[false]}}
                """, target: target)
            #expect(await registrar.connect(app: .claudeCode, targets: targets, url: endpoint) == .conflict)
            #expect(await registrar.remove(app: .claudeCode, targets: targets) == .conflict)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func failedOrUnrecognizedPreflightNeverMutates() async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.codex)
        let runner = FakeAgentCLIRunner([AgentCLIResult(exitCode: 1), cliJSON("{}")])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.connect(app: .codex, targets: targets, url: endpoint)
            == .failed(message: "Couldn’t read the agent registration."))
        #expect(await registrar.remove(app: .codex, targets: targets)
            == .failed(message: "The agent returned an unreadable registration status."))
        #expect(runner.calls.map(\.arguments) == Array(repeating: ["mcp", "get", "pacemark", "--json"], count: 2))
    }

    @Test(arguments: [true, false])
    func cliMutationRechecksForAForeignReplacement(removing: Bool) async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.codex)
        let owned = codexEntry(url: endpoint.absoluteString)
        let foreign = codexEntry(url: "https://fixture.test/mcp")
        let runner = FakeAgentCLIRunner([removing ? owned : missing, foreign])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        let result = if removing {
            await registrar.remove(app: .codex, targets: targets)
        } else {
            await registrar.connect(app: .codex, targets: targets, url: endpoint)
        }
        #expect(result == .conflict)
        #expect(runner.calls.map(\.arguments) == Array(repeating: ["mcp", "get", "pacemark", "--json"], count: 2))
    }

    @Test(arguments: [AgentAppID.codex, .grokBuild], [true, false])
    func disabledOwnedEntriesNeedUpdateAndMustBeEnabledAfterConnect(app: AgentAppID, reenables: Bool) async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(app)
        let address = endpoint.absoluteString
        func entry(_ enabled: Bool) -> AgentCLIResult {
            if app == .codex { return codexEntry(url: address, enabled: enabled) }
            return cliJSON("""
                [{"name":"pacemark","scope":"user","url":"\(address)","enabled":\(enabled)}]
                """)
        }
        let disabled = entry(false)
        let runner = FakeAgentCLIRunner([disabled, disabled, disabled, ok, entry(reenables)])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: app, targets: targets, url: endpoint) == .needsUpdate)
        let expected: AgentAppStatus = reenables
            ? .connected(connected: 1, total: 1) : .failed(message: "Couldn’t re-enable the agent registration.")
        #expect(await registrar.connect(app: app, targets: targets, url: endpoint) == expected)
        #expect(runner.calls.filter { $0.arguments.starts(with: ["mcp", "add"]) }.count == 1)
    }

    @Test func statusReportsPartialWithoutWritingAndConnectPreservesExistingCurrentEntries() async throws {
        let fixture = try AgentRegistrationFixture()
        let homes = (0..<3).map { index in
            AgentTrackedHomeRef(provider: .codex, homeURL: fixture.home.appendingPathComponent("codex-\(index)"), isBuiltIn: false)
        }
        let targets = AgentRegistrationTarget.make(app: .codex, homes: homes, userHome: fixture.home)
        let current = codexEntry(url: endpoint.absoluteString)
        let runner = FakeAgentCLIRunner([current, current, missing, current, current, missing, missing, ok])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .codex, targets: targets, url: endpoint) == .connected(connected: 2, total: 3))
        #expect(await registrar.connect(app: .codex, targets: targets, url: endpoint) == .connected(connected: 3, total: 3))
        let adds = runner.calls.filter { $0.arguments.starts(with: ["mcp", "add"]) }
        #expect(adds.map { $0.environment["CODEX_HOME"] } == [homes[2].homeURL?.path])
    }

    @Test func grokIgnoresProjectEntriesAndHidesLegacyCursor() async throws {
        let fixture = try AgentRegistrationFixture()
        let grok = AgentTrackedHomeRef(provider: .grok, homeURL: fixture.home.appendingPathComponent(".grok"), isBuiltIn: true)
        let alias = AgentTrackedHomeRef(provider: .cursor, homeURL: grok.homeURL, isBuiltIn: true)
        let legacy = AgentTrackedHomeRef(provider: .cursor, homeURL: fixture.home.appendingPathComponent(".cursor"), isBuiltIn: true)
        let targets = AgentRegistrationTarget.make(app: .grokBuild, homes: [grok, alias, legacy], userHome: fixture.home)
        #expect(targets.count == 1)
        let projectOnly = cliJSON(#"[{"name":"pacemark","scope":"project","url":"https://example.test"}]"#)
        let runner = FakeAgentCLIRunner([projectOnly, projectOnly, ok])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.connect(app: .grokBuild, targets: targets, url: endpoint) == .connected(connected: 2, total: 2))
        #expect(runner.calls.last?.arguments.starts(with: ["mcp", "add"]) == true)
    }

    @Test(arguments: [true, false])
    func antigravityConnectsStandaloneWhenTrackingT3(managedHomeKnown: Bool) async throws {
        let fixture = try AgentRegistrationFixture()
        let profile = fixture.home.appendingPathComponent(".t3/userdata/providers/antigravity/fixture")
        let dataDirectory = profile.appendingPathComponent("antigravity-acp")
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let tracked = AgentTrackedHomeRef(provider: .antigravity, homeURL: managedHomeKnown ? dataDirectory : nil, isBuiltIn: true)
        let targets = AgentRegistrationTarget.make(app: .antigravity, homes: [tracked], userHome: fixture.home)
        let target = try #require(targets.first)
        #expect(targets.count == 1)
        #expect(target.configFile == fixture.home.appendingPathComponent(".gemini/config/mcp_config.json"))

        let unrelated = #"{"mcpServers":{"other":{"command":"fixture-tool"}}}"#
        let connected = """
            {"mcpServers":{"other":{"command":"fixture-tool"},"pacemark":{"serverUrl":"\(endpoint.absoluteString)"}}}
            """
        let shared = profile.appendingPathComponent("config/mcp_config.json")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: shared, withDestinationURL: target.configFile)

        let runner = FakeAgentCLIRunner([ok, ok]) { call in
            let contents = call.arguments[1] == "add" ? connected : unrelated
            try? Data(contents.utf8).write(to: target.configFile)
        }
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .antigravity, targets: targets, url: endpoint) == .notConnected)
        try fixture.writeConfig(unrelated, target: target)
        #expect(await registrar.connect(app: .antigravity, targets: targets, url: endpoint) == .connected(connected: 1, total: 1))
        #expect(await registrar.status(app: .antigravity, targets: targets, url: endpoint) == .connected(connected: 1, total: 1))
        #expect(try String(contentsOf: shared, encoding: .utf8) == connected)
        #expect(await registrar.remove(app: .antigravity, targets: targets) == .notConnected)
        #expect(try String(contentsOf: shared, encoding: .utf8) == unrelated)

        let foreign = #"{"mcpServers":{"pacemark":{"serverUrl":"https://fixture.test/mcp"}}}"#
        try fixture.writeConfig(foreign, target: target)
        #expect(await registrar.remove(app: .antigravity, targets: targets) == .conflict)
        #expect(try String(contentsOf: shared, encoding: .utf8) == foreign)
        #expect(runner.calls.map(\.arguments) == [
            ["mcp", "add", "pacemark", endpoint.absoluteString], ["mcp", "remove", "pacemark"],
        ])
        #expect(runner.calls.allSatisfy { $0.environment == ["HOME": fixture.home.path] })
    }

    @Test(arguments: [false, true])
    func separateAntigravityProfileRequiresT3SetupRegardlessOfStandaloneConfig(redirectedStandalone: Bool) async throws {
        let fixture = try AgentRegistrationFixture()
        let profile = fixture.home.appendingPathComponent(".t3/userdata/providers/antigravity/fixture")
        let profileConfig = profile.appendingPathComponent("config/mcp_config.json")
        try FileManager.default.createDirectory(at: profileConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: profileConfig)
        let tracked = AgentTrackedHomeRef(provider: .antigravity,
                                          homeURL: profile.appendingPathComponent("antigravity-acp"), isBuiltIn: true)
        let targets = AgentRegistrationTarget.make(app: .antigravity, homes: [tracked], userHome: fixture.home)
        let target = try #require(targets.first)
        if redirectedStandalone {
            try FileManager.default.createDirectory(at: target.configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: target.configFile, withDestinationURL: profileConfig)
        } else {
            try fixture.writeServer(url: endpoint.absoluteString, target: target)
        }
        let runner = FakeAgentCLIRunner([])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(await registrar.status(app: .antigravity, targets: targets, url: endpoint) == .antigravityManualSetup)
        #expect(await registrar.connect(app: .antigravity, targets: targets, url: endpoint) == .antigravityManualSetup)
        #expect(await registrar.remove(app: .antigravity, targets: targets) == .antigravityManualSetup)
        #expect(runner.calls.isEmpty)
    }

    // P15: A redirected config can never satisfy the ownership check or reach a CLI mutation.
    @Test(arguments: [".gemini", ".gemini/config", ".gemini/config/mcp_config.json"])
    func antigravityRejectsSymlinksBelowHome(linkPath: String) async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.antigravity)
        let target = try #require(targets.first)
        let link = fixture.home.appendingPathComponent(linkPath)
        let outside = fixture.extra.appendingPathComponent("redirected")
        let outsideConfig = URL(fileURLWithPath: outside.path + target.configFile.path.dropFirst(link.path.count))
        try FileManager.default.createDirectory(at: outsideConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sentinel = Data("{\"mcpServers\":{\"pacemark\":{\"serverUrl\":\"\(endpoint.absoluteString)\"}}}".utf8)
        try sentinel.write(to: outsideConfig)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let runner = FakeAgentCLIRunner([])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        let unreadable = AgentAppStatus.failed(message: "The agent returned an unreadable registration status.")
        #expect(await registrar.status(app: .antigravity, targets: targets, url: endpoint) == unreadable)
        #expect(await registrar.connect(app: .antigravity, targets: targets, url: endpoint) == unreadable)
        #expect(await registrar.remove(app: .antigravity, targets: targets) == unreadable)
        #expect(runner.calls.isEmpty)
        #expect(try Data(contentsOf: outsideConfig) == sentinel)
    }

    @Test func antigravityRechecksStandalonePathImmediatelyBeforeRunningCLI() async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.antigravity)
        let target = try #require(targets.first)
        let root = target.configFile.deletingLastPathComponent().deletingLastPathComponent()
        let runner = FakeAgentCLIRunner([])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        let result = await registrar.connect(app: .antigravity, targets: targets, url: endpoint) { _ in
            do {
                try FileManager.default.createSymbolicLink(at: root, withDestinationURL: fixture.extra)
                return true
            } catch { return false }
        }
        #expect(result == .failed(message: "The agent returned an unreadable registration status."))
        #expect(runner.calls.isEmpty)
    }

    @Test func antigravityPreservesAForeignEntryWrittenDuringTheConnectGuard() async throws {
        let fixture = try AgentRegistrationFixture()
        let targets = fixture.targets(.antigravity)
        let target = try #require(targets.first)
        let runner = FakeAgentCLIRunner([ok])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        let foreign = #"{"mcpServers":{"pacemark":{"serverUrl":"https://fixture.test/mcp"}}}"#
        let status = await registrar.connect(app: .antigravity, targets: targets, url: endpoint) { _ in
            do {
                try fixture.writeConfig(foreign, target: target)
                return true
            } catch { return false }
        }
        #expect(status == .conflict)
        #expect(runner.calls.isEmpty)
        #expect(try String(contentsOf: target.configFile, encoding: .utf8) == foreign)
    }

    @Test func codexSymlinkedConfigIsOnlyWrittenOnce() async throws {
        let fixture = try AgentRegistrationFixture()
        let original = fixture.home.appendingPathComponent("codex", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        let config = original.appendingPathComponent("config.toml")
        try Data().write(to: config)
        try FileManager.default.createSymbolicLink(at: fixture.extra.appendingPathComponent("config.toml"), withDestinationURL: config)
        let homes = [
            AgentTrackedHomeRef(provider: .codex, homeURL: original, isBuiltIn: true),
            AgentTrackedHomeRef(provider: .codex, homeURL: fixture.extra, isBuiltIn: false),
            AgentTrackedHomeRef(provider: .codex, homeURL: fixture.home.appendingPathComponent("other"), isBuiltIn: false),
        ]
        let targets = AgentRegistrationTarget.make(app: .codex, homes: homes, userHome: fixture.home)
        let current = codexEntry(url: endpoint.absoluteString)
        let runner = FakeAgentCLIRunner([current, missing, current, missing, missing, ok])
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        #expect(targets.count == 2)
        #expect(await registrar.status(app: .codex, targets: targets, url: endpoint) == .connected(connected: 2, total: 3))
        #expect(await registrar.connect(app: .codex, targets: targets, url: endpoint) == .connected(connected: 3, total: 3))
        #expect(runner.calls.filter { $0.arguments.starts(with: ["mcp", "get"]) }.count == 5)
        #expect(runner.calls.filter { $0.arguments.starts(with: ["mcp", "add"]) }.count == 1)
    }

    @Test(arguments: [true, false])
    func codexDeduplicatesAliasesBeforeTheConfigExists(directoryAlias: Bool) throws {
        let fixture = try AgentRegistrationFixture()
        let alias = fixture.home.appendingPathComponent("alias")
        let config = fixture.extra.appendingPathComponent("config.toml")
        if directoryAlias {
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.extra)
        } else {
            try FileManager.default.createDirectory(at: alias, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: alias.appendingPathComponent("config.toml"), withDestinationURL: config)
        }
        let homes = [
            AgentTrackedHomeRef(provider: .codex, homeURL: fixture.extra, isBuiltIn: true),
            AgentTrackedHomeRef(provider: .codex, homeURL: alias, isBuiltIn: false),
        ]
        #expect(!FileManager.default.fileExists(atPath: config.path))
        let targets = AgentRegistrationTarget.make(app: .codex, homes: homes, userHome: fixture.home)
        #expect(targets.count == 1)
        #expect(targets.first?.accountCount == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AGENT_REAL_CLI"] == "1"), arguments: [
        AgentAppID.claudeCode, .codex, .grokBuild, .antigravity,
    ])
    func realCLILifecycleInScratchHome(app: AgentAppID) async throws {
        let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/pacemark-ci")
        let fixture = try AgentRegistrationFixture(root: cache)
        let executable = try #require(await app.resolveExecutable(claudeLocator: CLIExecutableLocator.claude(hintStore: FixtureHintStore())))
        let loginPath = CLIExecutableResolver.resolveLoginPath(fallback: "/usr/bin:/bin")
        let runner = SystemAgentCLIRunner(resolve: { _ in executable }, loginPath: { loginPath }, baseEnvironment: {
            ["CI": "1", "TERM": "dumb", "XDG_CONFIG_HOME": fixture.home.appendingPathComponent("xdg-config").path]
        })
        let registrar = DefaultAgentAppRegistrar(runner: runner)
        var targets = fixture.targets(app)
        var shadow: [AgentRegistrationTarget] = []
        if app == .claudeCode {
            let builtIn = AgentTrackedHomeRef(provider: .claude, homeURL: fixture.home.appendingPathComponent(".claude"), isBuiltIn: true)
            targets += AgentRegistrationTarget.make(app: .claudeCode, homes: [builtIn], userHome: fixture.home)
        } else if app == .codex {
            let realConfig = try #require(targets.first?.configFile)
            try Data().write(to: realConfig)
            let shadowDir = fixture.home.appendingPathComponent("shadow", isDirectory: true)
            try FileManager.default.createDirectory(at: shadowDir, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: shadowDir.appendingPathComponent("config.toml"), withDestinationURL: realConfig)
            let alias = AgentTrackedHomeRef(provider: .codex, homeURL: shadowDir, isBuiltIn: false)
            let original = AgentTrackedHomeRef(provider: .codex, homeURL: fixture.extra, isBuiltIn: true)
            targets = AgentRegistrationTarget.make(app: app, homes: [alias, original], userHome: fixture.home)
            shadow = fixture.targets(app)
            #expect(targets.count == 1)
        }
        let accountCount = targets.reduce(0) { $0 + $1.accountCount }
        let connected = AgentAppStatus.connected(connected: accountCount, total: accountCount)
        #expect(await registrar.status(app: app, targets: targets, url: endpoint) == .notConnected)
        #expect(await registrar.connect(app: app, targets: targets, url: endpoint) == connected)
        #expect(await registrar.status(app: app, targets: targets, url: oldEndpoint) == .needsUpdate)
        #expect(await registrar.connect(app: app, targets: targets, url: oldEndpoint) == connected)
        #expect(await registrar.status(app: app, targets: targets, url: oldEndpoint) == connected)
        if !shadow.isEmpty {
            #expect(await registrar.status(app: app, targets: shadow, url: oldEndpoint) == .connected(connected: 1, total: 1))
        }
        if app == .codex || app == .grokBuild {
            let target = try #require(targets.first)
            if app == .codex {
                let realConfig = try #require(shadow.first?.configFile)
                try Data("""
                    [mcp_servers.pacemark]
                    url = "\(oldEndpoint.absoluteString)"
                    enabled = false
                    """.utf8).write(to: realConfig)
            } else {
                let result = try await CLIProcessThread.run {
                    runner.run(executable: executable, arguments: ["mcp", "disable", "pacemark"], environment: target.environment, timeout: 15)
                }.get()
                try #require(result.exitCode == 0)
            }
            #expect(await registrar.status(app: app, targets: targets, url: oldEndpoint) == .needsUpdate)
            #expect(await registrar.connect(app: app, targets: targets, url: oldEndpoint) == connected)
            #expect(await registrar.status(app: app, targets: targets, url: oldEndpoint) == connected)
        }
        #expect(await registrar.remove(app: app, targets: targets) == .notConnected)
        #expect(await registrar.status(app: app, targets: targets, url: oldEndpoint) == .notConnected)
        if !shadow.isEmpty {
            #expect(await registrar.status(app: app, targets: shadow, url: oldEndpoint) == .notConnected)
        }
    }

    private func codexEntry(url: String, enabled: Bool = true) -> AgentCLIResult {
        let data = try! JSONEncoder().encode(url)
        return cliJSON("""
            {"name":"pacemark","enabled":\(enabled),"transport":{"url":\(String(decoding: data, as: UTF8.self))}}
            """)
    }

    private func cliJSON(_ value: String) -> AgentCLIResult {
        AgentCLIResult(exitCode: 0, output: Data(value.utf8))
    }
}

final class AgentRegistrationFixture: Sendable {
    let home: URL
    let extra: URL

    init(root: URL = FileManager.default.temporaryDirectory) throws {
        home = root.appendingPathComponent("agent-fixture-\(UUID().uuidString)", isDirectory: true)
        extra = home.appendingPathComponent("extra home", isDirectory: true)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func targets(_ app: AgentAppID) -> [AgentRegistrationTarget] {
        let tracked: AgentTrackedHomeRef
        switch app {
        case .claudeCode: tracked = .init(provider: .claude, homeURL: extra, isBuiltIn: false)
        case .codex: tracked = .init(provider: .codex, homeURL: extra, isBuiltIn: false)
        case .grokBuild: tracked = .init(provider: .grok, homeURL: extra, isBuiltIn: false)
        case .antigravity: tracked = .init(provider: .antigravity, homeURL: home.appendingPathComponent(".gemini"), isBuiltIn: true)
        case .geminiCLI: tracked = .init(provider: ProviderID("gemini"), homeURL: home.appendingPathComponent(".gemini"), isBuiltIn: true)
        case .copilotCLI: tracked = .init(provider: .copilot, homeURL: home.appendingPathComponent(".copilot"), isBuiltIn: true)
        }
        return AgentRegistrationTarget.make(app: app, homes: [tracked], userHome: home)
    }

    func writeServer(url: String, target: AgentRegistrationTarget) throws {
        let field = switch target.app {
        case .antigravity: "serverUrl"
        case .geminiCLI: "httpUrl"
        default: "url"
        }
        try writeConfig("""
            {"mcpServers":{"pacemark":{"\(field)":"\(url)"}}}
            """, target: target)
    }

    func writeConfig(_ value: String, target: AgentRegistrationTarget) throws {
        try FileManager.default.createDirectory(at: target.configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: target.configFile)
    }
}

private final class FakeAgentCLIRunner: AgentCLIRunner, @unchecked Sendable {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]
        let environment: [String: String]
        let timeout: TimeInterval
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let results: [AgentCLIResult]
    private let onCall: @Sendable (Call) -> Void

    init(_ results: [AgentCLIResult], onCall: @escaping @Sendable (Call) -> Void = { _ in }) {
        self.results = results
        self.onCall = onCall
    }

    var calls: [Call] { lock.withLock { recorded } }

    func executable(for app: AgentAppID) -> String? { "/fixture/agent" }

    func run(
        executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval
    ) -> Result<AgentCLIResult, FailureReason> {
        lock.withLock {
            recorded.append(Call(executable: executable, arguments: arguments, environment: environment, timeout: timeout))
            guard recorded.count <= results.count else { return .failure(.transient("Unexpected CLI call.")) }
            onCall(recorded[recorded.count - 1])
            return .success(results[recorded.count - 1])
        }
    }
}

private struct FixtureHintStore: CLIExecutableHintStoring {
    func hint(for executableName: String) -> String? { nil }
    func setHint(_ path: String?, for executableName: String) {}
}
