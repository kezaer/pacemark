#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

// MARK: - Notifications (U6, 2026-09-26 notifications plan; P3/P4 package 2 §3.7)

/// The switches the pane owns (R3, R14, §3.7). All share one permission (R17, R9).
enum NotificationSwitch: Equatable, Sendable, CaseIterable {
    case master
    case signOut
    case paceWarnings
    case pacePraise
    case useItUp
    case bankedResets
}

/// What the pane shows for a given permission and preference state (R8, R9, R17, R18, KTD11,
/// §3.7). Pure, so the states are testable without mounting the view.
struct NotificationsPanePresentation: Equatable {
    static let rulesHelpEmpty = "With no reminders, nothing is sent. The switch stays on so your scope is kept."
    static let emptyListText = "No reminders. Nothing will be sent until you add one."
    static let paceWarningsTitle = "Warn when clearly off pace"
    /// Only the shipped warnings (W1, W3); "very slowly" joins when W2 ships.
    static let paceWarningsHelp = "Using very fast, or out of quota early."
    static let pacePraiseTitle = "Celebrate good pace"
    /// Only the shipped praise (P2).
    static let pacePraiseHelp = "Back on pace after a stretch of very fast or very slow use."
    static let remindersTitle = "Remind me before unused usage resets"
    static let remindersHelp = "A notification when a limit is close to resetting and you still have plenty left."
    static let capsHelp = "At most 3 warnings and 2 notes of praise a day. Uses your pace limits from General."
    /// §3.7 fix: every provider whose limits count as billing periods, OpenCode included.
    static let billingPeriodProviders: [ProviderID] = [.grok, .cursor, .copilot, .opencode]
    /// L4: the chip says "Billing periods"; the providers are named here.
    static var appliesToHelp: String {
        "Applies to pace alerts and reminders. Billing periods are "
            + "\(billingPeriodProviders.map(\.displayName).formatted(.list(type: .and)))’s monthly limits. "
            + "5-hour windows reset too often to be worth a notification for most people. A reminder only "
            + "applies to windows longer than its lead time."
    }
    static let billingPeriodChip = "Billing periods"

    enum Card: CaseIterable, Hashable {
        case master, preview, accountActivity, pace, codex
    }

    /// The permission row belongs to the master card.
    enum Callout: Equatable {
        case undecided
        case denied
        case unavailable

        var text: String {
            switch self {
            case .undecided: "macOS needs your permission to show Pacemark notifications."
            case .denied: "Notifications are off for Pacemark in System Settings."
            case .unavailable: "Notifications need the installed Pacemark app."
            }
        }

        var action: String? {
            switch self {
            case .undecided: "Allow"
            case .denied: "Open System Settings…"
            case .unavailable: nil
            }
        }
    }

    /// Nil until the first permission check finishes.
    let authorization: NotificationAuthorization?
    let paceWarningsEnabled: Bool
    let pacePraiseEnabled: Bool
    let useItUpEnabled: Bool
    let masterEnabled: Bool
    let signOutEnabled: Bool
    let bankedResetsEnabled: Bool
    let ruleCount: Int
    let settingsAreDefault: Bool
    /// R9: the slowest effective interval, in whole minutes (`PollCadencePresentation`).
    let latenessMinutes: Int
    let accountCount: Int
    let excludedCount: Int

    @MainActor
    init(store: UsageStore, authorization: NotificationAuthorization?, latenessMinutes: Int) {
        self.authorization = authorization
        self.paceWarningsEnabled = store.paceWarningsEnabled
        self.pacePraiseEnabled = store.pacePraiseEnabled
        self.useItUpEnabled = store.useItUpRemindersEnabled
        self.masterEnabled = store.notificationsEnabled
        self.signOutEnabled = store.signOutNotificationsEnabled
        self.bankedResetsEnabled = store.bankedResetNotificationsEnabled
        self.ruleCount = store.reminderRules.count
        self.settingsAreDefault = store.reminderRulesAreDefault
        self.latenessMinutes = latenessMinutes
        let accounts = NotificationsPanePresentation.paceAccounts(store)
        self.accountCount = accounts.count
        self.excludedCount = accounts.filter { !store.isPaceAccountIncluded($0.key) }.count
    }

    var cards: [Card] { masterEnabled ? Card.allCases : [.master] }

    var callout: Callout? {
        guard masterEnabled else { return nil }
        switch authorization {
        case .denied: return .denied
        case .unavailable: return .unavailable
        case .notDetermined: return .undecided
        case .authorized, nil: return nil
        }
    }

    var switchesEnabled: Bool { masterEnabled && authorization != .denied && authorization != .unavailable }

    var showsReminderControls: Bool { masterEnabled && useItUpEnabled }

    var showsScopeControls: Bool { masterEnabled && (paceWarningsEnabled || pacePraiseEnabled || useItUpEnabled) }

    var showsAccountControls: Bool { showsScopeControls || (masterEnabled && signOutEnabled) }

    /// V8: only when the reminder rules differ from the defaults (Applies to is shared).
    var showsResetToDefaults: Bool { !settingsAreDefault }

    /// §3.7: the disclosure that holds the reminder rules ("2 reminders").
    var reminderSummary: String {
        switch ruleCount {
        case 0: "No reminders"
        case 1: "1 reminder"
        default: "\(ruleCount) reminders"
        }
    }

    var accountsSummary: String {
        if excludedCount == 0 { return "All accounts" }
        if excludedCount == accountCount { return "No accounts" }
        return "\(accountCount - excludedCount) of \(accountCount) accounts"
    }

    /// R9: the firing guarantees, with the lateness figure bound to the slowest lane.
    var rulesHelp: String {
        guard ruleCount > 0 else { return Self.rulesHelpEmpty }
        return "Each reminder fires once per reset, and only from a fresh reading. Timing follows "
            + "your refresh interval, so a reminder can land up to \(latenessMinutes)\u{00A0}min late."
    }

    /// N4: the display list's accounts (no merged-away or remembered rows), in provider order.
    @MainActor
    static func paceAccounts(_ store: UsageStore) -> [(key: AccountKey, title: String)] {
        let rows = store.paceSelectableAccounts
        return rows.map { row in
            let name = row.key.providerID.displayName
            let several = rows.filter { $0.key.providerID == row.key.providerID }.count > 1
            return (row.key, several ? "\(name) (\(store.desktopAccountName(for: row.account)))" : name)
        }
    }
}

/// Permission and switch effects shared by the pane and its deterministic tests (R17, R18,
/// KTD11, R9). The client is injected; nothing here touches `UNUserNotificationCenter`.
@MainActor
enum NotificationsSettingsInteractions {
    static func setSwitch(
        _ which: NotificationSwitch,
        isOn: Bool,
        store: UsageStore,
        permission: PacePermissionModel
    ) async {
        if which == .master {
            guard store.notificationsEnabled != isOn else { return }
            set(which, isOn, store)
            if isOn { await permission.allowFromSettings(store: store) }
            return
        }

        guard store.notificationsEnabled, permission.status != .denied, permission.status != .unavailable else { return }
        set(which, isOn, store)
        guard isOn else { return }
        await permission.allowFromSettings(store: store)
        if store.notificationsEnabled, permission.status == .notDetermined || permission.status == .unavailable {
            set(which, false, store)
        }
    }

    private static func set(_ which: NotificationSwitch, _ isOn: Bool, _ store: UsageStore) {
        switch which {
        case .master: store.setNotificationsEnabled(isOn)
        case .signOut: store.setSignOutNotificationsEnabled(isOn)
        case .paceWarnings: store.setPaceWarningsEnabled(isOn)
        case .pacePraise: store.setPacePraiseEnabled(isOn)
        case .useItUp: store.setUseItUpRemindersEnabled(isOn)
        case .bankedResets: store.setBankedResetNotificationsEnabled(isOn)
        }
    }

    /// A denial: the pace switches go off remembered (R9), the others off as before.
    static func turnAllOff(_ store: UsageStore) {
        store.suspendPaceSwitchesForDenial()
        store.setUseItUpRemindersEnabled(false)
        store.setBankedResetNotificationsEnabled(false)
    }
}

/// R1–R9, R14, R18, §3.7: the Notifications destination. Stateless (KTD3) apart from the
/// reminder disclosure: the permission state and the switch effects live on `SettingsView`;
/// the rules, scope and accounts are read from and written through the store (KTD14).
struct NotificationsSettingsPane: View {
    let store: UsageStore
    let authorization: NotificationAuthorization?
    let latenessMinutes: Int
    let onSetSwitch: (NotificationSwitch, Bool) -> Void
    let onOpenSystemSettings: () -> Void
    var onAllow: () -> Void = {}

    @State private var remindersExpanded = ProcessInfo.processInfo.arguments.contains("--qa-reminders-expanded")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var presentation: NotificationsPanePresentation {
        NotificationsPanePresentation(
            store: store,
            authorization: authorization,
            latenessMinutes: latenessMinutes
        )
    }

    var body: some View {
        let _ = BenchCounters.hit("NotificationsSettingsPane")
        let presentation = presentation
        SettingsPaneScaffold(SettingsPane.notifications.label, subtitle: "Choose which notifications Pacemark sends.") {
            ForEach(presentation.cards, id: \.self) { card in
                switch card {
                case .master:
                    masterCard(presentation)
                case .preview:
                    NotificationBannerPreview(store: store)
                        .transition(.settingsReveal(reduceMotion: reduceMotion))
                case .accountActivity:
                    accountActivityCard(presentation)
                        .transition(.settingsReveal(reduceMotion: reduceMotion))
                case .pace:
                    paceCard(presentation)
                        .transition(.settingsReveal(reduceMotion: reduceMotion))
                case .codex:
                    codexCard(presentation)
                        .transition(.settingsReveal(reduceMotion: reduceMotion))
                }
            }
        }
        .animation(rowAnimation, value: presentation.callout)
        .animation(rowAnimation, value: presentation.cards)
        .animation(rowAnimation, value: presentation.showsScopeControls)
        .animation(rowAnimation, value: presentation.showsAccountControls)
        .animation(rowAnimation, value: presentation.showsReminderControls)
        .animation(rowAnimation, value: presentation.showsResetToDefaults)
        .animation(rowAnimation, value: remindersExpanded)
    }

    private func masterCard(_ presentation: NotificationsPanePresentation) -> some View {
        SettingsLedgerTile {
            PDSToggleRow(title: "Allow notifications",
                         help: "Send account sign-outs, pace alerts and reset reminders.",
                         isOn: switchBinding(.master, isOn: presentation.masterEnabled))
                .accessibilityIdentifier("notifications.master")
            if let callout = presentation.callout {
                PDSRow {
                    SettingsLedgerHelp(callout.text)
                } trailing: {
                    if let action = callout.action {
                        Button(action, action: callout == .undecided ? onAllow : onOpenSystemSettings)
                            .buttonStyle(SetupChipButtonStyle(size: .small))
                            .controlSize(.small)
                            .accessibilityIdentifier("notifications.permissionAction")
                    }
                }
                .accessibilityIdentifier("notifications.permissionCallout")
                .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
        }
    }

    private func accountActivityCard(_ presentation: NotificationsPanePresentation) -> some View {
        SettingsLedgerTile("Account activity") {
            PDSToggleRow(title: "Account sign-outs",
                         help: "Get a notification when a tracked account signs out.",
                         isOn: switchBinding(.signOut, isOn: presentation.signOutEnabled))
                .accessibilityIdentifier("notifications.signOut")
            if presentation.showsAccountControls {
                PDSPickerRow("Accounts") {
                    if presentation.switchesEnabled {
                        accountsMenu(presentation)
                    } else {
                        SettingsLedgerHelp(presentation.accountsSummary)
                    }
                }
                .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
        }
        .disabled(!presentation.switchesEnabled)
    }

    private func paceCard(_ presentation: NotificationsPanePresentation) -> some View {
        SettingsLedgerTile("Pace") {
            PDSToggleRow(title: NotificationsPanePresentation.paceWarningsTitle,
                         help: NotificationsPanePresentation.paceWarningsHelp,
                         isOn: switchBinding(.paceWarnings, isOn: presentation.paceWarningsEnabled))
                .accessibilityIdentifier("notifications.paceWarnings")
            PDSToggleRow(title: NotificationsPanePresentation.pacePraiseTitle,
                         help: NotificationsPanePresentation.pacePraiseHelp,
                         isOn: switchBinding(.pacePraise, isOn: presentation.pacePraiseEnabled))
                .accessibilityIdentifier("notifications.pacePraise")
            PDSToggleRow(title: NotificationsPanePresentation.remindersTitle,
                         help: NotificationsPanePresentation.remindersHelp,
                         isOn: switchBinding(.useItUp, isOn: presentation.useItUpEnabled))
                .accessibilityIdentifier("notifications.unusedReset")
            if presentation.showsReminderControls {
                reminderDisclosure(presentation)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            if presentation.showsScopeControls {
                appliesTo
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            SettingsLedgerHelp(NotificationsPanePresentation.capsHelp)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, PDS.Space.s)
        }
        .disabled(!presentation.switchesEnabled)
    }

    private func codexCard(_ presentation: NotificationsPanePresentation) -> some View {
        SettingsLedgerTile("Codex") {
            SettingsLedgerSwitch(
                title: "Tell me when Codex banks a new reset",
                help: "Codex can bank spare limit resets for later. Pacemark reads the count on each refresh and never spends one.",
                isOn: switchBinding(.bankedResets, isOn: presentation.bankedResetsEnabled)
            )
            .accessibilityIdentifier("notifications.bankedResets")
        }
        .disabled(!presentation.switchesEnabled)
    }

    // MARK: Use-it-up reminders (R2–R9), behind a disclosure (§3.7)

    private func reminderDisclosure(_ presentation: NotificationsPanePresentation) -> some View {
        DisclosureGroup(isExpanded: $remindersExpanded) {
            VStack(alignment: .leading, spacing: SettingsMetrics.labelToStackedControl) {
                ruleWell
                SettingsLedgerHelp(presentation.rulesHelp)
                if presentation.showsResetToDefaults {
                    Button("Reset to defaults") {
                        withAnimation(rowAnimation) { store.resetReminderRulesToDefaults() }
                    }
                    .buttonStyle(.link)
                    .font(SettingsType.help)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
                }
            }
            .padding(.top, PDS.Space.xs)
        } label: {
            Text(presentation.reminderSummary).font(PDS.Typography.body)
        }
        .accessibilityIdentifier("notifications.reminders")
        // VL3: the card's own row padding sets the gap above; only the foot is added.
        .padding(.bottom, PDS.Space.s)
    }

    /// KTD15: the rules in a recessed well with hairline separators, "Add reminder" at its foot.
    private var ruleWell: some View {
        let rules = store.reminderRules
        return VStack(alignment: .leading, spacing: .zero) {
            HStack(spacing: ReminderRuleRow.spacing) {
                SettingsTableHeading("Lead time").frame(width: ReminderRuleRow.leadColumnWidth, alignment: .leading)
                SettingsTableHeading("Threshold")
                Spacer(minLength: 0)
            }
            .frame(minHeight: 22)
            // V6: one hairline under the column headings (DESIGN: one divider below a table's headings).
            Rectangle().fill(PDS.Ink.separator).frame(height: PDS.Metrics.dividerSlot)
                .padding(.bottom, PDS.Space.xs)
            if rules.isEmpty {
                Text(NotificationsPanePresentation.emptyListText)
                    .font(SettingsType.help)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, PDS.Space.s)
                    .padding(.vertical, PDS.Space.s)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                ReminderRuleRow(
                    rule: rule,
                    position: index + 1,
                    onCommit: { edited in
                        // R6/KTD15: a committed edit resorts; the rows travel on `reorder`.
                        withAnimation(reorderAnimation) { store.commitReminderRule(edited) }
                    },
                    onRemove: {
                        withAnimation(rowAnimation) { store.removeReminderRule(id: rule.id) }
                    }
                )
                .padding(.vertical, PDS.Space.xs)
                .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            Button {
                withAnimation(rowAnimation) { _ = store.addReminderRule() }
            } label: {
                Label("Add reminder", systemImage: "plus")
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .padding(.vertical, PDS.Space.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Applies to and Accounts (§3.7)

    private var appliesTo: some View {
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            SettingsCapsLabel("Applies to")
            scopeChips
            SettingsLedgerHelp(NotificationsPanePresentation.appliesToHelp)
        }
        .padding(.vertical, PDS.Space.s)
    }

    private var scopeChips: some View {
        HStack(spacing: PDS.Space.xs) {
            Toggle("Weekly limits", isOn: scopeBinding(.weekly))
            Toggle(NotificationsPanePresentation.billingPeriodChip, isOn: scopeBinding(.billingPeriod))
            Toggle("5-hour windows", isOn: scopeBinding(.fiveHour))
        }
        .toggleStyle(ReminderScopeChipStyle())
        .fixedSize(horizontal: true, vertical: false)
    }

    private func accountsMenu(_ presentation: NotificationsPanePresentation) -> some View {
        let accounts = NotificationsPanePresentation.paceAccounts(store)
        var items = accounts.map { account in
            SettingsPopUpMenu.Item(id: account.key.description, title: account.title,
                                   isOn: store.isPaceAccountIncluded(account.key))
        }
        if presentation.excludedCount > 0 { items.append(.init(id: "all", title: "Include all accounts")) }
        return SettingsPopUpMenu(
            items: items, summary: presentation.accountsSummary, accessibilityLabel: "Accounts",
            identifier: "notifications.accounts"
        ) { id in
            if id == "all" {
                store.setPaceExcludedAccounts([])
            } else if let key = accounts.first(where: { $0.key.description == id })?.key {
                store.setPaceAccount(key, included: !store.isPaceAccountIncluded(key))
            }
        }
        .fixedSize()
    }

    // MARK: Bindings and motion

    private func switchBinding(_ which: NotificationSwitch, isOn: Bool) -> Binding<Bool> {
        Binding(get: { isOn }, set: { onSetSwitch(which, $0) })
    }

    private func scopeBinding(_ scope: ReminderScope) -> Binding<Bool> {
        Binding(
            get: { store.reminderScope.contains(scope) },
            set: { included in
                var next = store.reminderScope
                if included { next.insert(scope) } else { next.remove(scope) }
                store.setReminderScope(next)
            }
        )
    }

    /// KTD15: row insert and remove. `.movement`, so under Reduce Motion the well's height
    /// snaps while `settingsReveal(reduceMotion:)` keeps the fade.
    private var rowAnimation: Animation? {
        PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion)
    }

    /// M7A's list-reorder spring, for a committed edit that resorts the rows (R6).
    private var reorderAnimation: Animation? {
        PacemarkMotion.resolved(PacemarkMotion.reorder, .movement, reduceMotion: reduceMotion)
    }
}

private struct ReminderScopeChipStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: PDS.Space.xs) {
                if configuration.isOn { Image(systemName: "checkmark") }
                configuration.label
            }
            .font(PopoverLedgerType.chip)
            .foregroundStyle(configuration.isOn ? PDS.Ink.ink : PDS.Ink.inkSecondary)
            .padding(.horizontal, PDS.Space.s)
            .frame(minHeight: 20)
            // L4: a selected chip is filled and ringed in the accent; an unselected one is a
            // bare outline. One-off opacities: the chip is the only accent-filled toggle.
            .background(configuration.isOn ? PDS.Ink.accent.opacity(0.16) : .clear, in: Capsule())
            .overlay {
                Capsule().strokeBorder(configuration.isOn ? PDS.Ink.accent.opacity(0.6) : PDS.Ink.separator)
            }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}
