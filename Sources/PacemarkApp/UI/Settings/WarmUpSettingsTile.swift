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
                        Label("Warm-up is paused because Pacemark couldn’t read its attempt history.", systemImage: "exclamationmark.triangle")
                            .font(PopoverLedgerType.sentence)
                            .foregroundStyle(StatusSentenceSeverity.attention.ink(scheme: scheme))
                    }
                }
                rules
            }
            if settings.isEnabled {
                ForEach(store.accountSettingsProviderOrder.filter { WarmUpCapability.forProvider($0) == .supported }, id: \.self) { provider in
                    let accounts = store.displayAccounts(for: provider).filter { !$0.isRemembered }.map(\.account)
                    let name = provider.displayName
                    PDSCard(name, titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: accounts.count), mark: {
                        ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark)
                    }, accessory: { EmptyView() }) {
                        accountTable(provider, accounts)
                        if provider == .antigravity {
                            SettingsLedgerHelp("A Gemini message starts only Gemini limits. Claude and GPT models use a separate pool.")
                        }
                    }
                }
            }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: settings.isEnabled)
    }

    private var rules: some View {
        let spacing = Countdown.spelledDuration("\(Int(WarmUpPlanner.minimumSpacing / 60))m")
        let billingProviders = WarmUpCapability.billingPeriodProviders.map(\.displayName).formatted(.list(type: .and))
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

    private let limitWidth = 4 * PDS.Space.l
    private let attemptWidth = 10 * PDS.Space.l

    private func accountTable(_ provider: ProviderID, _ accounts: [ProviderAccount]) -> some View {
        VStack(alignment: .leading, spacing: .zero) {
            HStack(spacing: LedgerMetrics.rowGap) {
                SettingsTableHeading("Account").pdsColumnGuide("pds.heading.text.account").padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SettingsTableHeading(provider == .antigravity && store.showsAntigravityOtherModels ? "Gemini 5h" : "5h").frame(width: limitWidth)
                SettingsTableHeading(provider == .antigravity && store.showsAntigravityOtherModels ? "Gemini weekly" : "Weekly").frame(width: limitWidth)
                SettingsTableHeading("Last attempt").pdsColumnGuide("pds.heading.text.attempt").frame(width: attemptWidth, alignment: .leading)
            }
            .padding(.vertical, PDS.Space.s)
            PDSTableRows(followsHeadings: true) {
                ForEach(accounts, id: \.key) { account in
                    accountRow(account).frame(height: PDS.Metrics.control + 2 * PDS.Space.s)
                }
            }
        }
    }

    private func accountRow(_ account: ProviderAccount) -> some View {
        let key = account.key
        let selections = store.warmUpSelections(for: key)
        let enabled = store.providerOrder.contains(account.providerID)
        let canEdit = enabled && store.canEditWarmUp(for: key)
        let title = store.desktopAccountName(for: account)
        let status = !enabled ? "Turned off in Accounts" : store.lastWarmUpAttempt(for: key).map(activity)
            ?? (canEdit ? "No attempts" : "Verification required")
        let reported = store.snapshot(for: key).windows.filter { !$0.freshness.isUnavailable }
        let available = WarmUpSettings.windows(for: key.providerID).filter { kind in reported.contains { $0.kind == kind } }
        return HStack(spacing: LedgerMetrics.rowGap) {
            HStack(spacing: LedgerMetrics.nameGap) {
                Text(title).font(PopoverLedgerType.name)
                    .foregroundStyle(enabled ? PDS.Ink.ink : PDS.Ink.disabledText)
                    .lineLimit(1).pdsColumnGuide("pds.cell.text.account").help(title).padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("\(account.providerID.displayName), \(title)")
            ForEach(WarmUpSettings.windows(for: key.providerID), id: \.persistentID) { kind in
                let label = AntigravityOtherModels.displayLabel(for: kind, showsOtherModels: store.showsAntigravityOtherModels) ?? kind.spokenName
                Group {
                    if available.contains(kind) {
                        Toggle(label, isOn: Binding(
                            get: { selections.contains { $0.windowID == kind.persistentID } },
                            set: { store.setWarmUpEnabled($0, for: key, window: kind) }
                        ))
                        .toggleStyle(.checkbox).labelsHidden()
                        .overlay {
                            RoundedRectangle(cornerRadius: 3).strokeBorder(PDS.Ink.disabledText).allowsHitTesting(false)
                        }
                        .disabled(!canEdit)
                        .accessibilityLabel("\(account.providerID.displayName), \(title), \(label)")
                        .accessibilityIdentifier("warmUp.\(account.providerID.displayName).\(title).\(kind.spokenName)")
                    } else {
                        Color.clear.frame(height: PDS.Metrics.control)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(account.providerID.displayName), \(title), \(label), unavailable")
                            .accessibilityAddTraits(.isStaticText)
                    }
                }.frame(width: limitWidth)
            }
            HStack(spacing: LedgerMetrics.nameGap) {
                // A column of times ("Started 5h · 7:02"), so its figures are tabular.
                Text(status)
                    .font(PopoverLedgerType.status)
                    .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                    .lineLimit(1)
                    .pdsColumnGuide("pds.cell.text.attempt").help(status)
                if enabled, !canEdit, store.warmUp.settings.enabled.contains(where: { $0.account == key }) {
                    Button {
                        store.warmUp.turnOff(for: key)
                    } label: {
                        Label("Turn off warm-up for this account", systemImage: "power").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Turn off warm-up for this account")
                }
            }
            // Keep the header and last-attempt text aligned as individual statuses change.
            .frame(width: attemptWidth, alignment: .leading)
        }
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
