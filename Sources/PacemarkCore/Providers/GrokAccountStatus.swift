public enum GrokAccountStatus: Sendable, Equatable {
    case signedIn(email: String?)
    case signedOut
    case unavailable
    case unreadable

    var identity: AccountIdentityRead {
        switch self {
        case .signedIn(let rawEmail):
            let email = AccountEmail.normalized(rawEmail)
            return AccountIdentity.grok(email: email).map { .identity($0, email: email) } ?? .absent
        case .signedOut, .unavailable: return .absent
        case .unreadable: return .unreadable
        }
    }
}

/// Account status from the official CLI for the same home as the usage read.
public protocol GrokAccountStatusReading: Sendable {
    func readAccountStatus() async -> GrokAccountStatus
}
