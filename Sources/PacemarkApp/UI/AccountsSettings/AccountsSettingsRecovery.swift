#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

@MainActor
func settingsRecoveryActions(
    snapshot: UsageSnapshot,
    account: ProviderAccount,
    setupState: SetupSessionState
) -> AccountsSettingsInteractions.RecoveryRowActions? {
    guard setupHandoffRefusalMessage(for: setupState) == nil else { return nil }
    // R13/KTD12 (2026-09-19 sign-in plan): the row rendered Sign In *and* Check Now all
    // through a handoff, because `recoveryButtons` is gated on this being non-nil. While
    // the session owns its own controls — waiting, confirming, the timeout, a too-old CLI
    // — the outcome's fetch-recovery pair is suppressed the way a refusal already does.
    guard setupRowRecovery(for: setupState) == .outcomeRecovery else { return nil }
    return AccountsSettingsInteractions.recoveryRowActions(
        snapshot: snapshot,
        account: account
    )
}

extension AccountsSettingsTile {
    func accountStatusLabel(
        _ capabilityRow: AccountsSettingsInteractions.CapabilityRowPresentation,
        status: AccountStatus,
        account: ProviderAccount
    ) -> some View {
        statusLabel(status.health, provider: account.providerID, text: Self.accountStatus(
            capabilityRow, status: status, account: account
        ))
    }

    static func accountStatus(
        _ capabilityRow: AccountsSettingsInteractions.CapabilityRowPresentation,
        status: AccountStatus,
        account: ProviderAccount
    ) -> String? {
        switch status.health {
        case .pending(.setup):
            return SetupSessions.waitingPhase(for: account)?.copy.title ?? status.health.shortLabel
        case .needsAction(.setupFailed):
            return SetupSessions.failureMessage(for: account) ?? status.health.sentence(for: account.providerID)
        case .needsAction(.capability) where capabilityRow == .waitingForClaudeCode:
            return SetupSessionCopy.waitingForClaudeCode
        case .live:
            return capabilityRow == .retainedUsage ? AccountHealth.lastReadingLabel : nil
        case .remembered:
            return nil
        case .transientStale:
            return status.health.shortLabel
        default:
            return status.health.sentence(for: account.providerID)
        }
    }

    @ViewBuilder func recoveryButtons(
        for account: ProviderAccount,
        status: AccountStatus,
        setupState: SetupSessionState,
        recoveryActions: AccountsSettingsInteractions.RecoveryRowActions?
    ) -> some View {
        switch setupRowRecovery(for: setupState) {
        case .sessionOnly:
            // R13: the session's own control is Stop Waiting, in the row's trailing slot.
            EmptyView()
        case .tryAgain:
            // KTD12: not `.checkNow` and never labelled "Check Now" — Try Again brings the
            // still-open window forward and resumes the wait (R10), or with none open stages
            // a fresh handoff, which is what re-reads a too-old CLI's version (R6).
            Button(SetupRowChip.tryAgain.label) {
                SetupSessions.tryAgain(
                    for: account,
                    onRetry: { store.refreshAccountNow(account.key) }
                )
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .accessibilityLabel("Try signing in again for \(store.accountSettingsName(for: account))")
            .accountsActionGuide(SetupRowChip.tryAgain.label)
        case .outcomeRecovery:
            if account.borrowedHome == nil || recoveryActions != nil {
                outcomeRecoveryButtons(
                    for: account,
                    status: status,
                    recoveryActions: recoveryActions
                )
            }
        }
    }

    @ViewBuilder private func outcomeRecoveryButtons(
        for account: ProviderAccount,
        status: AccountStatus,
        recoveryActions: AccountsSettingsInteractions.RecoveryRowActions?
    ) -> some View {
        if status.needsRecovery || recoveryActions != nil {
            let fallback = status.health == .needsAction(.setupFailed) ? SetupRowChip.tryAgain.label : ProviderSignInCopy.button
            let title = status.canContinue ? SetupSessionCopy.continueSetup : recoveryActions?.primaryLabel ?? fallback
            Button(title) {
                if status.canContinue {
                    SetupSessions.continueSetup(for: account)
                } else if let recoveryActions {
                    SetupSessions.performRecovery(
                        recoveryActions.primaryAction,
                        for: account,
                        onRetry: { store.refreshAccountNow(account.key) }
                    )
                } else {
                    openSetup(for: account)
                }
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .accessibilityLabel(
                recoveryActions?.primaryAccessibilityLabel
                    ?? "\(title) for \(store.accountSettingsName(for: account))"
            )
            .accountsActionGuide(title)
            if let secondaryLabel = recoveryActions?.secondaryLabel,
               let secondaryAction = recoveryActions?.secondaryAction {
                Button(secondaryLabel) {
                    SetupSessions.performRecovery(
                        secondaryAction,
                        for: account,
                        onRetry: { store.refreshAccountNow(account.key) }
                    )
                }
                // B3A/B3H: bare beside a bordered primary was the worst mix in Settings; the
                // small chip gives it a resting container and its own font and ink, and it
                // keeps that container — its neighbour is a `.bordered` button.
                .buttonStyle(SetupChipButtonStyle(size: .small, chrome: .resting))
                .accessibilityLabel(
                    recoveryActions?.secondaryAccessibilityLabel
                        ?? "\(secondaryLabel) for \(store.accountSettingsName(for: account))"
                )
                .accountsActionGuide(secondaryLabel)
            }
        }
    }
    @ViewBuilder private func statusLabel(_ health: AccountHealth, provider: ProviderID, text: String?) -> some View {
        switch health {
        case _ where text == nil:
            EmptyView()
        case .transientStale:
            HStack(spacing: PDS.Space.xs) {
                Image(systemName: "clock")
                    .font(PDS.Typography.smallControl)
                Text(text ?? health.shortLabel)
                    .font(SettingsType.help)
            }
            .foregroundStyle(PDS.Ink.inkSecondary)
            .help(health.sentence(for: provider))
        case .needsAction(.reading(.scopeDenied)):
            PDSStatusLine(text ?? health.shortLabel, severity: .critical)
        case .signedOut, .needsAction:
            PDSStatusLine(text ?? health.shortLabel)
        default:
            Text(text ?? health.shortLabel)
                .font(SettingsType.help)
                .foregroundStyle(PDS.Ink.inkSecondary)
        }
    }

    // The virtual-display pass exercises row statuses without starting a handoff.
    var accountsLayoutStatusExamples: some View {
        let account = ProviderAccount.builtIn(for: .codex)
        let failure = SetupSessions.failureMessage(for: .pasteboardFailed, account: account)
        let phases: [SetupWaitingPhase] = [.openingTerminal] + SetupWaitingPrompt.allCases.flatMap { prompt in
            [.waitingForUser(prompt), .confirming(prompt, reportedFinished: false), .confirming(prompt, reportedFinished: true)]
        }
        let waitingTitles = Set(phases.map { $0.copy.title }).sorted()
        let examples: [AccountHealth] = [
            .pending(.checkingUsage), .transientStale(.transient("Offline")),
            .signedOut(.providerSetup(.codexSignedOutInFolder)),
            .needsAction(.blockedByProviderLogin(.codex)), .needsAction(.setupFailed),
            .pending(.removing), .needsAction(.setupOpen), .needsAction(.removalFailed),
        ]
        return SettingsLedgerTile("Account status examples") {
            ForEach(examples.indices, id: \.self) { index in
                let health = examples[index]
                statusExample {
                    // Real rows choose their text through accountStatus; only the failure needs a session.
                    statusLabel(health, provider: .codex, text: health == .needsAction(.setupFailed) ? failure
                        : Self.accountStatus(.standard, status: .init(health: health), account: account))
                }
            }
            ForEach(waitingTitles, id: \.self) { title in
                statusExample {
                    statusLabel(.pending(.setup), provider: .codex, text: title)
                }
            }
            statusExample {
                Text(AccountHealth.lastReadingLabel).font(SettingsType.help)
                    .foregroundStyle(PDS.Ink.inkSecondary)
            }
            ForEach([
                codexCatalogStatus(signedIn: true),
                codexCatalogStatus(signedIn: false, waiting: true),
                codexCatalogStatus(signedIn: false, blocked: true),
                codexCatalogStatus(signedIn: false, failure: failure),
                ProviderSetupOutcome.codexAPIKeyHome.message,
            ], id: \.self) { status in
                statusExample {
                    Text(status).font(PDS.Typography.secondary)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                }
            }
        }
    }

    private func statusExample<Status: View>(@ViewBuilder _ status: () -> Status) -> some View {
        let content = status()
        return AccountRecoveryLine {
            content
        } actions: {
            Button(SetupSessionCopy.continueSetup) {}.buttonStyle(SetupChipButtonStyle(size: .small))
                .accountsActionGuide(SetupSessionCopy.continueSetup)
            Button(SetupSessionCopy.showTerminal) {}.buttonStyle(SetupChipButtonStyle(size: .small))
                .accountsActionGuide(SetupSessionCopy.showTerminal)
        }
    }

    // MARK: - Status

    struct AccountStatus: Equatable {
        let health: AccountHealth

        init(health: AccountHealth) {
            self.health = health
        }

        @MainActor init(row: DisplayAccount, snapshot: UsageSnapshot, store: UsageStore) {
            self.init(health: store.accountHealth(for: row, snapshot: snapshot))
        }

        var canContinue: Bool {
            if case .needsAction(.blockedByProviderLogin) = health { return true }
            return false
        }

        var needsRecovery: Bool {
            (health.showsLastReadStatus && health.needsSetupAttention) || canContinue || health == .needsAction(.setupFailed)
        }

        // Turning off reads leaves the account's active setup and removal controls available.
        var isSetupState: Bool {
            switch health {
            case .pending(.setup), .pending(.removing),
                 .needsAction(.blockedByProviderLogin), .needsAction(.setupOpen),
                 .needsAction(.setupFailed), .needsAction(.removalFailed):
                true
            default:
                false
            }
        }
    }
}
