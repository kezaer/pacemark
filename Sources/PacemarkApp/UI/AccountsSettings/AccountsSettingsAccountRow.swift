#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import PacemarkCore

extension AccountsSettingsTile {

    func accountRow(
        _ row: DisplayAccount,
        capability: CapabilityRecoveryPresentation?,
        presentation: AccountsSettingsInteractions.ProviderGroupPresentation
    ) -> some View {
        let account = row.account
        // A remembered row is never probed: no sign-in, retry or recovery action (R12).
        let offersRecovery = row.kind.offersRetry
        let snapshot = store.appDisplaySnapshot(for: account.key)
        let removalState = store.accountRemovalStates[account.key]
        let setupState = SetupSessions.state(for: account)
        let status = AccountStatus(row: row, snapshot: snapshot, store: store)
        let health = status.health
        let accountCapability = health.needsSignIn || status.isSetupState ? nil : capability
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
        let email = accountEmail(from: snapshot)
        let source = accountSource(for: row)
        let grokBuildSources = store.grokBuildDefaultSources(for: row)
        let plan = PlanLabelPresentation.displayName(snapshot.planLabel, provider: account.providerID)
        let showsStatus = !presentation.hidesAccountStatus(isSetupState: status.isSetupState)
            && (health != .live || capabilityRow != .standard)
        return VStack(alignment: .leading, spacing: PDS.Space.xs) {
            AccountsColumns {
                HStack(spacing: PDS.Space.xs) {
                    MenuBarMeterGlyph(
                        meter: store.popoverMeter(for: row, at: fixtureDate ?? Date(), snapshot: snapshot),
                        tuning: .defaults
                    )
                    accountIdentity(
                        row, email: email, path: email == nil && grokBuildSources.count < 2 ? source.path : nil
                    )
                }
            } source: {
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    if account.providerID == .codex {
                        codexSourceLabel(for: row)
                    } else if !grokBuildSources.isEmpty {
                        ForEach(grokBuildSources, id: \.key) { client in
                            if let name = client.providerID.grokBuildSourceName {
                                Text(name).font(PDS.Typography.body)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("accounts.row.source")
                                    .pdsSettingsTableCellColumn("\(row.key).source")
                            }
                        }
                    } else {
                        Text(source.kind.rowLabel).font(PDS.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("accounts.row.source")
                            .pdsSettingsTableCellColumn("\(row.key).source")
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
                lastReadCell(row, snapshot: snapshot, health: health,
                             hidesStatus: presentation.hidesAccountStatus(isSetupState: status.isSetupState))
            } actions: {
                accountMenu(row, source: source.kind, setupState: setupState, reading: snapshot.readingHealth,
                            grokBuildSources: grokBuildSources)
            }
            if !row.isRemembered, showsStatus || status.isSetupState || recoveryActions != nil {
                AccountRecoveryLine {
                    if showsStatus {
                        accountStatusLabel(capabilityRow, status: status, account: account)
                    }
                } actions: {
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
            return (home.source.isT3 ? .t3Code : .externalCLI, home.path.abbreviated(userHome: NSHomeDirectory()))
        }
        if row.isRemembered { return (.existingCLI, nil) }
        if !account.isBuiltIn {
            let path = AccountStorage.accountDirectoryURL(for: account).path
            return (.separateLogin, store.codexFolderPath(for: account) ?? (path as NSString).abbreviatingWithTildeInPath)
        }
        let kind = t3Sources.builtInSource(for: account.providerID, in: store)
        if account.providerID == .antigravity, kind == .t3Code {
            return (kind, nil)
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
                    .pdsSettingsTableCellColumn("\(row.key).identity")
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PDS.Space.xs) {
                    badges(row: row, offInT3: offInT3, primary: primary)
                }
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    badges(row: row, offInT3: offInT3, primary: primary)
                }
            }
        }
    }

    @ViewBuilder private func badges(row: DisplayAccount, offInT3: Bool, primary: Bool) -> some View {
        if offInT3 {
            PDSChip(text: "Off in T3").fixedSize()
                .help("Off in T3 Code. Pacemark still reads this login.")
                .accessibilityIdentifier("accounts.row.badge")
        }
        if row.isRemembered {
            LedgerChip(text: "Remembered", compact: true).fixedSize()
                .pdsSettingsTableCellColumn("\(row.key).remembered")
                .accessibilityIdentifier("accounts.row.badge")
        } else if primary {
            LedgerChip(text: "Main", compact: true).fixedSize()
                .accessibilityIdentifier("accounts.row.badge")
        }
    }

    private func editableAccountName(_ row: DisplayAccount, name: String) -> some View {
        let account = row.account
        let label = labelBinding(for: account)
        let isFocused = focusedLabel == account.key
        let isHighlighted = isFocused || hoveredLabel == account.key
        let title = label.wrappedValue.isEmpty ? "Account name" : label.wrappedValue
        let tooltip = AccountNameEditorChrome.tooltip(title)
        // Reserve the wrapped display height while keeping a single-line editor and Return to save.
        return AccountsRowName(title, tooltip: tooltip, isPlaceholder: label.wrappedValue.isEmpty)
            .pdsSettingsTableCellColumn("\(row.key).identity")
            .contentShape(Rectangle())
            .onTapGesture { focusedLabel = account.key }
            .opacity(isFocused ? 0 : 1)
            .accessibilityHidden(true)
            .pdsColumnGuide("accounts.displayName")
            .padding(.trailing, PDS.Space.xs)
            .overlay(alignment: .topLeading) {
                TextField("Account name", text: label, prompt: accountNamePrompt(visible: isFocused))
                    .textFieldStyle(.plain)
                    .font(PopoverLedgerType.name)
                    .foregroundStyle(isFocused ? PDS.Ink.ink : Color.clear)
                    .focused($focusedLabel, equals: account.key)
                    .onSubmit { commitLabel(for: row); focusedLabel = nil }
                    .help(tooltip)
                    .accessibilityLabel("Account name for \(name)")
            }
            .background(Color.primary.opacity(isHighlighted ? AccountNameEditorChrome.highlight : 0),
                        in: RoundedRectangle(cornerRadius: AccountNameEditorChrome.radius))
            .onHover { hovering in
                hoveredLabel = hovering ? account.key : (hoveredLabel == account.key ? nil : hoveredLabel)
            }
            .accountsCell("nameEditor")
    }

    @ViewBuilder
    private func lastReadCell(
        _ row: DisplayAccount, snapshot: UsageSnapshot, health: AccountHealth, hidesStatus: Bool
    ) -> some View {
        if !hidesStatus, health.showsLastReadStatus {
            LedgerChip(text: health.shortLabel, outlined: true)
                .fixedSize()
                .accessibilityIdentifier("accounts.row.lastReadChip")
                .pdsSettingsTableCellColumn("\(row.key).lastRead")
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let readAt = row.isRemembered ? row.lastReadAt : snapshot.capturedAt
                if let label = Countdown.updatedLabel(capturedAt: readAt, now: fixtureDate ?? context.date) {
                    Text(label)
                        .font(PopoverLedgerType.countdown)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(row.isRemembered ? AccountsSettingsInteractions.rememberedStatusHelp : "Last successful reading")
                        .pdsSettingsTableCellColumn("\(row.key).lastRead")
                        .accessibilityIdentifier("accounts.row.receipt")
                } else {
                    PDSBlankCell("Not read yet")
                }
            }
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
