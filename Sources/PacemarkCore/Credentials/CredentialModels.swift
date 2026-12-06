import Foundation

/// API/admin key providers for metered spend reports. These are app-owned secrets and
/// separate from subscription credentials or CLI login state.
public enum APIKeyProvider: String, Sendable, CaseIterable {
    case openAI
    case anthropic
    case xAI

    var keychainService: String {
        switch self {
        // Keep the original service names so existing spend keys remain accessible.
        case .openAI: return "Headroom OpenAI Admin API Key"
        case .anthropic: return "Headroom Anthropic Admin API Key"
        case .xAI: return "Headroom xAI Management API Key"
        }
    }

    public var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .xAI: return "Grok API"
        }
    }

    public var providerID: ProviderID {
        switch self {
        case .openAI: return .codex
        case .anthropic: return .claude
        case .xAI: return .grok
        }
    }
}

public protocol APIKeyStoring: Sendable {
    func hasAPIKey(for provider: APIKeyProvider) throws -> Bool
    func readAPIKey(for provider: APIKeyProvider) throws -> String
    func saveAPIKey(_ key: String, for provider: APIKeyProvider) throws
    func deleteAPIKey(for provider: APIKeyProvider) throws
}

public enum CredentialError: Error, Equatable {
    case notLoggedIn
    case malformed
    case keychainStatus(Int32)
}
