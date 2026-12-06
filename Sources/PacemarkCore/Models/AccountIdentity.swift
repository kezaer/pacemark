import CryptoKit
import Foundation

/// Which upstream account a reading came from (default-login plan, KTD1). Read as
/// metadata from the official CLI's own files; only a SHA-256 digest of the upstream id
/// is kept, in memory and on disk, following `CopilotLoginMemory`. The digest keeps
/// upstream ids out of storage. It is not a privacy control: the email is already
/// stored locally for display.
public struct AccountIdentity: Sendable, Equatable, Hashable, Codable {
    /// Strong: a stable upstream account id (Claude, Codex). Weak: an email or login name, which
    /// can be renamed or reused, so it relabels a row but never remembers or merges one
    /// (KTD13).
    public enum Strength: String, Sendable, Codable {
        case strong
        case weak
    }

    /// The version of the canonical digest input below. A stored digest with another
    /// version means "adopt again", never "the identity changed" (KTD1).
    public static let currentDigestVersion = 1

    public let providerID: ProviderID
    public let strength: Strength
    public let digest: String
    public let digestVersion: Int

    public init(providerID: ProviderID, strength: Strength, digest: String, digestVersion: Int) {
        self.providerID = providerID
        self.strength = strength
        self.digest = digest
        self.digestVersion = digestVersion
    }

    /// Claude: `oauthAccount.accountUuid` plus `oauthAccount.organizationUuid` from the
    /// config home’s `.claude.json` account metadata (KTD1).
    /// One account in two organizations is
    /// two identities. A null or absent organization is a value, not a failure. Both ids
    /// must be UUID-syntactic: the file is local plaintext, so a hand-edited value yields
    /// no identity rather than one that could match an unrelated home.
    public static func claude(accountUUID: String?, organizationUUID: String?) -> AccountIdentity? {
        guard let account = canonicalUUID(accountUUID) else { return nil }
        let organization: String
        if let raw = organizationUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let canonical = canonicalUUID(raw) else { return nil }
            organization = canonical
        } else {
            organization = ""
        }
        return make(
            .claude,
            field: "oauthAccount.accountUuid+organizationUuid",
            value: "\(account)|\(organization)",
            strength: .strong
        )
    }

    /// A UUID in lowercase canonical form, or nil for anything that is not UUID-syntactic
    /// (moved here from `ClaudeDuplicateLoginDetector` so the badge and the identity share
    /// one check).
    static func canonicalUUID(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              let uuid = UUID(uuidString: trimmed)
        else { return nil }
        return uuid.uuidString.lowercased()
    }

    /// Codex: the workspace account ID reported by the app-server.
    public static func codex(accountID: String?) -> AccountIdentity? {
        make(.codex, field: "account_id", value: accountID, strength: .strong)
    }

    /// Unified builds report the same stable ID through either CLI alias. The
    /// digest is shared, while the provider field still belongs to the reading slot.
    public static func grokBuild(userID: String?, source: ProviderID = .grok) -> AccountIdentity? {
        guard let id = make(.grok, field: "userId", value: userID, strength: .strong, caseSensitive: true) else { return nil }
        return AccountIdentity(providerID: source, strength: id.strength, digest: id.digest,
                               digestVersion: id.digestVersion)
    }

    /// Older clients report only email. Keep its existing weak digest for stored logins.
    public static func grok(email: String?) -> AccountIdentity? {
        make(.grok, field: "email", value: email, strength: .weak)
    }

    public static func cursor(email: String?) -> AccountIdentity? {
        make(.cursor, field: "email", value: email, strength: .weak)
    }

    /// Strong Grok Build IDs identify the same account across CLI home slots.
    var displayMatchKey: AccountIdentity {
        guard strength == .strong, providerID != providerID.subscriptionCardID else { return self }
        return AccountIdentity(providerID: providerID.subscriptionCardID, strength: strength,
                               digest: digest, digestVersion: digestVersion)
    }

    public static func copilot(login: String?) -> AccountIdentity? {
        make(.copilot, field: "login", value: login, strength: .weak)
    }

    /// The canonical input contains version, provider, field name, and the
    /// trimmed value. Opaque Grok Build IDs preserve case.
    /// Changing any part of it needs a new `currentDigestVersion`; the golden vectors in
    /// `AccountIdentityTests` pin it.
    private static func make(
        _ providerID: ProviderID,
        field: String,
        value: String?,
        strength: Strength,
        caseSensitive: Bool = false
    ) -> AccountIdentity? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let normalized = caseSensitive ? trimmed : trimmed.lowercased()
        let canonical = "headroom.identity.v\(currentDigestVersion)|\(providerID.raw)|\(field)|\(normalized)"
        let digest = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        return AccountIdentity(
            providerID: providerID,
            strength: strength,
            digest: digest,
            digestVersion: currentDigestVersion
        )
    }
}

/// One read of a CLI's identity metadata.
public enum AccountIdentityRead: Sendable, Equatable {
    /// The file (or status call) names an account.
    case identity(AccountIdentity, email: String?)
    /// The read succeeded and names no account, or there is no file at all.
    case absent
    /// The source is present but could not be read or decoded.
    case unreadable

    public var identity: AccountIdentity? {
        if case .identity(let identity, _) = self { return identity }
        return nil
    }

    public var email: String? {
        if case .identity(_, let email) = self { return email }
        return nil
    }
}

/// What the identity reads around one usage reading say about whose reading it is (KTD2).
public enum AccountIdentityOutcome: Sendable, Equatable {
    /// Every read agrees on one account.
    case known(AccountIdentity)
    /// Every read succeeded and none names an account.
    case absent
    /// A read failed, or two reads disagree: the login was changing. The reading is
    /// refused rather than filed under either account.
    case unreadable

    public var identity: AccountIdentity? {
        if case .known(let identity) = self { return identity }
        return nil
    }

    /// Combines the read taken before the usage read with the one taken after it.
    ///
    /// `steadyUnreadableIsAbsent: false` keeps KTD2's rule as written for a client whose
    /// account file is the one the CLI itself reads (Claude): a file present but
    /// undecodable on both sides is refused, and the scheduler's refusal bound turns the
    /// third refusal into an ordinary transient failure.
    public static func bracketing(
        before: AccountIdentityRead,
        after: AccountIdentityRead,
        steadyUnreadableIsAbsent: Bool = true
    ) -> AccountIdentityOutcome {
        switch (before, after) {
        case (.identity(let first, _), .identity(let second, _)):
            return first == second ? .known(first) : .unreadable
        case (.absent, .absent):
            return .absent
        case (.unreadable, .unreadable) where !steadyUnreadableIsAbsent:
            return .unreadable
        case (.unreadable, .unreadable):
            // A file unreadable on both sides is steadily unreadable, not a login in
            // flux: a rewrite lasts milliseconds and the reads are seconds apart. Grok's
            // own ACP path can still return good usage then, so the reading is kept under
            // no account's name (R4) rather than refused until the row goes stale (R15).
            return .absent
        default:
            return .unreadable
        }
    }
}
