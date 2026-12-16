#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import PacemarkCore

struct AccountSourceSheetRequest: Identifiable {
    let id: ProviderID
}

private struct SourceChoiceTitleBounds: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

private extension View {
    // Mark the title outside the button, whose accessibility label combines the entire row.
    func sourceChoiceTitleGuides() -> some View {
        backgroundPreferenceValue(SourceChoiceTitleBounds.self) { titles in
            if !titles.isEmpty {
                GeometryReader { proxy in
                    ForEach(titles.keys.sorted(), id: \.self) { title in
                        if let anchor = titles[title] {
                            let frame = proxy[anchor]
                            Color.clear.pdsColumnGuide("accounts.sheet.choice", label: title)
                                .frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY)
                        }
                    }
                }
            }
        }
    }
}

struct SharedT3AccountSources: Sendable {
    var claudeName: String?
    var antigravityName: String?

    @MainActor func builtInSource(for providerID: ProviderID, in store: UsageStore) -> AccountSourceKind {
        store.builtInAccountSource(for: providerID, hasT3Claude: claudeName != nil,
                                   hasT3Antigravity: antigravityName != nil)
    }

    @MainActor static func discover() async -> Self {
        if let capture = AppComposition.capturedDemo {
            return Self(claudeName: capture.hasT3Claude ? "Claude" : nil,
                        antigravityName: capture.hasT3Antigravity ? "Antigravity" : nil)
        }
        switch DemoFixture.scenarioRequest() {
        case .multiAccount(.signInT3), .multiAccount(.antigravityT3Live):
            return Self(antigravityName: "Antigravity")
        default:
            break
        }
        guard !AppComposition.usesInertAntigravity() else { return Self() }
        return await Task.detached(priority: .utility) {
            let installation = T3Installation()
            let antigravity = installation.antigravity().map { $0.displayName ?? "Antigravity" }
            return Self(claudeName: installation.claudeInstanceName(), antigravityName: antigravity)
        }.value
    }
}

struct AddAccountSourceSheet: View {
    private enum Step { case choose, t3, cli, separate }
    private struct Feedback {
        let text: String
        var severity: PDSStatusLine.Severity = .attention
    }
    private static let sourceIconRadius: CGFloat = 7
    @Environment(\.dismiss) private var dismiss
    let providerID: ProviderID
    let displayName: String
    let store: UsageStore
    @Binding var t3Sources: SharedT3AccountSources
    let enableProvider: () -> Void
    let addSeparateLogin: () -> Bool
    @State private var step = Step.choose
    @State private var feedback: Feedback?
    @State private var busy = false

    /// Names the CLI and T3 Code source, which keep the tool's name when the card carries the subscription's.
    private var toolName: String { providerID == .antigravity ? providerID.toolName : displayName }
    private var defaultPath: String { AccountsSettingsInteractions.defaultCLIPath(for: providerID) ?? "" }
    private var builtIn: ProviderAccount? { store.accounts(for: providerID).first(where: \.isBuiltIn) }
    private var showsT3: Bool { sharesBuiltIn }
    private var sharesBuiltIn: Bool { providerID == .claude || providerID == .antigravity }
    private var builtInSource: AccountSourceKind { t3Sources.builtInSource(for: providerID, in: store) }
    private var tracksSharedT3: Bool { builtInSource == .t3Code }
    private var tracksDefault: Bool { builtIn != nil && builtInSource == .existingCLI }
    private var canChangeBuiltIn: Bool {
        builtIn.map { !SetupSessions.hasActiveHandoff(for: $0) } ?? true
    }
    private var title: String {
        switch step {
        case .choose: "Add a \(displayName) source"
        case .t3: "T3 Code · \(toolName)"
        case .cli: "Existing CLI · \(toolName)"
        case .separate: "Separate \(toolName) login"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PDS.Space.m) {
            HStack(spacing: PDS.Space.xs) {
                ProviderLogoView(providerID: providerID, size: 16,
                                 glyph: store.subscriptionPresentation(for: providerID).glyph)
                Text(title).font(PDS.Typography.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("accounts.sheet.title")
            }
            .accountsCell("sheetTitle")
            if step == .choose {
                SettingsLedgerHelp("Choose where Pacemark should read \(displayName) usage from.")
            }
            switch step {
            case .choose: choices
            case .t3: t3Selector
            case .cli: existingCLI
            case .separate: separateLogin
            }
            if let feedback {
                PDSStatusLine(feedback.text, severity: feedback.severity)
            }
            SettingsLedgerHelp("Sign-in always happens in the official CLI in Terminal. Pacemark never sees your credentials.")
            footer.accountsCell("sheetFooter")
        }
        .padding(PDS.Space.l)
        .frame(width: 440)
    }

    private var choices: some View {
        SettingsLedgerTile("Sources") {
            if showsT3 {
                choice("T3 Code", detail: "Choose from discovered T3 Code logins", icon: "macwindow", destination: .t3)
                    .accessibilityIdentifier("accounts.source.t3Code")
            }
            choice("Existing CLI", detail: "Default \(defaultPath) or another CLI folder", icon: "folder", destination: .cli)
                .accessibilityIdentifier("accounts.source.existingCLI")
            choice("Separate login", detail: "Sign in with another account, kept separate from your CLI", icon: "terminal", destination: .separate)
        }
        .sourceChoiceTitleGuides()
        .accountsCell("sheetChoice")
    }

    private func choiceTitle(_ title: String) -> some View {
        Text(title).font(PopoverLedgerType.name)
            .anchorPreference(key: SourceChoiceTitleBounds.self, value: .bounds) { bounds in
                ProcessInfo.processInfo.arguments.contains("--qa-display") ? [title: bounds] : [:]
            }
    }

    private func choice(_ title: String, detail: String, icon: String, destination: Step) -> some View {
        Button {
            navigate(to: destination)
        } label: {
            HStack(spacing: PDS.Space.s) {
                Image(systemName: icon)
                    .frame(width: 28, height: 28)
                    .accountSettingsInset(radius: Self.sourceIconRadius)
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    choiceTitle(title)
                    PDSHelpText(detail, readableMeasure: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(PDS.Typography.smallControl)
                    .foregroundStyle(PDS.Ink.inkSecondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(AccountSourceOptionStyle())
    }

    private var t3Selector: some View {
        VStack(alignment: .leading, spacing: PDS.Space.s) {
            SettingsLedgerTile("Logins") {
                if providerID == .claude {
                    let tracked = store.accounts(for: .claude).filter { $0.borrowedHome != nil }
                    let homes = tracked + store.hiddenBorrowedAccounts(for: .claude)
                    if let name = t3Sources.claudeName {
                        sharedT3Choice(name, path: defaultPath)
                    } else if homes.isEmpty {
                        PDSHelpText("No T3 Code Claude logins found.", readableMeasure: true)
                    }
                    ForEach(homes) { account in
                        let active = tracked.contains(account)
                        trackingChoice(account.label, path: account.borrowedHome?.path.abbreviated(userHome: NSHomeDirectory()), tracked: active) {
                            if active {
                                stop(account)
                            } else if store.restoreBorrowedAccount(account.key) {
                                enableProvider()
                            } else {
                                feedback = Feedback(text: "Pacemark couldn’t start tracking this login.")
                            }
                        }
                        .disabled(busy)
                    }
                } else if providerID == .antigravity, let name = t3Sources.antigravityName {
                    sharedT3Choice(name, path: nil)
                } else {
                    PDSHelpText("No T3 Code \(toolName) logins found.", readableMeasure: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PDS.Space.s)
                }
            }
            if providerID == .claude, t3Sources.claudeName != nil {
                PDSHelpText("T3 Code and Terminal share the same ~/.claude login.", readableMeasure: true)
            }
        }
    }

    private func sharedT3Choice(_ name: String, path: String?) -> some View {
        trackingChoice(name, path: path, tracked: builtIn != nil && tracksSharedT3) {
            if tracksSharedT3, let builtIn {
                stop(builtIn)
            } else {
                activateBuiltIn(useT3: true)
            }
        }
        .disabled(busy || !canChangeBuiltIn)
    }

    private var existingCLI: some View {
        VStack(alignment: .leading, spacing: PDS.Space.s) {
            PDSHelpText("Track an existing CLI login without signing in again.", readableMeasure: true)
            SettingsLedgerTile("Logins") {
                trackingChoice("Default CLI", path: defaultPath, tracked: tracksDefault) {
                    if tracksDefault, let builtIn {
                        stop(builtIn)
                    } else {
                        activateBuiltIn(useT3: false)
                    }
                }
                .disabled(busy || !canChangeBuiltIn)
            }
            .sourceChoiceTitleGuides()
            .accountsCell("sheetChoice")
        }
    }

    private func trackingChoice(
        _ title: String, path: String?, detail: String? = nil, tracked: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: PDS.Space.s) {
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    choiceTitle(title)
                    if let path {
                        Text(path)
                            .font(PDS.Typography.numberSmall)
                            .foregroundStyle(PDS.Ink.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(path)
                            .accessibilityLabel(path)
                    }
                    if let detail {
                        PDSHelpText(detail, readableMeasure: true)
                    }
                }
                Spacer(minLength: 4)
                if tracked {
                    LedgerChip(text: "Tracked", outlined: true)
                } else {
                    LedgerChip(text: "Add", outlined: true)
                }
            }
            .frame(minHeight: 44)
            .padding(.vertical, detail == nil ? .zero : PDS.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(AccountSourceOptionStyle())
        .accessibilityHint(tracked ? "Stop tracking this login" : "Track this login")
    }

    private var separateLogin: some View {
        VStack(alignment: .leading, spacing: PDS.Space.s) {
            if store.accountCapacity(for: providerID) == 1 {
                PDSHelpText("\(toolName) supports one CLI account. Use Existing CLI to track that login.", readableMeasure: true)
            } else if !store.canAddAccount(for: providerID) {
                PDSHelpText("Stop tracking an account to make room for a separate login.", readableMeasure: true)
            } else {
                PDSHelpText("Pacemark creates a separate configuration folder and opens Terminal so you can sign in with the official \(toolName) CLI.", readableMeasure: true)
                if let note = AccountsSettingsInteractions.providerGroupNote(for: providerID) {
                    PDSHelpText(note, readableMeasure: true)
                }
            }
        }
    }

    private var footer: some View {
        PDSSheetFooter {
            if step != .choose {
                Button("Back", systemImage: "chevron.left") { navigate(to: .choose) }
                    .accessibilityIdentifier("accounts.source.back")
                    .disabled(busy)
                    .pdsColumnGuide("accounts.sheet.button", label: "Back")
            }
            if step == .t3 {
                Button("Rescan", systemImage: "arrow.clockwise", action: rescan).disabled(busy)
            }
        } trailing: {
            if step == .t3 {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            } else if step == .cli {
                Button("Done", role: .cancel) { dismiss() }
                    .pdsColumnGuide("accounts.sheet.button", label: "Done")
            } else {
                Button("Cancel", role: .cancel) { dismiss() }
                    .accessibilityIdentifier("accounts.source.cancel")
                    .pdsColumnGuide("accounts.sheet.button", label: "Cancel")
                if step == .separate, store.accountCapacity(for: providerID) > 1, store.canAddAccount(for: providerID) {
                    Button("Add Separate Login") {
                        if addSeparateLogin() { dismiss() }
                        else { feedback = Feedback(text: "Pacemark couldn’t create a separate login. Try again.") }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func navigate(to destination: Step) {
        feedback = nil
        step = destination
    }

    private func rescan() {
        if store.isReplayingDemoCapture {
            feedback = Feedback(text: "Using captured T3 Code logins.", severity: .success)
            return
        }
        busy = true
        Task { @MainActor in
            t3Sources = await SharedT3AccountSources.discover()
            if providerID == .claude { store.rescanBorrowedHomes() }
            busy = false
            feedback = Feedback(text: "Rescanned T3 Code settings.", severity: .success)
        }
    }

    private func activateBuiltIn(useT3: Bool) {
        guard canChangeBuiltIn else { return }
        if sharesBuiltIn {
            if providerID == .claude { store.setTracksT3Claude(useT3) }
            else { store.setAntigravitySourcePreference(useT3 ? .t3Managed : .systemCLI) }
        }
        if builtIn == nil {
            store.resumeTrackingBuiltInAccount(for: providerID)
        }
        guard let builtIn else {
            feedback = Feedback(text: "Pacemark couldn’t start tracking this login.")
            return
        }
        enableProvider()
        store.refreshAccountNow(builtIn.key)
        feedback = nil
    }

    private func stop(_ account: ProviderAccount) {
        busy = true
        Task { @MainActor in
            let row = DisplayAccount(account: account, kind: .engine)
            let result = await AccountsSettingsInteractions.stopTrackingSource(row, in: store)
            busy = false
            switch result {
            case .removed: feedback = nil
            case .setupActive: feedback = Feedback(text: SetupSessionCopy.closeSetup)
            default: feedback = Feedback(text: "Pacemark couldn’t stop tracking this source. Try again.")
            }
        }
    }

}
private struct AccountSourceOptionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(isEnabled && (hovering || configuration.isPressed) ? 0.06 : 0))
            .opacity(isEnabled ? 1 : 0.55)
            .onHover { hovering = $0 }
    }
}

private func codexSourceName(_ account: ProviderAccount) -> String {
    if let home = account.borrowedHome { return home.source.isT3 ? "T3 Code" : "Folder" }
    return account.isBuiltIn ? "CLI" : "Separate"
}

@MainActor
private func codexSourceAccounts(for account: ProviderAccount, in store: UsageStore) -> [ProviderAccount] {
    let otherKeys = store.displayGroupKeys(for: account.key).subtracting([account.key])
    return [account] + store.accounts(for: .codex).filter { otherKeys.contains($0.key) }
}

extension AccountsSettingsTile {
    @ViewBuilder func codexSourceLabel(for row: DisplayAccount) -> some View {
        let sources = row.isRemembered ? ["CLI"] : codexSourceAccounts(for: row.account, in: store).map(codexSourceName)
        let title = sources.joined(separator: " + ")
        if sources.count > 1 {
            ViewThatFits(in: .horizontal) {
                codexSourceButton(title, account: row.account)
                codexSourceButton("\(sources.count) sources", account: row.account)
                    .help(title)
            }
        } else {
            PDSChip(text: title)
                .fixedSize()
                .accessibilityIdentifier("accounts.row.sourceChip")
                .pdsSettingsTableCellColumn("\(row.key).source")
        }
    }

    private func codexSourceButton(_ title: String, account: ProviderAccount) -> some View {
        Button(title) { codexSourceDetails = account }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .fixedSize()
            .accessibilityLabel("View sources for \(account.settingsAccountName)")
            .accessibilityIdentifier("accounts.codex.mergedSources")
            .pdsSettingsTableCellColumn("\(account.key).source")
            .accountsActionGuide(title)
    }

    func codexAvailableAccountRow(_ account: ProviderAccount) -> some View {
        PDSRow {
            CodexAvailableIdentity(account: account, store: store, showsPath: true)
                .padding(.leading, MenuBarMeterGlyph.defaultSize + PDS.Space.xs)
                .accountsCell("identity")
        } trailing: {
            CodexCatalogActions(account: account, store: store, enableProvider: { enableProvider(.codex) })
                .fixedSize()
                .accountsCell("actions")
        }
    }
}

private struct CodexAvailableIdentity: View {
    let account: ProviderAccount
    let store: UsageStore
    var showsPath = false

    var body: some View {
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            AccountsRowName(account.settingsAccountName)
                .pdsSettingsTableCellColumn("\(account.key).availableIdentity")
            if showsPath {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PDS.Space.s) {
                        status
                        sourceChip
                    }
                    VStack(alignment: .leading, spacing: PDS.Space.xs) {
                        status
                        sourceChip
                    }
                }
            } else {
                status
            }
            if showsPath, let path = store.codexFolderPath(for: account) {
                Text(path)
                    .font(PDS.Typography.numberSmall)
                    .foregroundStyle(PDS.Ink.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(path)
                    .accessibilityIdentifier("accounts.row.path")
            }
        }
    }

    private var sourceChip: some View {
        PDSChip(text: codexSourceName(account)).fixedSize()
            .accessibilityIdentifier("accounts.row.sourceChip")
    }

    private var status: some View {
        Text(codexCatalogStatus(for: account))
            .font(PDS.Typography.secondary)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("accounts.row.secondary")
    }
}

@MainActor
func codexCatalogStatus(for account: ProviderAccount) -> String {
    let blocked = if case .blockedByProviderLogin = SetupSessions.state(for: account) { true } else { false }
    return codexCatalogStatus(waiting: SetupSessions.isWaiting(for: account), blocked: blocked,
                              failure: SetupSessions.failureMessage(for: account))
}

func codexCatalogStatus(waiting: Bool = false, blocked: Bool = false, failure: String? = nil) -> String {
    if blocked { return SetupSessionCopy.blockedByProviderLogin(.codex) }
    if waiting { return SetupSessionCopy.waitingForSignIn }
    if let failure { return failure }
    return "Not tracked"
}

private struct CodexCatalogActions: View {
    let account: ProviderAccount
    let store: UsageStore
    let enableProvider: () -> Void
    var inSheet = false

    var body: some View {
        let name = account.settingsAccountName
        let active = SetupSessions.hasActiveHandoff(for: account)
        let state = SetupSessions.state(for: account)
        HStack(spacing: PDS.Space.xs) {
            if case .blockedByProviderLogin = state {
                Button(SetupSessionCopy.continueSetup) { SetupSessions.continueSetup(for: account) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .accessibilityLabel("Continue setup for \(name)")
                    .accountsActionGuide(SetupSessionCopy.continueSetup)
                Button("Cancel") { SetupSessions.cancel(for: account) }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .accessibilityLabel("Cancel setup for \(name)")
                    .accountsActionGuide("Cancel")
            } else if active || SetupSessions.isWaiting(for: account) {
                if state == .failed(.waitingTimedOut) {
                    Button("Try Again") { SetupSessions.tryAgain(for: account, onRetry: {}) }
                        .buttonStyle(SetupChipButtonStyle(size: .small))
                        .accountsActionGuide("Try Again")
                } else if active {
                    Button(SetupSessionCopy.showTerminal) { SetupSessions.showTerminal(for: account) }
                        .buttonStyle(SetupChipButtonStyle(size: .small))
                        .accountsActionGuide(SetupSessionCopy.showTerminal)
                }
                StopWaitingButton(account: account, onStop: {
                    AccountsSettingsInteractions.stopWaiting(for: $0, in: store)
                })
                .accountsActionGuide("Stop Waiting", native: true)
            } else {
                if store.codexHasSignIn(for: account) != true {
                    Button("Sign In") {
                        SetupSessions.openSetup(for: account, onRetry: {})
                    }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .accessibilityLabel("Sign In for \(name)")
                    .accessibilityIdentifier(inSheet ? "accounts.codex.sheet.signIn" : "accounts.codex.signIn")
                    .accountsActionGuide("Sign In")
                }
                Button("Add") {
                    if store.addAvailableCodexLogin(account) { enableProvider() }
                }
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .accessibilityLabel("Add \(name)")
                .accessibilityIdentifier(inSheet ? "accounts.codex.sheet.add" : "accounts.codex.add")
                .disabled(!account.isBuiltIn && !store.canAddAccount(for: .codex))
                .accountsActionGuide("Add")
            }
        }
    }
}

struct CodexAddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: UsageStore
    let enableProvider: () -> Void
    let addSeparateLogin: () -> Bool
    @State private var folderPath = ""
    @State private var folderLabel = ""
    @State private var status: String?

    var body: some View {
        let available = store.availableCodexLogins()
        VStack(alignment: .leading, spacing: PDS.Space.m) {
            HStack(spacing: PDS.Space.xs) {
                ProviderLogoView(providerID: .codex, size: 16)
                Text("Add a \(ProviderID.codex.displayName) source").font(PDS.Typography.rowTitle)
            }
            if !available.isEmpty {
                SettingsLedgerTile("Available logins") {
                    if available.count > 4 {
                        // Keep the folder controls visible when discovery returns many sources.
                        ScrollView { logins(available) }.frame(height: 200)
                    } else {
                        logins(available)
                    }
                }
            }
            SettingsLedgerTile("Codex folder") {
                PDSRow {
                    TextField("Folder path", text: $folderPath, prompt: Text("~/path/to/folder"))
                        .accessibilityLabel("Codex folder path")
                } trailing: {
                    Button("Choose Folder…", action: chooseFolder)
                }
                PDSRow {
                    TextField("Name (optional)", text: $folderLabel)
                } trailing: {
                    Button("Add Folder", action: addFolder)
                        .disabled(folderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || atCapacity)
                }
            }
            .textFieldStyle(.roundedBorder)

            SettingsLedgerHelp("Sign In opens Terminal and runs codex login for the selected folder.")
            if let status { PDSStatusLine(status) }
            PDSSheetFooter {
                Button("Rescan") {
                    status = store.rescanBorrowedHomes().read
                        ? nil : "Couldn’t read T3 Code settings. Kept your current sources."
                }
                Button("Create Separate Login…") {
                    if addSeparateLogin() { dismiss() }
                    else { status = "Pacemark couldn’t create a separate login. Try again." }
                }
                .disabled(atCapacity)
            } trailing: {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("accounts.codex.sourceDone")
            }
        }
        .padding(PDS.Space.l)
        // The folder path and actions share a row in the Settings sheet.
        .frame(width: 460)
        .onChange(of: folderPath) { status = nil }
        .onChange(of: folderLabel) { status = nil }
    }

    private var atCapacity: Bool { !store.canAddAccount(for: .codex) }

    private func logins(_ accounts: [ProviderAccount]) -> some View {
        VStack(spacing: .zero) {
            ForEach(accounts) { account in
                PDSRow {
                    CodexAvailableIdentity(account: account, store: store)
                        .accountsCell("identity")
                } trailing: {
                    CodexCatalogActions(account: account, store: store, enableProvider: enableProvider, inSheet: true)
                        .fixedSize()
                        .accountsCell("actions")
                }
            }
        }
    }

    private func chooseFolder() {
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { runFolderPicker() }
        }
    }

    private func runFolderPicker() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url {
            folderPath = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    private func addFolder() {
        let input = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (input as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else {
            status = "Enter an absolute path or choose a folder."
            return
        }
        switch store.addExternalCodexHome(at: URL(fileURLWithPath: path, isDirectory: true),
                                         label: folderLabel, allowSignedOut: false) {
        case .success(let account):
            if !store.availableCodexLogins().contains(where: { $0.key == account.key }) {
                enableProvider()
                dismiss()
            } else {
                folderPath = ""
                folderLabel = ""
                status = nil
            }
        case .failure(let reason):
            status = reason.message
        }
    }
}

struct CodexSourceDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let account: ProviderAccount
    let store: UsageStore

    var body: some View {
        let sources = codexSourceAccounts(for: account, in: store)
        VStack(alignment: .leading, spacing: PDS.Space.m) {
            let title = "Sources for \(account.settingsAccountName)"
            Text(title).font(PDS.Typography.rowTitle)
                .fixedSize(horizontal: false, vertical: true)
                .help(title)
            SettingsLedgerHelp("These folders are signed in to the same ChatGPT account.")
            SettingsLedgerTile("Codex folders") {
                ForEach(sources) { source in
                    PDSRow {
                        VStack(alignment: .leading, spacing: PDS.Space.xs) {
                            AccountsRowName(source.settingsAccountName)
                            if let path = store.codexFolderPath(for: source) {
                                PDSHelpText(path, readableMeasure: true).help(path)
                            }
                        }
                    } trailing: {
                        EmptyView()
                    }
                }
            }
            PDSSheetFooter {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("accounts.codex.detailDone")
            }
        }
        .padding(PDS.Space.l)
        // Match the width of Add Source so both Codex sheets align with the parent card.
        .frame(width: 460)
    }
}
