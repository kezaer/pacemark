#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

// MARK: - Notifications (U6, 2026-09-26 notifications plan; P3/P4 package 2 §3.7)

/// The switches the pane owns.
enum NotificationSwitch: Equatable, Sendable {
    case master
    case delivery(UsageStore.NotificationPreference)
}

@MainActor
enum NotificationCardFit {
    static let heading = PDSOpticalLayout.TextMetrics(font: .systemFont(
        ofSize: PDS.Typography.secondarySize, weight: .semibold
    ))
    static let header = PDSOpticalLayout.Band(height: heading.lineHeight, edges: [
        heading.capRail(firstBaseline: heading.baseline(in: heading.lineHeight)),
        .textBaseline(heading.baseline(in: heading.lineHeight)),
    ])
    static let controlRow = PDSOpticalLayout.Band(
        height: PDS.Metrics.control + 2 * PDS.Space.s,
        edges: [PDSOpticalLayout.centeredControl(height: PDS.Metrics.control,
                                                 in: PDS.Metrics.control + 2 * PDS.Space.s)]
    )

    static let accountActivity = PDSCardRhythm(header: header, headerGap: .zero,
                                                rowGap: PDS.Metrics.dividerSlot, lastRow: controlRow)
}

/// The presentation for the current notification preferences.
struct NotificationsPanePresentation: Equatable {
    static let rulesHelpEmpty = "With no reminders, nothing is sent. The switch stays on, so your choices below are kept."
    static let emptyListText = "No reminders. Nothing will be sent until you add one."
    static let paceWarningsTitle = "Warn when clearly off pace"
    static let paceWarningsHelp = "Using very fast, or out of quota early."
    static let paceUnderPaceTitle = "Under pace"
    static let paceUnderPaceHelp = "Well below pace at least halfway through a limit window."
    static let pacePraiseTitle = "Celebrate good pace"
    /// Only the shipped praise (P2).
    static let pacePraiseHelp = "Back on pace after a stretch of very fast or very slow use."
    static let remindersTitle = "Remind me before unused usage resets"
    static let remindersHelp = "Get a notification when a limit is about to reset and you still have plenty left."
    static let capsHelp = "At most 3 warnings and 2 notes of praise a day. Uses your tolerance from Pace settings."
    /// §3.7 fix: every provider whose limits count as billing periods, OpenCode included.
    static let billingPeriodProviders: [ProviderID] = [.grok, .copilot, .opencode]
    /// L4: the chip says "Billing periods"; the providers are named here.
    static func appliesToHelp(providerName: (ProviderID) -> String) -> String {
        "Applies to pace alerts and reminders. Billing periods include the limits for "
            + "\(billingPeriodProviders.map(providerName).formatted(.list(type: .and))). "
            + "5-hour limits reset too often for most people to want a notification. A reminder applies "
            + "only to limits that last longer than its lead time."
    }
    static let billingPeriodChip = "Billing periods"

    enum Card: CaseIterable, Hashable {
        case master, accountActivity, pace, codex
    }

    let paceWarningsEnabled: Bool
    let paceUnderPaceEnabled: Bool
    let pacePraiseEnabled: Bool
    let useItUpEnabled: Bool
    let masterEnabled: Bool
    let signOutEnabled: Bool
    let bankedResetsEnabled: Bool
    private let hasReminderChoices: Bool
    private let hasScopeChoices: Bool
    private let hasAccountChoices: Bool
    let ruleCount: Int
    let settingsAreDefault: Bool
    /// R9: the slowest effective interval, in whole minutes (`PollCadencePresentation`).
    let latenessMinutes: Int

    @MainActor
    init(store: UsageStore, latenessMinutes: Int) {
        self.paceWarningsEnabled = store.paceWarningsEnabled
        self.paceUnderPaceEnabled = store.paceUnderPaceEnabled
        self.pacePraiseEnabled = store.pacePraiseEnabled
        self.useItUpEnabled = store.useItUpRemindersEnabled
        self.masterEnabled = store.notificationsEnabled
        self.signOutEnabled = store.signOutNotificationsEnabled
        self.bankedResetsEnabled = store.bankedResetNotificationsEnabled
        let hasReminderChoices = store.useItUpRemindersEnabled
        let hasScopeChoices = hasReminderChoices || store.paceWarningsEnabled || store.paceUnderPaceEnabled
            || store.pacePraiseEnabled
        self.hasReminderChoices = hasReminderChoices
        self.hasScopeChoices = hasScopeChoices
        self.hasAccountChoices = hasScopeChoices || store.signOutNotificationsEnabled
        self.ruleCount = store.reminderRules.count
        self.settingsAreDefault = store.reminderRulesAreDefault
        self.latenessMinutes = latenessMinutes
    }

    var cards: [Card] { masterEnabled ? Card.allCases : [.master] }

    var showsReminderControls: Bool { masterEnabled && hasReminderChoices }

    var showsScopeControls: Bool { masterEnabled && hasScopeChoices }

    var showsAccountControls: Bool { masterEnabled && hasAccountChoices }

    /// V8: only when the reminder rules differ from the defaults (Applies to is shared).
    var showsResetToDefaults: Bool { !settingsAreDefault }

    /// §3.7: the disclosure that holds the reminder rules.
    var reminderSummary: String {
        switch ruleCount {
        case 0: "No reminders"
        case 1: "1 reminder"
        default: "\(ruleCount) reminders"
        }
    }

    static func accountsSummary(includedCount: Int, accountCount: Int) -> String {
        if includedCount == 0 { return "None" }
        if includedCount == accountCount { return "All accounts" }
        return "\(includedCount) of \(accountCount) accounts"
    }

    /// R9: the firing guarantees, with the lateness figure bound to the slowest lane.
    var rulesHelp: String {
        guard ruleCount > 0 else { return Self.rulesHelpEmpty }
        return "Each reminder fires once per reset, and only from a fresh reading. Timing follows "
            + "your refresh interval, so a reminder can land up to \(Countdown.spelledDuration("\(latenessMinutes)m")) late."
    }

    /// N4: the display list's accounts (no merged-away or remembered rows), in provider order.
    @MainActor
    static func paceAccounts(_ store: UsageStore) -> [(key: AccountKey, title: String)] {
        accountChoices(store.paceSelectableAccounts.map(\.account), name: store.desktopAccountName(for:),
                       providerName: store.subscriptionName(for:))
    }

    static func accountChoices(
        _ accounts: [ProviderAccount], name: (ProviderAccount) -> String,
        providerName: (ProviderID) -> String = \.displayName
    ) -> [(key: AccountKey, title: String)] {
        let names = accounts.map { "\(providerName($0.providerID)) (\(name($0)))" }
        let repeatedNames = Dictionary(grouping: names, by: { $0 }).filter { $0.value.count > 1 }.keys
        let contextual = zip(accounts, names).map { account, title in
            guard repeatedNames.contains(title) else { return title }
            let source: String
            switch account.origin {
            case .cliDefault: source = "Default CLI"
            case .pacemarkOwned: source = "Separate login"
            case .borrowed(let home):
                let kind = home.source.isT3 ? "T3 Code" : "CLI folder"
                source = "\(kind): \(home.path.abbreviated(userHome: NSHomeDirectory()))"
            }
            return "\(title) · \(source)"
        }
        // Two separate logins can have identical names and no user-facing folder name.
        // Number those choices in display order, without exposing internal account IDs.
        var reserved = Set(contextual)
        var used: Set<String> = []
        return zip(accounts, contextual).map { account, title in
            if used.insert(title).inserted { return (account.key, title) }
            var number = 2
            while !reserved.insert("\(title) (\(number))").inserted { number += 1 }
            return (account.key, "\(title) (\(number))")
        }
    }
}

struct NotificationsSettingsPane: View {
    let store: UsageStore
    let latenessMinutes: Int
    let callouts: MenuBarCalloutController

    @State private var remindersExpanded = ProcessInfo.processInfo.arguments.contains("--qa-reminders-expanded")
    @State private var reminderWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private var presentation: NotificationsPanePresentation {
        NotificationsPanePresentation(
            store: store,
            latenessMinutes: latenessMinutes
        )
    }

    var body: some View {
        let _ = BenchCounters.hit("NotificationsSettingsPane")
        let presentation = presentation
        SettingsPaneScaffold(SettingsPane.notifications.label) {
            ForEach(presentation.cards, id: \.self) { card in
                switch card {
                case .master:
                    masterCard(presentation)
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
                         help: "Show account sign-outs, pace alerts, and reset reminders in the menu bar.",
                         isOn: switchBinding(.master, isOn: presentation.masterEnabled))
                .accessibilityIdentifier("notifications.master")
            PDSRow {
                SettingsLedgerHelp("Plays each alert under your menu bar.")
            } trailing: {
                Button(callouts.isShowingExamples ? "Stop Examples" : "Show Examples") {
                    if callouts.isShowingExamples { callouts.stopExamples() }
                    else { callouts.startExamples() }
                }
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .accessibilityIdentifier("notifications.examples")
            }
        }
    }

    private func accountActivityCard(_ presentation: NotificationsPanePresentation) -> some View {
        PDSCard("Account activity", rhythm: NotificationCardFit.accountActivity,
                mark: { EmptyView() }, accessory: { EmptyView() }) {
            PDSToggleRow(title: "Account sign-outs",
                         help: "Get a notification when a tracked account signs out.",
                         isOn: switchBinding(.delivery(.signOut), isOn: presentation.signOutEnabled))
                .accessibilityIdentifier("notifications.signOut")
            if presentation.showsAccountControls {
                PDSPickerRow("Accounts") {
                    accountsPicker
                        .accessibilityIdentifier("notifications.accounts")
                }
                .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
        }
    }

    private func paceCard(_ presentation: NotificationsPanePresentation) -> some View {
        SettingsLedgerTile("Pace") {
            PDSToggleRow(title: NotificationsPanePresentation.paceWarningsTitle,
                         help: NotificationsPanePresentation.paceWarningsHelp,
                         isOn: switchBinding(.delivery(.paceWarnings), isOn: presentation.paceWarningsEnabled))
                .accessibilityIdentifier("notifications.paceWarnings")
            PDSToggleRow(title: NotificationsPanePresentation.paceUnderPaceTitle,
                         help: NotificationsPanePresentation.paceUnderPaceHelp,
                         isOn: switchBinding(.delivery(.paceUnderPace), isOn: presentation.paceUnderPaceEnabled))
                .accessibilityIdentifier("notifications.paceUnderPace")
            PDSToggleRow(title: NotificationsPanePresentation.pacePraiseTitle,
                         help: NotificationsPanePresentation.pacePraiseHelp,
                         isOn: switchBinding(.delivery(.pacePraise), isOn: presentation.pacePraiseEnabled))
                .accessibilityIdentifier("notifications.pacePraise")
            PDSToggleRow(title: NotificationsPanePresentation.remindersTitle,
                         help: NotificationsPanePresentation.remindersHelp,
                         isOn: switchBinding(.delivery(.useItUp), isOn: presentation.useItUpEnabled))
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
    }

    private func codexCard(_ presentation: NotificationsPanePresentation) -> some View {
        SettingsLedgerTile(ProviderID.codex.displayName) {
            SettingsLedgerSwitch(
                title: "Tell me when ChatGPT banks a new reset",
                help: "ChatGPT can save spare limit resets for later. Pacemark checks the count on each refresh.",
                isOn: switchBinding(.delivery(.bankedResets), isOn: presentation.bankedResetsEnabled)
            )
            .accessibilityIdentifier("notifications.bankedResets")
        }
    }

    // MARK: Use-it-up reminders (R2–R9), behind a disclosure (§3.7)

    private func reminderDisclosure(_ presentation: NotificationsPanePresentation) -> some View {
        PDSDisclosureGroup(presentation.reminderSummary, isExpanded: $remindersExpanded) {
            VStack(alignment: .leading, spacing: SettingsMetrics.labelToStackedControl) {
                ruleWell
                SettingsLedgerHelp(presentation.rulesHelp)
                if presentation.showsResetToDefaults {
                    Button("Reset to Defaults") {
                        withAnimation(rowAnimation) { store.resetReminderRulesToDefaults() }
                    }
                    .buttonStyle(.link)
                    .font(SettingsType.help)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
                }
            }
            .padding(.top, PDS.Space.xs)
        }
        .accessibilityIdentifier("notifications.reminders")
        // VL3: the card's own row padding sets the gap above; only the foot is added.
        .padding(.bottom, PDS.Space.s)
    }

    /// KTD15: the rules in a recessed well with hairline separators, "Add Reminder" at its foot.
    private var ruleWell: some View {
        let rules = store.reminderRules
        let columns = ReminderEditorFit.columns(scale: displayScale)
        let plan = columns.resolve(width: reminderWidth - ReminderEditorFit.removeTrackWidth)
        return VStack(alignment: .leading, spacing: .zero) {
            if !plan.hasStackedTracks, !rules.isEmpty {
                HStack(spacing: ReminderEditorFit.spacing) {
                    SettingsTableHeading(ReminderEditorFit.leadHeading)
                        .fixedSize()
                        .frame(width: plan[.lead]?.width, alignment: .leading)
                    SettingsTableHeading(ReminderEditorFit.thresholdHeading).fixedSize()
                }
                .frame(minHeight: PDS.Metrics.compactGlyphTarget)
                Rectangle().fill(PDS.Ink.separator).frame(height: PDS.Metrics.dividerSlot)
                    .padding(.bottom, PDS.Space.xs)
            }
            if rules.isEmpty {
                SettingsLedgerHelp(NotificationsPanePresentation.emptyListText)
                    .padding(.horizontal, PDS.Space.s)
                    .padding(.vertical, PDS.Space.s)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                ReminderRuleRow(
                    rule: rule,
                    position: index + 1,
                    plan: plan,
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
                Label("Add Reminder", systemImage: "plus")
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .padding(.vertical, PDS.Space.xs)
        }
        .frame(minWidth: .zero, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { reminderWidth = $0 }
    }

    // MARK: Applies to and Accounts (§3.7)

    private var appliesTo: some View {
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            PDSSectionHeader("Applies to")
            scopeChips
            SettingsLedgerHelp(NotificationsPanePresentation.appliesToHelp(providerName: store.subscriptionName(for:)))
        }
        .padding(.vertical, PDS.Space.s)
    }

    private var scopeChips: some View {
        HStack(spacing: PDS.Space.xs) {
            Toggle("Weekly limits", isOn: scopeBinding(.weekly))
            Toggle(NotificationsPanePresentation.billingPeriodChip, isOn: scopeBinding(.billingPeriod))
            Toggle("5-hour limits", isOn: scopeBinding(.fiveHour))
        }
        .toggleStyle(PDSChoiceChipStyle())
        .fixedSize(horizontal: true, vertical: false)
    }

    var accountsPicker: PDSCheckboxPopover<AccountKey> {
        let accounts = NotificationsPanePresentation.paceAccounts(store)
        let keys = accounts.map(\.key)
        return PDSCheckboxPopover(
            "Accounts",
            choices: accounts.map { .init(id: $0.key, title: $0.title) },
            selection: Binding(
                get: { Set(keys.filter { store.isPaceAccountIncluded($0) }) },
                set: { store.setPaceAccountSelection($0, among: keys) }
            ),
            summary: NotificationsPanePresentation.accountsSummary
        )
    }

    // MARK: Bindings and motion

    private func setSwitch(_ which: NotificationSwitch, isOn: Bool) {
        switch which {
        case .master: store.setNotificationsEnabled(isOn)
        case .delivery(let preference): store.setNotificationEnabled(preference, isOn)
        }
    }

    private func switchBinding(_ which: NotificationSwitch, isOn: Bool) -> Binding<Bool> {
        Binding(get: { isOn }, set: { setSwitch(which, isOn: $0) })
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
