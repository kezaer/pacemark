public enum GrokAccountStatus: Sendable, Equatable {
    case signedIn(email: String?, userID: String? = nil)
    case signedOut
    case unavailable
    case unreadable

    func identity(for source: ProviderID) -> AccountIdentityRead {
        switch self {
        case .signedIn(let rawEmail, let userID):
            let email = AccountEmail.normalized(rawEmail)
            let legacy = source == .cursor ? AccountIdentity.cursor(email: email) : AccountIdentity.grok(email: email)
            let identity = AccountIdentity.grokBuild(userID: userID, source: source) ?? legacy
            return identity.map { .identity($0, email: email) } ?? .absent
        case .signedOut, .unavailable: return .absent
        case .unreadable: return .unreadable
        }
    }
}

/// Account status from the official CLI for the same home as the usage read.
public protocol GrokAccountStatusReading: Sendable {
    func readAccountStatus() async -> GrokAccountStatus
}
