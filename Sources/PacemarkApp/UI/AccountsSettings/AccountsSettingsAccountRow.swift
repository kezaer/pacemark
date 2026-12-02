#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import PacemarkCore

extension AccountsSettingsTile {
    func accountRow(
        _ row: DisplayAccount,
        lastReadAt: Date?,
        capability: CapabilityRecoveryPresentation?,
        presentation: AccountsSettingsInteractions.ProviderGroupPresentation
    ) -> some View {
        let account = row.account
        // A remembered row is never probed: no sign-in, retry or recovery action (R12).
        let offersRecovery = row.kind.offersRetry
        let snapshot = store.snapshot(for: account.key)
        let removalState = store.accountRemovalStates[account.key]
        let setupState = SetupSessions.state(for: account)
        let setupFailure = SetupSessions.failureMessage(for: account)
        let accountCapability = snapshot.freshness.signInOutcome == nil ? capability : nil
        let capabilityRow = AccountsSettingsInteractions.capabilityRowPresentation(
            snapshot: snapshot,
            capability: accountCapability
        )
        // R11: fetch-recovery ("Check Again", "Install…", "Reconnect…") is fetch state,
        // so it goes with the status text while the provider is off; the plain sign-in
        // affordance below is management and stays.
        let recoveryActions = presentation.hidesFetchRecovery || !offersRecovery
            ? nil
            : settingsRecoveryActions(
                snapshot: snapshot,
                account: account,
                setupState: setupState
            )
        let status = AccountStatus(
            snapshot: snapshot,
            waiting: isWaitingForSetup(account),
            blocked: {
                if case .blockedByProviderLogin = setupState { return true }
                return false
            }(),
            blockedByOpenHandoff: setupState == .blockedByOpenHandoff,
            setupFailed: setupFailure != nil,
            removalState: removalState
        )
        let email = accountEmail(from: snapshot)
        // R2C6: the row prints the *popover's* sentence for this state ("Sign in with the
        // official Claude CLI") rather than a Settings-only "Needs sign-in". One act, one
        // wording — and read from Core's `ProviderSetupOutcome`, never duplicated here.
        let setupSentence: String? = {
            guard case .stale(let reason) = snapshot.freshness else { return nil }
            return presentedSetupOutcome(for: reason, providerID: account.providerID)?.recoveryPresentation(for: account).status
        }()
        let source = accountSource(for: row)
        let plan = PlanLabelPresentation.displayName(snapshot.exportedPlanLabel, provider: account.providerID)
        let showsStatus = !presentation.hidesAccountStatus(isSetupState: status.isSetupState)
            && (status != .connected || capabilityRow != .standard)
        return VStack(alignment: .leading, spacing: PDS.Space.xs) {
            AccountsColumns {
                HStack(spacing: PDS.Space.xs) {
                    MenuBarMeterGlyph(meter: store.popoverMeter(for: row, at: fixtureDate ?? Date()), tuning: .defaults)
                    accountIdentity(row, email: email, path: email == nil ? source.path : nil)
                }
            } source: {
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    if account.providerID == .codex {
                        codexSourceLabel(for: row)
                    } else {
                        Text(source.kind.rowLabel).font(PDS.Typography.body)
                            .accessibilityIdentifier("accounts.row.source")
                    }
                    if let plan {
                        ViewThatFits(in: .horizontal) {
                            LedgerChip(text: plan).fixedSize()
                            Text(plan)
                                .font(PDS.Typography.chipNumber)
                                .foregroundStyle(PDS.Ink.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .help(plan)
                        .accessibilityIdentifier("accounts.row.badge")
                    }
                    if let version = store.observedCLIVersions[row.key] {
                        Text(version).font(PopoverLedgerType.countdown)
                            .foregroundStyle(PDS.Ink.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(version)
                            .accessibilityIdentifier("accounts.row.receipt")
                    }
                }
            } lastRead: {
                lastReadCell(row, snapshot: snapshot, lastReadAt: lastReadAt, status: status,
                             hidesStatus: presentation.hidesAccountStatus(isSetupState: status.isSetupState))
            } actions: {
                accountMenu(row, source: source.kind, setupState: setupState)
            }
            if !row.isRemembered, showsStatus || status.isSetupState || recoveryActions != nil {
                HStack(spacing: PDS.Space.xs) {
                    if showsStatus {
                        accountStatus(
                            capabilityRow, status: status, setupFailure: setupFailure,
                            setupSentence: setupSentence, account: account
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("accounts.row.secondary")
                    }
                    Spacer(minLength: 4)
                    if removalState == nil, accountCapability == nil {
                        recoveryButtons(
                            for: account, status: status, setupState: setupState,
                            recoveryActions: recoveryActions
                        )
                    }
                    removalRecovery(for: row, removalState: removalState, setupState: setupState)
                }
            }
        }
        .frame(minHeight: 30)
        .padding(.vertical, PDS.Space.xs)
        .opacity(presentation.dimsAccountRows && !status.isSetupState ? 0.62 : 1)
        .disabled(removalState == .removing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("accounts.trackedRow")
        .onAppear { SetupSessions.announceFailureIfNeeded(for: account) }
        .onChange(of: setupState) {
            SetupSessions.announceFailureIfNeeded(for: account)
        }
    }

    private func accountSource(for row: DisplayAccount) -> (kind: AccountSourceKind, path: String?) {
        let account = row.account
        if let home = account.borrowedHome {
            return (home.source.isT3 ? .t3Code : .externalCLI, store.codexFolderPath(for: account))
        }
        if row.isRemembered { return (.existingCLI, nil) }
        if !account.isBuiltIn {
            let path = AccountStorage.accountDirectoryURL(for: account).path
            return (.separateLogin, (path as NSString).abbreviatingWithTildeInPath)
        }
        let kind = t3Sources.builtInSource(for: account.providerID, in: store)
        if account.providerID == .antigravity, kind == .t3Code {
            return (kind, t3Sources.antigravityPath)
        }
        return (kind, store.codexFolderPath(for: account)
            ?? AccountsSettingsInteractions.defaultCLIPath(for: account.providerID))
    }

    private func metadataText(_ value: String) -> some View {
        Text(value)
            .font(PDS.Typography.secondary)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .help(value)
            .accessibilityIdentifier("accounts.row.secondary")
    }

    private func accountIdentity(
        _ row: DisplayAccount, email: String?, path: String?
    ) -> some View {
        let account = row.account
        let name = store.accountSettingsName(for: account)
        let showsEmailAsName = store.useEmailAsAccountName && email != nil && !account.hasCodexSourceName
        return VStack(alignment: .leading, spacing: PDS.Space.xs) {
            if showsEmailAsName, let email {
                AccountsRowName(email)
            } else {
                editableAccountName(row, name: name)
            }
            accountBadges(row)
            if !showsEmailAsName, let email { metadataText(email) }
            if let path {
                Text(path)
                    .font(PDS.Typography.numberSmall)
                    .foregroundStyle(PDS.Ink.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(path)
                    .accessibilityIdentifier("accounts.row.path")
            }
            if let original = duplicateLoginLabels[account.key] {
                metadataText("Same login as \(original)")
            }
        }
    }

    @ViewBuilder
    private func accountBadges(_ row: DisplayAccount) -> some View {
        let account = row.account
        let offInT3 = account.providerID == .codex && store.codexHomesDisabledInT3.contains(account.id)
        let primary = store.displayPrimaryKey(for: account.providerID) == account.key && account.label != "Main"
        if offInT3 || row.isRemembered || primary {
            HStack(spacing: PDS.Space.xs) {
                if offInT3 {
                    PDSChip(text: "Off in T3").fixedSize()
                        .help("Off in T3 Code. Pacemark still reads this login.")
                        .accessibilityIdentifier("accounts.row.badge")
                }
                if row.isRemembered {
                    LedgerChip(text: "Remembered", compact: true).fixedSize()
                        .accessibilityIdentifier("accounts.row.badge")
                } else if primary {
                    LedgerChip(text: "Main", compact: true).fixedSize()
                        .accessibilityIdentifier("accounts.row.badge")
                }
            }
        }
    }

    private func editableAccountName(_ row: DisplayAccount, name: String) -> some View {
        let account = row.account
        let label = labelBinding(for: account)
        let isFocused = focusedLabel == account.key
        let isHighlighted = isFocused || hoveredLabel == account.key
        let title = label.wrappedValue.isEmpty ? "Account name" : label.wrappedValue
        // Reserve the wrapped display height while keeping a single-line editor and Return to save.
        return AccountsRowName(title)
            .padding(.trailing, PDS.Space.xs)
            .contentShape(Rectangle())
            .onTapGesture { focusedLabel = account.key }
            .opacity(isFocused ? 0 : 1)
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                TextField("Account name", text: label, prompt: Text("Account name")
                    .foregroundStyle(isFocused ? PDS.Ink.inkSecondary : Color.clear))
                    .textFieldStyle(.plain)
                    .font(PopoverLedgerType.name)
                    .foregroundStyle(isFocused ? PDS.Ink.ink : Color.clear)
                    .focused($focusedLabel, equals: account.key)
                    .onSubmit { commitLabel(for: row); focusedLabel = nil }
                    .help("\(title)\nClick to rename this account")
                    .accessibilityLabel("Account name for \(name)")
            }
            .background(Color.primary.opacity(isHighlighted ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 4))
            .onHover { hovering in
                hoveredLabel = hovering ? account.key : (hoveredLabel == account.key ? nil : hoveredLabel)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("accounts.row.nameEditor")
    }

    @ViewBuilder
    private func lastReadCell(
        _ row: DisplayAccount, snapshot: UsageSnapshot, lastReadAt: Date?, status: AccountStatus, hidesStatus: Bool
    ) -> some View {
        if !row.isRemembered, !hidesStatus, status == .stale || status == .needsSignIn {
            LedgerChip(text: lastReadStatus(snapshot.freshness, status: status), outlined: true)
                .fixedSize()
                .accessibilityIdentifier("accounts.row.badge")
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let readAt = row.isRemembered ? lastReadAt : snapshot.capturedAt
                if let label = Countdown.updatedLabel(capturedAt: readAt, now: fixtureDate ?? context.date) {
                    Text(label)
                        .font(PopoverLedgerType.countdown)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                        .lineLimit(1)
                        .help(row.isRemembered ? AccountsSettingsInteractions.rememberedStatusHelp : "Last successful reading")
                        .accessibilityIdentifier("accounts.row.receipt")
                } else {
                    PDSBlankCell("Not read yet")
                }
            }
        }
    }

    private func lastReadStatus(_ freshness: Freshness, status: AccountStatus) -> String {
        if status == .stale { return "Stale" }
        switch freshness {
        case .stale(.notLoggedIn), .stale(.needsReauth): return "Signed out"
        default: return "Needs action"
        }
    }

    /// Nil for an account with no known address yet — a row can render before its first
    /// poll (or from a source without the claim), so the line collapses rather than
    /// holding a placeholder. Non-nil, not `.live`, is the gate: a stale row keeps the
    /// last-known address, which is exactly when "which login is this?" gets asked.
    private func accountEmail(from snapshot: UsageSnapshot) -> String? {
        guard let email = snapshot.accountEmail, !email.isEmpty else { return nil }
        return email
    }
    private func isWaitingForSetup(_ account: ProviderAccount) -> Bool {
        SetupSessions.isWaiting(for: account)
    }
}

private extension AccountSourceKind {
    var rowLabel: String {
        switch self {
        case .t3Code: "T3 Code"
        case .existingCLI, .externalCLI: "CLI"
        case .separateLogin: "Separate"
        }
    }
}
