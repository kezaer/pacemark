import Testing
@testable import PacemarkCore

struct CredentialStoreTests {
    @Test func apiKeysRoundTripThroughStore() async {
        let apiKeys = MockAPIKeyStore()
        let store = CredentialStore(apiKeyStore: apiKeys)

        if case .failure(let reason) = await store.saveAPIKey(" sk-test ", for: .openAI) {
            Issue.record("save failed: \(reason.message)")
        }
        #expect(await store.hasAPIKey(for: .openAI))
        #expect(!(await store.hasAPIKey(for: .anthropic)))
        #expect(await store.apiKey(for: .openAI) == .success("sk-test"))
        if case .failure(let reason) = await store.deleteAPIKey(for: .openAI) {
            Issue.record("delete failed: \(reason.message)")
        }

        #expect(!(await store.hasAPIKey(for: .openAI)))
        guard case .failure(let reason) = await store.apiKey(for: .openAI) else {
            Issue.record("expected missing API key")
            return
        }
        #expect(reason.isPermanent)
    }

    @Test func apiKeyPresenceChecksOnlyItemMetadata() async {
        let store = CredentialStore(apiKeyStore: PresenceOnlyKeyStore())
        #expect(await store.hasAPIKey(for: .anthropic))
        #expect(!(await store.hasAPIKey(for: .openAI)))
    }

    /// `displayName` is a row title, so interpolating it into "… API key" rendered xAI's
    /// credential as "xAI API API key" and called every credential an API key when xAI's is
    /// a management key. Every message reads from the one credential vocabulary instead.
    @Test func apiKeyMessagesNameEachProvidersOwnCredential() async {
        let expected: [(APIKeyProvider, String)] = [
            (.anthropic, "Anthropic admin key"),
            (.openAI, "OpenAI admin key"),
            (.xAI, "Grok management key"),
        ]

        for (provider, label) in expected {
            // Stored but blank, on both the read and the save path.
            let blank = CredentialStore(
                apiKeyStore: MockAPIKeyStore(keys: [provider: "   "])
            )
            #expect(failureMessage(await blank.apiKey(for: provider)) == "\(label) is empty")
            #expect(failureMessage(await blank.saveAPIKey("  ", for: provider)) == "\(label) is empty")

            // Present but the Keychain refused it, plus the save and delete failures.
            let broken = MockAPIKeyStore(keys: [provider: "sk-test"])
            broken.shouldFail = true
            let store = CredentialStore(
                apiKeyStore: broken
            )
            #expect(failureMessage(await store.apiKey(for: provider)) == "\(label) unreadable")
            #expect(failureMessage(await store.saveAPIKey("sk-test", for: provider)) == "Couldn’t save \(label)")
            #expect(failureMessage(await store.deleteAPIKey(for: provider)) == "Couldn’t delete \(label)")

            // The already-fixed missing-key line stays on the same vocabulary.
            let absent = CredentialStore(
                apiKeyStore: MockAPIKeyStore()
            )
            let missing = failureMessage(await absent.apiKey(for: provider)) ?? ""
            #expect(missing.hasPrefix("Add a"))
            #expect(missing.hasSuffix(" in Settings"))
        }
    }

    /// The shape of the bug: a doubled noun from a display name that already ends in "API".
    @Test func noCredentialMessageDoublesTheAPINoun() async {
        for provider in APIKeyProvider.allCases {
            let broken = MockAPIKeyStore(keys: [provider: "sk-test"])
            broken.shouldFail = true
            let store = CredentialStore(
                apiKeyStore: broken
            )
            let read = failureMessage(await store.apiKey(for: provider))
            let saved = failureMessage(await store.saveAPIKey("sk-test", for: provider))
            let deleted = failureMessage(await store.deleteAPIKey(for: provider))

            for message in [read, saved, deleted].compactMap({ $0 }) {
                #expect(!message.contains("API API"))
                // Every declared provider names an admin or management key, never the
                // generic noun the old copy applied to all three.
                #expect(!message.lowercased().contains("api key"))
            }
        }
    }

    private func failureMessage<Success>(_ result: Result<Success, FailureReason>) -> String? {
        guard case .failure(let reason) = result else { return nil }
        return reason.message
    }

    // P15
    @Test func apiKeyStoreErrorsAreRedacted() async {
        let apiKeys = MockAPIKeyStore()
        apiKeys.shouldFail = true
        let store = CredentialStore(apiKeyStore: apiKeys)
        guard case .failure(let reason) = await store.apiKey(for: .anthropic) else {
            Issue.record("expected failure")
            return
        }
        #expect(!reason.message.contains("sk-"))
    }
}


private struct PresenceOnlyKeyStore: APIKeyStoring {
    func hasAPIKey(for provider: APIKeyProvider) throws -> Bool { provider == .anthropic }

    func readAPIKey(for provider: APIKeyProvider) throws -> String {
        Issue.record("Presence must not load key data")
        throw CredentialError.notLoggedIn
    }

    func saveAPIKey(_ key: String, for provider: APIKeyProvider) throws { throw CredentialError.notLoggedIn }
    func deleteAPIKey(for provider: APIKeyProvider) throws { throw CredentialError.notLoggedIn }
}
