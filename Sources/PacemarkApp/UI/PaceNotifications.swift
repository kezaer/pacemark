#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import Observation
import SwiftUI
import PacemarkCore

// P3/P4 package 2: the app side of the pace coach. R9's permission flow (one serialized
// authorization request shared by the popover row and Settings), §3.9's banner actions and the
// Settings anchor the "Adjust pace limits…" action scrolls to.

/// R9: the permission state the popover row and Settings share, and the one serialized
/// authorization request. Conforms to `NotificationAuthorizing`, so Settings asks through it
/// and a click in the popover and a switch in Settings never raise two system prompts.
@MainActor
@Observable
final class PacePermissionModel: NotificationAuthorizing {
    private(set) var status: NotificationAuthorization?
    @ObservationIgnored private let client: any NotificationAuthorizing
    @ObservationIgnored private var inFlight: Task<NotificationAuthorization, Never>?
    @ObservationIgnored private var requestRevision = 0

    init(client: any NotificationAuthorizing) {
        self.client = client
    }

    func authorizationStatus() async -> NotificationAuthorization {
        if let inFlight { return await inFlight.value }
        let revision = requestRevision
        let status = await client.authorizationStatus()
        if let inFlight { return await inFlight.value }
        // A read that started before a request must not overwrite its result.
        if revision != requestRevision, let status = self.status { return status }
        self.status = status
        return status
    }

    /// Share the status check and any prompt across Settings and the popover.
    func requestAuthorization() async -> NotificationAuthorization {
        await requestAuthorization(while: { true })
    }

    private func requestAuthorization(while shouldAsk: @escaping @MainActor () -> Bool) async -> NotificationAuthorization {
        if let inFlight { return await inFlight.value }
        requestRevision &+= 1
        let client = client
        let task = Task {
            let status = await client.authorizationStatus()
            return status == .notDetermined && shouldAsk() ? await client.requestAuthorization() : status
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        status = result
        return result
    }

    func openSystemSettings() {
        client.openSystemSettings()
    }

    /// Read the permission and suspend or restore delivery choices as it changes.
    func refresh(store: UsageStore) async {
        guard store.alertStyle == .macOS else { return }
        apply(await authorizationStatus(), to: store)
    }

    private func apply(_ status: NotificationAuthorization, to store: UsageStore) {
        self.status = status
        guard store.alertStyle == .macOS, store.notificationsEnabled else { return }
        switch status {
        case .denied: store.suspendNotificationsForDenial()
        case .authorized: store.restoreNotificationsAfterGrant()
        case .notDetermined, .unavailable: break
        }
    }

    func allowFromSettings(store: UsageStore) async {
        guard store.alertStyle == .macOS, store.notificationsEnabled else { return }
        apply(await requestAuthorization(while: { store.alertStyle == .macOS }), to: store)
    }

    /// V7: "Not Now" hides the row until the next launch and never asks by itself.
    private(set) var dismissedThisLaunch = false

    /// Show the one-time prompt when there is an enabled reason to request permission.
    func showsPopoverRow(store: UsageStore) -> Bool {
        store.alertStyle == .macOS && status == .notDetermined && store.notificationsEnabled
            && UsageStore.NotificationPreference.allCases.contains(where: store.isNotificationEnabled)
            && !store.pacePermissionRowHandled && !dismissedThisLaunch
    }

    func dismissForThisLaunch() {
        dismissedThisLaunch = true
    }

    /// The row's click: it is used up whatever macOS answers, so relaunch never asks again.
    func allowFromPopover(store: UsageStore) async {
        guard store.alertStyle == .macOS else { return }
        store.markPacePermissionRowHandled()
        apply(await requestAuthorization(while: { store.alertStyle == .macOS }), to: store)
    }
}

/// R9 / V7: permission prompt with Allow and Not Now. One footer
/// line above the footer, set off from the card list by a hairline.
struct PacePermissionRow: View {
    let store: UsageStore
    let model: PacePermissionModel
    @Environment(\.colorScheme) private var scheme

    static let text = "Notifications need macOS permission."
    static let action = "Allow"
    static let dismiss = "Not Now"

    var body: some View {
        HStack(spacing: PDS.Space.s) {
            Image(systemName: "bell.badge")
                .font(PopoverLedgerType.sentence)
                .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                .accessibilityHidden(true)
            Text(Self.text)
                .font(PopoverLedgerType.sentence)
                .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: PDS.Space.xs)
            Button(Self.dismiss) { model.dismissForThisLaunch() }
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .accessibilityIdentifier("popover.pacePermissionDismiss")
            Button(Self.action) {
                Task { await model.allowFromPopover(store: store) }
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .accessibilityIdentifier("popover.pacePermission")
        }
        .frame(height: LedgerMetrics.permissionRowHeight)
        .overlay(alignment: .top) {
            // The footer's own hairline, so the row reads as part of the footer, not a card.
            Rectangle().fill(PDS.Ink.separator).frame(height: PDS.Metrics.dividerSlot / 2)
                .padding(.horizontal, -LedgerMetrics.margin)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Banner actions (§3.9)

/// What a banner action did, for tests and the QA log.
enum PaceBannerActionOutcome: Equatable {
    case ignored
    case startedSignIn(AccountKey)
    case muted(Int)
    case chooserCancelled
    case openedSettings(SettingsPane, anchor: String?)
}

/// Routes a banner action on the main actor (R8). Every mute is revalidated by the store
/// against the current owner and cycle; a grouped banner asks which limits first.
@MainActor
struct PaceBannerActionRouter {
    static let toleranceAnchor = "general.paceTolerance"

    let store: UsageStore
    let openSettings: @MainActor (SettingsPane, String?) -> Void
    let chooseLimits: @MainActor ([UsageStore.PaceMuteChoice]) -> [PaceBannerPayload.Limit]?
    var recoverSignIn: (@MainActor (SetupRecoveryAction, ProviderAccount, @escaping () -> Void) -> Void)?
    var presentStandaloneSignInConfirmation: ((SetupHandoffPurpose) -> Bool)?

    @discardableResult
    func handle(_ request: PaceBannerActionRequest) -> PaceBannerActionOutcome {
        // M6 (fix round 4): every banner action ends with a sweep of delivered banners, so the
        // clicked one (by macOS's request identifier) and any other listing a muted limit go.
        defer { store.reconcilePaceBanners() }
        switch request.actionIdentifier {
        case SignOutBanner.action:
            guard let id = request.requestIdentifier,
                  let recovery = store.signOutNotificationRecovery(for: id) else { return .ignored }
            let refresh = { store.refreshAccountNow(recovery.account.key) }
            if let recoverSignIn {
                recoverSignIn(recovery.action, recovery.account, refresh)
            } else {
                SetupSessions.performRecovery(
                    recovery.action, for: recovery.account, fromNotification: true,
                    presentStandaloneConfirmation: presentStandaloneSignInConfirmation, onRetry: refresh
                )
            }
            return .startedSignIn(recovery.account.key)
        case PaceBannerCategory.Action.mute:
            guard let payload = request.payload else { return .ignored }
            return .muted(store.mutePaceLimits(payload.limits))
        case PaceBannerCategory.Action.chooseMute:
            guard let payload = request.payload else { return .ignored }
            let choices = store.paceMuteChoices(for: payload)
            guard !choices.isEmpty else { return .muted(0) }
            if choices.count == 1 { return .muted(store.mutePaceLimits(choices.map(\.limit))) }
            guard let chosen = chooseLimits(choices) else { return .chooserCancelled }
            return .muted(store.mutePaceLimits(chosen))
        case PaceBannerCategory.Action.adjustLimits:
            openSettings(.general, Self.toleranceAnchor)
            return .openedSettings(.general, anchor: Self.toleranceAnchor)
        case PaceBannerCategory.Action.notificationSettings:
            openSettings(.notifications, nil)
            return .openedSettings(.notifications, anchor: nil)
        default:
            return .ignored
        }
    }
}

/// §3.9 / R2: the grouped banner's limit chooser. A small alert with one checkbox per limit.
@MainActor
enum PaceMuteChooser {
    static let title = "Mute Until Reset"
    static let message = "Choose the limits to keep quiet until they reset."
    /// The alert's accessory column: never narrower than its message, never wider than the alert.
    static let minWidth: CGFloat = 240
    static let maxWidth: CGFloat = 420

    static func run(_ choices: [UsageStore.PaceMuteChoice]) -> [PaceBannerPayload.Limit]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let boxes = choices.map { choice -> NSButton in
            let box = NSButton(checkboxWithTitle: choice.title, target: nil, action: nil)
            box.state = .on
            return box
        }
        let stack = NSStackView(views: boxes)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = PDS.Space.xs
        // L2: sized from the checkboxes' own fitting size, within the alert's text column.
        let fitting = stack.fittingSize
        stack.frame = NSRect(x: 0, y: 0, width: min(maxWidth, max(minWidth, fitting.width)), height: fitting.height)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Mute")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return zip(choices, boxes).filter { $0.1.state == .on }.map(\.0.limit)
    }
}

// MARK: - Settings anchors

/// "Adjust pace limits…" opens General scrolled to the tolerance card. The anchor waits here
/// until the pane that holds it appears (a closed Settings window opens first).
@MainActor
enum SettingsScrollRequest {
    static var pending: String?

    static func request(_ anchor: String) {
        pending = anchor
        NotificationCenter.default.post(name: .settingsScrollTo, object: anchor)
    }

    static func consume() -> String? {
        defer { pending = nil }
        return pending
    }
}

extension Notification.Name {
    static let settingsScrollTo = Self("Pacemark.settingsScrollTo")
}
