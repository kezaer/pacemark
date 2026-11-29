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

    init(client: any NotificationAuthorizing) {
        self.client = client
    }

    func authorizationStatus() async -> NotificationAuthorization {
        let status = await client.authorizationStatus()
        self.status = status
        return status
    }

    /// One request at a time: a second caller waits for the first and gets its answer.
    func requestAuthorization() async -> NotificationAuthorization {
        if let inFlight { return await inFlight.value }
        let client = client
        let task = Task { await client.requestAuthorization() }
        inFlight = task
        let result = await task.value
        inFlight = nil
        status = result
        return result
    }

    func openSystemSettings() {
        client.openSystemSettings()
    }

    /// Reads the status (never asks) and applies R9: a denial turns every switch off, the pace
    /// switches remembered for a re-grant; a grant restores them.
    func refresh(store: UsageStore) async {
        apply(await authorizationStatus(), to: store)
    }

    func apply(_ status: NotificationAuthorization, to store: UsageStore) {
        self.status = status
        switch status {
        case .denied: NotificationsSettingsInteractions.turnAllOff(store)
        case .authorized: store.restorePaceSwitchesAfterGrant()
        case .notDetermined, .unavailable: break
        }
    }

    /// R9: the one-time popover row, while permission is undecided and a pace switch is on.
    func showsPopoverRow(store: UsageStore) -> Bool {
        status == .notDetermined && store.paceNotificationsWanted && !store.pacePermissionRowHandled
    }

    /// The row's click: it is used up whatever macOS answers, so relaunch never asks again.
    func allowFromPopover(store: UsageStore) async {
        store.markPacePermissionRowHandled()
        apply(await requestAuthorization(), to: store)
    }
}

/// R9: "Pace notifications are on. Allow them in macOS". One footer line, shown once.
struct PacePermissionRow: View {
    let store: UsageStore
    let model: PacePermissionModel
    @Environment(\.colorScheme) private var scheme

    static let text = "Pace notifications are on."
    static let action = "Allow them in macOS"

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
            Spacer(minLength: PDS.Space.xs)
            Button(Self.action) {
                Task { await model.allowFromPopover(store: store) }
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .accessibilityIdentifier("popover.pacePermission")
        }
        .frame(height: LedgerMetrics.footerHeight)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Banner actions (§3.9)

/// What a banner action did, for tests and the QA log.
enum PaceBannerActionOutcome: Equatable {
    case ignored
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

    @discardableResult
    func handle(_ request: PaceBannerActionRequest) -> PaceBannerActionOutcome {
        switch request.actionIdentifier {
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
    static let title = "Mute until reset"
    static let message = "Choose the limits to keep quiet until they reset."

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
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: CGFloat(boxes.count) * 22)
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
