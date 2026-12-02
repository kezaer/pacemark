/// Settings copy that more than one pane prints, so the two can never drift into two
/// wordings of one rule.
public enum SettingsCopy {
    public static let turnedOffInAccounts = "Turned off in Accounts"

    /// R2B1/PB9: one constant for the "off" consequence, shown as an Accounts help line and
    /// as the Menu Bar pane's Off-tag tooltip. No trailing stop — it is a label, not prose,
    /// and the two sites used to disagree on exactly that.
    public static let providerOffNotice = "Not read while this provider is off"

    /// The same notice as a clause after the Menu Bar pane's "Off" tag, derived rather than
    /// retyped so VoiceOver and the tooltip stay one sentence.
    public static let providerOffAccessibilityLabel =
        "Off: " + providerOffNotice.prefix(1).lowercased() + providerOffNotice.dropFirst()

    /// KTD21 (OpenCode plan): one OpenCode home sees only the Console workspace its client has
    /// active. Visible help under the OpenCode group in Settings › Accounts, and the planned
    /// tooltip on the no-Go row; one constant so the two never drift.
    public static let opencodeWorkspaceScope = "OpenCode reports only the active Console workspace"

    /// D7/AE7 (OpenCode plan): the built-in sign-in warning, printed by the popover and
    /// Settings. U12 (b): a Console login adds an OAuth credential and makes it the active
    /// one; a stored API key is kept. KTD10: a user who moved OpenCode's data with XDG
    /// variables has a Terminal that reads elsewhere, so the Terminal claim stays "normally".
    public static let opencodeBuiltInSignInWarning = "This adds an OpenCode Console login to the default OpenCode setup on this Mac, which Terminal normally uses too, and makes it the active login. A saved API key stays saved. To track a different Console account without changing this one, add it as a separate account."

    /// KTD11: upstream's logout asks in Terminal which login to remove and removes only that one.
    public static let opencodeBuiltInResetWarning = "OpenCode asks in Terminal which login to sign out, then signs in to Console again. This changes the default OpenCode setup on this Mac, which Terminal normally uses too. Only the login you pick is removed. To track a different Console account instead, add it as a separate account."
}
