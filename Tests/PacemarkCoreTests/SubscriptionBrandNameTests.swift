import Testing
@testable import PacemarkCore

/// Cards follow the product the user pays for; tools and machine identifiers keep their names.
struct SubscriptionBrandNameTests {
    @Test func codexIsBrandedChatGPTAndAntigravityGoogleAIUltra() {
        #expect(ProviderID.codex.displayName == "ChatGPT")
        #expect(ProviderID.antigravity.displayName == "Google AI Ultra")
        #expect(UsageSurface.codexSubscription.displayName == "ChatGPT subscription")
        #expect(UsageSurface.antigravitySubscription.displayName == "Google AI Ultra")
    }

    @Test func aProviderReportedNameNeverOverridesTheBrandedCard() {
        for (id, brand) in [(ProviderID.codex, "ChatGPT"), (.antigravity, "Google AI Ultra")] {
            let presentation = SubscriptionProviderPresentation(providerID: id, name: id.toolName)
            #expect(presentation.name == brand)
            #expect(presentation.glyph == .providerMark(id))
        }
        #expect(SubscriptionProviderPresentation(providerID: .claude, name: "Claude Work").name == "Claude Work")
    }

    @Test func machineIdentifiersKeepTheirRawValues() {
        #expect(ProviderID.codex.raw == "codex")
        #expect(ProviderID.antigravity.raw == "antigravity")
        #expect(UsageSurface.codexSubscription.rawValue == "codexSubscription")
        #expect(UsageSurface.antigravitySubscription.rawValue == "antigravitySubscription")
    }

    @Test func toolNamesStayInSignInAndSetupCopy() {
        #expect(ProviderID.codex.toolName == "Codex")
        #expect(ProviderID.antigravity.toolName == "Antigravity")
        #expect(ProviderSignInCopy.cliName(for: .codex) == "Codex CLI")
        #expect(ProviderSignInCopy.cliName(for: .antigravity) == "Antigravity CLI")
        #expect(ProviderSignInCopy.status(for: .antigravity) == "Sign in with the official Antigravity CLI")
        #expect(ProviderSignInCopy.status(for: .codex, again: true) == "Sign in again with the official Codex CLI")
        #expect(ProviderSignInCopy.popoverSetup(for: .antigravity) == "Sign in to Antigravity to begin")
        #expect(ProviderSignInCopy.cardTitle(for: .codex) == "Sign in to Codex")
        #expect(SetupSessionCopy.blockedByProviderLogin(.antigravity) == "Another Antigravity sign-in is open")
        #expect(ProviderSignInCopy.cliMissing(for: .antigravity) == "Antigravity CLI isn’t installed on this Mac")
    }
}
