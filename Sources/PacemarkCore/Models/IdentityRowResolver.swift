import Foundation

/// Desktop display override: saved labels remain intact, and an email used as the
/// title is omitted from secondary text and tooltips so it never appears twice.
public struct DesktopAccountIdentity: Equatable, Sendable {
    public let title: String
    public let email: String?
    public let showsPersistentEmail: Bool
    public let isEmailTitle: Bool

    public init(title: String, email: String?, showsPersistentEmail: Bool, usesEmailAsName: Bool) {
        let address = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesAddress = usesEmailAsName && address?.isEmpty == false
        self.title = usesAddress ? (address ?? title) : title
        self.email = usesAddress ? nil : email
        self.showsPersistentEmail = !usesAddress && showsPersistentEmail
        self.isEmailTitle = usesAddress
    }
}

public extension ProviderAccount {
    var hasCodexSourceName: Bool {
        providerID == .codex && (isBuiltIn || borrowedHome?.source.isT3 == true)
    }

    var editableAccountName: String {
        providerID == .codex && isBuiltIn && label == Self.builtInDefaultLabel ? "CLI" : label
    }

    var settingsAccountName: String {
        guard providerID == .codex, let source = borrowedHome?.source, source.isT3 else { return editableAccountName }
        return source.accountNameIncludingSource(label)
    }

    var compactAccountName: String {
        guard providerID == .codex, let source = borrowedHome?.source, source.isT3 else { return editableAccountName }
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "local", "default", "codex", "cli", "main", "default cli": return source.accountNameIncludingSource(label)
        default: return label
        }
    }
}

public extension BorrowedHomeSource {
    func accountNameIncludingSource(_ name: String, folderSourceName: String = "Folder") -> String {
        let suffix = " (\(isT3 ? "T3 Code" : folderSourceName))"
        return name.hasSuffix(suffix) ? name : name + suffix
    }
}

/// Whether every provider card should use account identity rows. The decision is
/// surface-wide: one provider with multiple visible accounts flips every card (KTD9).
public func surfaceUsesAccountRows(
    accountsByProvider: [ProviderID: [ProviderAccount]]
) -> Bool {
    accountsByProvider.values.contains { $0.count > 1 }
}

/// The title for one account identity row. A lone default label is implementation
/// detail, so it reads as the provider name; multi-account rows keep their labels
/// because those labels identify distinct CLI config homes (KTD10).
public func rowTitle(
    for account: ProviderAccount,
    in providerAccounts: [ProviderAccount],
    providerDisplayName: String
) -> String {
    if account.hasCodexSourceName { return account.compactAccountName }
    let visibleAccounts = providerAccounts.lazy.filter { $0.providerID == account.providerID }
    guard visibleAccounts.prefix(2).count == 1,
          ProviderAccount.isDefaultLabel(account.label)
    else {
        return account.label
    }
    return providerDisplayName
}

/// Eligibility for a persistent email. The view remains responsible for suppressing
/// both email and tooltip when its snapshot carries no address (KTD11).
///
/// `emailsByKey` carries each visible account's captured address. When two rows of one
/// provider report the same address, both show it: a custom label names a config home,
/// not a login, so an external switcher (or a re-login) can move the built-in row onto
/// the same account as another row while its label still reads as the old one. Showing
/// the address is the only on-screen tell in the popover; the Settings duplicate badge
/// is not visible there.
public func showsPersistentEmail(
    for account: ProviderAccount,
    in providerAccounts: [ProviderAccount],
    emailsByKey: [AccountKey: String] = [:]
) -> Bool {
    let visibleAccounts = providerAccounts.lazy.filter { $0.providerID == account.providerID }
    if visibleAccounts.prefix(2).count > 1,
       ProviderAccount.isDefaultLabel(account.label) {
        return true
    }
    if let email = AccountEmail.normalized(emailsByKey[account.key]),
       visibleAccounts.contains(where: { candidate in
           candidate.key != account.key
               && AccountEmail.normalized(emailsByKey[candidate.key]) == email
       }) {
        return true
    }
    return visibleAccounts.contains { candidate in
        candidate.key != account.key
            && candidate.label.compare(account.label, options: .caseInsensitive) == .orderedSame
    }
}
