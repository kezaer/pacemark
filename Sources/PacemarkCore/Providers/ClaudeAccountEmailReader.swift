import Foundation

/// The email a Claude account is signed in as. Injected so the provider can be tested
/// against fixture JSON instead of a real `.claude.json`.
public protocol ClaudeAccountEmailReading: Sendable {
    /// The account email, or nil when the file is absent, unreadable, or carries no
    /// `oauthAccount.emailAddress`. Never throws: identity is display context, and a
    /// missing email must never downgrade an otherwise good usage capture (KTD7).
    func readAccountEmail() -> String?
    /// The account file as identity evidence (default-login plan, KTD1/KTD2), with the
    /// email from the same read. A missing file, or one with no `oauthAccount` block
    /// (signed out, gate V1), is `.absent`; a file that is present but cannot be read or
    /// decoded is `.unreadable`. Never throws.
    func readAccountIdentity() -> AccountIdentityRead
    /// The subscription tier the CLI recorded in the same account block ("Max", "Pro"),
    /// or nil when the file is absent, unreadable or names no tier Pacemark knows. Never
    /// throws. Only the plan chip uses it, and only when the usage report names no tier.
    func readPlanLabel() -> String?
}

extension ClaudeAccountEmailReading {
    public func readPlanLabel() -> String? { nil }
}

/// Decodes **only** `oauthAccount.emailAddress`, `oauthAccount.accountUuid`,
/// `oauthAccount.organizationUuid`, `oauthAccount.organizationType` (the plan name, a
/// non-secret label such as `claude_max`) and `oauthAccount.organizationRateLimitTier`
/// (its usage multiple, such as `default_claude_max_5x`) out of `.claude.json`. The typed decoder ignores
/// all other fields.
public enum ClaudeAccountBlob {
    /// One field, read on its own so a wrong-typed neighbour cannot make the whole block
    /// unreadable (an unreadable block refuses every reading, KTD2).
    private enum Field: Equatable {
        /// The key is missing or JSON null.
        case none
        case string(String)
        /// Present but not a string.
        case wrongType

        var string: String? {
            if case .string(let value) = self { return value }
            return nil
        }
    }

    private struct Root: Decodable {
        struct OAuthAccount: Decodable {
            let emailAddress: Field
            let accountUuid: Field
            let organizationUuid: Field
            let organizationType: Field
            let organizationRateLimitTier: Field

            private enum CodingKeys: String, CodingKey {
                case emailAddress, accountUuid, organizationUuid, organizationType, organizationRateLimitTier
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                emailAddress = Self.field(container, .emailAddress)
                accountUuid = Self.field(container, .accountUuid)
                organizationUuid = Self.field(container, .organizationUuid)
                organizationType = Self.field(container, .organizationType)
                organizationRateLimitTier = Self.field(container, .organizationRateLimitTier)
            }

            private static func field(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Field {
                guard container.contains(key), (try? container.decodeNil(forKey: key)) == false else { return .none }
                guard let value = try? container.decode(String.self, forKey: key) else { return .wrongType }
                return .string(value)
            }
        }

        let oauthAccount: OAuthAccount?

        private enum CodingKeys: String, CodingKey { case oauthAccount }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // A block that is not an object names no account; it is not a broken file.
            oauthAccount = try? container.decodeIfPresent(OAuthAccount.self, forKey: .oauthAccount)
        }
    }

    /// The file's account as identity evidence (KTD1). Only data that is not a JSON
    /// object is `.unreadable`. No `oauthAccount` block, ids that are not UUIDs, or an
    /// id field that is not a string is `.absent`. A missing or null `organizationUuid`
    /// is "no organization", but one that is present and not a string is `.absent`, never
    /// "no organization": that would be another identity from the account's true one.
    public static func identityRead(in data: Data) -> AccountIdentityRead {
        guard let root = decode(data) else { return .unreadable }
        guard let account = root.oauthAccount,
              account.organizationUuid != .wrongType,
              let identity = AccountIdentity.claude(
                  accountUUID: account.accountUuid.string,
                  organizationUUID: account.organizationUuid.string
              )
        else { return .absent }
        return .identity(identity, email: AccountEmail.normalized(account.emailAddress.string))
    }

    public static func email(in data: Data) -> String? {
        AccountEmail.normalized(decode(data)?.oauthAccount?.emailAddress.string)
    }

    /// The plan chip text for `oauthAccount.organizationType` (`claude_max` → "Max"). The
    /// official CLI's print-mode `/usage` report names no tier, so this is where the chip
    /// reads it. An unknown or missing type is nil: a new plan hides the chip rather than
    /// showing a raw identifier.
    public static func planLabel(in data: Data) -> String? {
        let account = decode(data)?.oauthAccount
        return planLabel(forOrganizationType: account?.organizationType.string,
                         rateLimitTier: account?.organizationRateLimitTier.string)
    }

    /// Max comes in usage multiples. The rate-limit tier names it (`default_claude_max_20x`),
    /// so the chip reads "Max 20x" in the same form the CLI's own banner prints.
    static func planLabel(forOrganizationType type: String?, rateLimitTier: String?) -> String? {
        guard let plan = planLabel(forOrganizationType: type) else { return nil }
        guard plan == "Max", let tier = rateLimitTier?.lowercased(),
              let match = tier.firstMatch(of: /claude_max_(\d{1,2})x$/) else { return plan }
        return "Max \(match.1)x"
    }

    static func planLabel(forOrganizationType type: String?) -> String? {
        guard var key = type?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if key.hasPrefix("claude_") { key.removeFirst("claude_".count) }
        return switch key {
        case "max": "Max"
        case "pro": "Pro"
        case "team": "Team"
        case "enterprise": "Enterprise"
        case "free": "Free"
        default: nil
        }
    }

    private static func decode(_ data: Data) -> Root? {
        try? JSONDecoder().decode(Root.self, from: data)
    }
}

/// Production reader for the account file the official `claude` CLI writes.
///
/// `.claude.json` sits at the *root* of the CLI's config home — `~/.claude.json` for the
/// built-in account (home root, **not** inside `~/.claude/`), and
/// `<CLAUDE_CONFIG_DIR>/.claude.json` for an extra account, the same directory the probe
/// points the CLI at. Read-only, like every other Claude path here: the official client
/// owns the file, Pacemark only looks at the named `oauthAccount` fields of it.
public struct ClaudeAccountEmailFileReader: ClaudeAccountEmailReading {
    private let path: URL
    private let readData: @Sendable (URL) throws -> Data

    // Tests supply their own metadata bytes or filesystem error.
    init(path: URL, readData: @escaping @Sendable (URL) throws -> Data) {
        self.path = path
        self.readData = readData
    }

    /// Resolve only the official account metadata file for the selected CLI home.
    public init(configDirectory: URL?, userHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(path: Self.accountFileURL(configDirectory: configDirectory, userHome: userHome)) { url in
            let metadata = url.resolvingSymlinksInPath()
            guard metadata.lastPathComponent == ".claude.json" else {
                throw CocoaError(.fileReadNoPermission)
            }
            return try Data(contentsOf: metadata)
        }
    }

    public static func accountFileURL(
        configDirectory: URL?,
        userHome: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        (configDirectory ?? userHome).appendingPathComponent(".claude.json")
    }

    /// The reader for one account id, resolved the same way the probe resolves
    /// `CLAUDE_CONFIG_DIR`: `.primary` is the user's own CLI login, anything else is that
    /// account's Pacemark-owned config home. Lets `ClaudeProvider` default correctly for
    /// both without the composition root threading a path through.
    public static func forAccount(_ accountID: AccountID) -> ClaudeAccountEmailFileReader {
        ClaudeAccountEmailFileReader(
            configDirectory: accountID == .primary
                ? nil
                : AccountStorage.claudeConfigDirectoryURL(forClaudeAccountID: accountID)
        )
    }

    /// Test seam: the resolved file path, so routing can be asserted without a filesystem.
    var accountFilePath: String { path.path }

    public func readAccountEmail() -> String? {
        guard let data = try? readData(path) else { return nil }
        return ClaudeAccountBlob.email(in: data)
    }

    public func readPlanLabel() -> String? {
        guard let data = try? readData(path) else { return nil }
        return ClaudeAccountBlob.planLabel(in: data)
    }

    /// One read of the file: identity and email together (KTD2).
    public func readAccountIdentity() -> AccountIdentityRead {
        let data: Data
        do {
            data = try readData(path)
        } catch {
            return Self.isMissingFile(error) ? .absent : .unreadable
        }
        return ClaudeAccountBlob.identityRead(in: data)
    }

    /// The file this reader opens: `~/.claude.json` for the built-in account,
    /// `<CLAUDE_CONFIG_DIR>/.claude.json` for an extra.
    public var accountFile: URL { path }

    /// A config home the CLI has not written yet is "no account", not a read failure.
    static func isMissingFile(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError,
           cocoa.code == .fileReadNoSuchFile || cocoa.code == .fileNoSuchFile {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .ENOENT { return true }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) { return true }
        if ns.domain == NSCocoaErrorDomain,
           ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError {
            return true
        }
        return false
    }
}

/// Flags Claude accounts whose config homes are signed in to the **same upstream
/// Claude login**. Detection only — Pacemark never merges or removes rows on its own
/// (a user may keep two homes on one subscription deliberately); the settings UI
/// badges the duplicate so the user can decide which record to keep. The key is the
/// default-login identity (`AccountIdentity.claude`: `accountUuid` plus
/// `organizationUuid`, KTD1), so the badge and the default-login records can never
/// disagree about whether two homes hold one account — never the email.
public struct ClaudeDuplicateLoginDetector: Sendable {
    private let readIdentity: @Sendable (AccountID) -> AccountIdentity?

    public init(
        readIdentity: @escaping @Sendable (AccountID) -> AccountIdentity? = {
            ClaudeAccountEmailFileReader.forAccount($0).readAccountIdentity().identity
        }
    ) {
        self.readIdentity = readIdentity
    }

    /// For each Claude account signed in to the same upstream login as an earlier row,
    /// the earlier row's label ("Same login as Main"). Registry order decides which
    /// row counts as the original. Unreadable identity fails safe to "no claim".
    ///
    /// `mergedAway` is the display list's merge map: a built-in row the one-row merge hides
    /// (default-login plan U10, KTD11). Its row is not shown, and the row it merged into
    /// already stands for both, so it is neither badged nor named as an original; its file
    /// is not read.
    public func duplicateLabels(
        for accounts: [ProviderAccount],
        mergedAway: [AccountKey: AccountKey] = [:]
    ) -> [AccountKey: String] {
        var firstLabelByDigest: [String: String] = [:]
        var duplicates: [AccountKey: String] = [:]
        for account in accounts where account.providerID == .claude && mergedAway[account.key] == nil {
            guard let identity = readIdentity(account.id), identity.providerID == .claude else { continue }
            if let original = firstLabelByDigest[identity.digest] {
                duplicates[account.key] = original
            } else {
                firstLabelByDigest[identity.digest] = account.label
            }
        }
        return duplicates
    }
}
