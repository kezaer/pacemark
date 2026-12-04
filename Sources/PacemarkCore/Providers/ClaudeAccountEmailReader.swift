/// Optional identity evidence accompanying a Claude usage capture.
public protocol ClaudeAccountEmailReading: Sendable {
    func readAccountIdentity() -> AccountIdentityRead
}

/// Flags Claude accounts whose config homes are signed in to the **same upstream
/// Claude login**. Detection only — Pacemark never merges or removes rows on its own
/// (a user may keep two homes on one subscription deliberately); the settings UI
/// badges the duplicate so the user can decide which record to keep. The key is the
/// default-login identity (`AccountIdentity.claude`), so the badge and the default-login records can never
/// disagree about whether two homes hold one account — never the email.
public struct ClaudeDuplicateLoginDetector: Sendable {
    private let readIdentity: @Sendable (AccountID) -> AccountIdentity?

    public init(readIdentity: @escaping @Sendable (AccountID) -> AccountIdentity?) {
        self.readIdentity = readIdentity
    }

    /// For each Claude account signed in to the same upstream login as an earlier row,
    /// the earlier row's label ("Same login as Main"). Registry order decides which
    /// row counts as the original. Unreadable identity fails safe to "no claim".
    ///
    /// `mergedAway` is the display list's merge map: a built-in row the one-row merge hides
    /// (default-login plan U10, KTD11). Its row is not shown, and the row it merged into
    /// already stands for both, so it is neither badged nor named as an original; its identity
    /// is skipped.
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
