#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import PacemarkCore
import SwiftUI

struct WarmUpSettingsTile: View {
    let store: UsageStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let _ = BenchCounters.hit("WarmUpSettingsTile")
        let settings = store.warmUp.settings
        SettingsPaneScaffold(SettingsPane.warmUp.label) {
            VStack(alignment: .leading, spacing: PDS.Space.s) {
                SettingsLedgerTile {
                    PDSToggleRow(
                        title: "Warm up idle limits",
                        help: "Sends one short message so an idle limit resets sooner. Uses a little of your plan.",
                        isOn: Binding(get: { store.warmUp.settings.isEnabled }, set: store.warmUp.setEnabled)
                    )
                    if settings.isEnabled {
                        activeHours
                        if case let .interval(start, end) = settings.activeHours {
                            timeRange(start: start, end: end)
                                .transition(.settingsReveal(reduceMotion: reduceMotion))
                        }
                    }
                    if settings.isEnabled, store.warmUp.ledger == nil {
                        PDSStatusLine("Warm-up is paused because Pacemark couldn’t read its attempt history.")
                    }
                }
                rules
            }
            if settings.isEnabled { providerCards }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: settings.isEnabled)
    }

    private var providerCards: some View {
        let providers = store.accountSettingsProviderOrder.filter { WarmUpCapability.forProvider($0) == .supported }
        let statesByProvider = Dictionary(uniqueKeysWithValues: providers.map { provider in
            (provider, store.displayAccounts(for: provider).filter { !$0.isRemembered }.map { accountState($0.account) })
        })
        let states = statesByProvider.values.flatMap { $0 }
        let showsGemini = providers.contains(.antigravity) && store.showsAntigravityOtherModels
        let columns = Self.accountTracks(first: showsGemini ? "Gemini 5h" : "5h",
                                         second: showsGemini ? "Gemini weekly" : "Weekly",
                                         statuses: states.map(\.status), hasTurnOff: states.contains(where: \.canTurnOff),
                                         scale: displayScale)
        return ForEach(providers, id: \.self) { provider in
            let accounts = statesByProvider[provider, default: []]
            let brand = store.subscriptionPresentation(for: provider)
            let name = brand.name
            SettingsLedgerTile(title: name, provider: provider, providerGlyph: brand.glyph,
                               titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: accounts.count),
                               caption: { EmptyView() }) {
                accountTable(accounts, geminiHeadings: provider == .antigravity && showsGemini, columns: columns)
                if provider == .antigravity {
                    SettingsLedgerHelp("A Gemini message starts only Gemini limits. Claude and GPT models use a separate pool.")
                }
            }
        }
    }

    private var rules: some View {
        let spacing = Countdown.spelledDuration("\(Int(WarmUpPlanner.minimumSpacing / 60))m")
        let billingProviders = WarmUpCapability.billingPeriodProviders.map(store.subscriptionName(for:)).formatted(.list(type: .and))
        return VStack(alignment: .leading, spacing: PDS.Space.xs) {
            PDSHelpText("Only at 0% used, at most once every \(spacing) and \(WarmUpPlanner.dailyLimit) times a day per account.")
            PDSHelpText("Skips \(billingProviders) (billing periods) and OpenCode.")
        }
        .padding(.horizontal, PDS.Space.m)
    }

    private var activeHours: some View {
        PDSPickerRow("Active hours") {
            Picker("Active hours", selection: Binding(
                get: { store.warmUp.settings.activeHours != .anyTime },
                set: { usesSchedule in
                    withAnimation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion)) {
                        store.warmUp.setUsesScheduledHours(usesSchedule)
                    }
                }
            )) {
                Text("Any time").tag(false)
                Text("Set hours").tag(true)
            }
            .pdsSegmented()
            .fixedSize()
        }
    }

    private func timeRange(start: Int, end: Int) -> some View {
        PDSRow {
            if start == end {
                PDSHelpText("Choose different start and end times, or select Any time.")
            }
        } trailing: {
            HStack(alignment: .firstTextBaseline, spacing: PDS.Space.s) {
                timePicker("From", minute: start) {
                    store.warmUp.setActiveHours(.interval(startMinute: $0, endMinute: end))
                }
                timePicker("to", minute: end) {
                    store.warmUp.setActiveHours(.interval(startMinute: start, endMinute: $0))
                }
            }
            .controlSize(.regular)
            .fixedSize()
            .pdsOpticalBox()
            .frame(minHeight: PDS.Metrics.control)
        }
    }

    private func timePicker(_ title: String, minute: Int, set: @escaping (Int) -> Void) -> some View {
        let clock = WarmUpPickerTime(timeZone: timeZone)
        let date = clock.date(for: minute)
        return HStack(alignment: .firstTextBaseline, spacing: PDS.Space.xs) {
            PDSRowTitle(title).accessibilityHidden(true)
            DatePicker(title, selection: Binding(
                get: { date },
                set: { set(clock.minute(of: $0)) }
            ), displayedComponents: .hourAndMinute)
            .environment(\.timeZone, timeZone)
            .datePickerStyle(.stepperField)
            .labelsHidden()
            .font(PDS.Typography.number)
            // The native stepper paints past the picker's SwiftUI layout edge.
            .padding(.trailing, PDS.Space.xs)
        }
    }

    static func accountTracks(first: String, second: String, statuses: [String], hasTurnOff: Bool,
                              scale: CGFloat) -> SettingsTableTracks {
        let attemptAction = hasTurnOff ? PDS.Metrics.compactGlyphTarget + PDS.Space.xs : 0
        return SettingsTableTracks(columns: [
            .init(.account, .elideWithReveal(minimum: SettingsTableText.identityMinimum)),
            .init(.limit, .required(max(PDS.Metrics.control, SettingsTableText.heading.width(first)))),
            .init(.weekly, .required(max(PDS.Metrics.control, SettingsTableText.heading.width(second)))),
            .init(.attempt, SettingsTableText.wrapping(statuses, heading: "Last attempt",
                                                     text: SettingsTableText.number, chrome: attemptAction))
        ], spacing: PDS.Space.s, scale: scale, expanding: .account)
    }

    private func accountTable(_ accounts: [AccountState], geminiHeadings: Bool, columns: SettingsTableTracks) -> some View {
        PDSSettingsTable(columns: columns) {
            SettingsTableHeading("Account").pdsColumnGuide("pds.heading.text.account")
                .padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pdsSettingsTableHeadingColumn(SettingsTableColumn.account.rawValue)
            SettingsTableHeading(geminiHeadings ? "Gemini 5h" : "5h").frame(maxWidth: .infinity)
                .pdsSettingsTableHeadingColumn(SettingsTableColumn.limit.rawValue)
            SettingsTableHeading(geminiHeadings ? "Gemini weekly" : "Weekly").frame(maxWidth: .infinity)
                .pdsSettingsTableHeadingColumn(SettingsTableColumn.weekly.rawValue)
            SettingsTableHeading("Last attempt").pdsColumnGuide("pds.heading.text.attempt")
                .frame(maxWidth: .infinity, alignment: .leading)
                .pdsSettingsTableHeadingColumn(SettingsTableColumn.attempt.rawValue)
        } rows: { columns in
            ForEach(accounts, id: \.account.key) { state in
                accountRow(state, columns: columns)
            }
        }
    }

    private struct AccountState {
        let account: ProviderAccount
        let enabled: Bool
        let canEdit: Bool
        let canTurnOff: Bool
        let status: String
    }

    private func accountState(_ account: ProviderAccount) -> AccountState {
        let key = account.key
        let enabled = store.providerOrder.contains(account.providerID)
        let canEdit = enabled && store.canEditWarmUp(for: key)
        let status = !enabled ? SettingsCopy.turnedOffInAccounts : store.lastWarmUpAttempt(for: key).map(activity)
            ?? (canEdit ? "No attempts" : "Verification required")
        let canTurnOff = enabled && !canEdit && store.warmUp.settings.enabled.contains { $0.account == key }
        return AccountState(account: account, enabled: enabled, canEdit: canEdit, canTurnOff: canTurnOff, status: status)
    }

    private func accountRow(_ state: AccountState, columns: SettingsTableTracks) -> some View {
        let account = state.account
        let key = account.key
        let selections = store.warmUpSelections(for: key)
        let title = store.desktopAccountName(for: account)
        let providerName = store.subscriptionName(for: key.providerID)
        let reported = store.snapshot(for: key).windows.filter { !$0.freshness.isUnavailable }
        let kinds = WarmUpSettings.windows(for: key.providerID)
        return PDSSettingsTableRow(columns: columns) {
            Text(title).font(PopoverLedgerType.name)
                .foregroundStyle(state.enabled ? PDS.Ink.ink : PDS.Ink.disabledText)
                .lineLimit(1).pdsColumnGuide("pds.cell.text.account").help(title)
                .padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("\(providerName), \(title)")
            ForEach(kinds, id: \.persistentID) { kind in
                let label = AntigravityOtherModels.displayLabel(for: kind, showsOtherModels: store.showsAntigravityOtherModels) ?? kind.spokenName
                let description = "\(providerName), \(title), \(label)"
                Group {
                    if reported.contains(where: { $0.kind == kind }) {
                        PDSCheckboxCell(description, isOn: Binding(
                            get: { selections.contains { $0.windowID == kind.persistentID } },
                            set: { store.setWarmUpEnabled($0, for: key, window: kind) }
                        ), outlined: true)
                        .disabled(!state.canEdit)
                        .accessibilityIdentifier("warmUp.\(account.providerID.displayName).\(title).\(kind.spokenName)")
                        .pdsOpticalBox()
                    } else {
                        PDSUnavailableTableCell(description, explanation: "Pacemark has no reading for this limit.")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: PDS.Metrics.control)
            }
            HStack(spacing: PDS.Space.xs) {
                // A column of times ("Started 5h · 7:02"), so its figures are tabular.
                Text(state.status)
                    .font(PopoverLedgerType.status)
                    .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .pdsColumnGuide("pds.cell.text.attempt")
                if state.canTurnOff {
                    CardRowGlyphButton(label: "Turn off warm-up for this account", systemImage: "power",
                                       accountLabel: nil, targetSize: PDS.Metrics.compactGlyphTarget) {
                        store.warmUp.turnOff(for: key)
                    }
                    .pdsOpticalBox()
                }
            }
            // Keep the header and last-attempt text aligned as individual statuses change.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, PDS.Space.s)
    }

    private func activity(_ attempt: WarmUpLedger.Attempt) -> String {
        if store.warmUp.activeAttemptID == attempt.id { return "Warming…" }
        return switch attempt.outcome {
        case .reserved: "Interrupted"
        case .sent: "Started \(attempt.startedLimits ?? "limit") · \(attempt.startedAt.formatted(date: .omitted, time: .shortened))"
        case .failed(let reason): "Failed: \(reason.message)"
        case .skipped: "Skipped: no longer eligible"
        }
    }
}

struct WarmUpPickerTime {
    private let calendar: Calendar
    private let reference: Date

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        // A modern reference day avoids historical offsets and today's DST transitions.
        reference = calendar.date(from: DateComponents(year: 2001, month: 1, day: 15))
            ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    func date(for minute: Int) -> Date {
        guard (0..<(24 * 60)).contains(minute) else { return reference }
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: reference) ?? reference
    }

    func minute(of date: Date) -> Int {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (time.hour ?? 0) * 60 + (time.minute ?? 0)
    }
}
