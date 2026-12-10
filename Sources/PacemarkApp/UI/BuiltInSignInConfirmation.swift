import AppKit
import Observation
import SwiftUI
import PacemarkCore

/// D7/AE7 (OpenCode plan): the warning before a built-in OpenCode sign-in. Every path that
/// starts one — Sign In, Sign In Again, Try Again and Sign Out & Set Up Again, from the
/// popover or Settings — goes through `SetupSessions.openSetup` or `resetSetup`, which park
/// the start here instead of opening Terminal. The dialog is shown every time and nothing is
/// remembered. Cancel opens nothing; extra accounts never come here.
///
/// The request is parked centrally because the start can come from many rows; the dialog is
/// drawn by whichever surface's window was key when it arrived, so the popover and Settings
/// never both present it.
@MainActor
@Observable
final class BuiltInSignInConfirmation {
    static let shared = BuiltInSignInConfirmation()

    struct Request: Identifiable, Equatable {
        let id: UUID
        let account: ProviderAccount
        let purpose: SetupHandoffPurpose
        /// The `BuiltInSignInConfirmationModifier` that draws this request, or nil when no
        /// surface is mounted (tests confirm or cancel directly).
        let presenter: UUID?
        let onRetry: () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    /// One mounted surface able to draw the dialog.
    struct PresenterCandidate: Equatable {
        let id: UUID
        let isKey: Bool
        let isVisible: Bool
    }

    private(set) var pending: Request?
    @ObservationIgnored private var presenters: [(id: UUID, view: WeakView)] = []

    func request(
        account: ProviderAccount, purpose: SetupHandoffPurpose, onRetry: @escaping () -> Void,
        prefersStandalone: Bool = false, presentStandalone: ((SetupHandoffPurpose) -> Bool)? = nil
    ) {
        let candidates = presenters.compactMap { entry -> PresenterCandidate? in
            guard let window = entry.view.value?.window else { return nil }
            return PresenterCandidate(id: entry.id, isKey: window.isKeyWindow, isVisible: window.isVisible)
        }
        let request = Request(
            id: UUID(),
            account: account,
            purpose: purpose,
            presenter: Self.choosePresenter(from: candidates),
            onRetry: onRetry
        )
        if (prefersStandalone || request.presenter == nil), let presentStandalone {
            pending = nil
            let present: @MainActor @Sendable () -> Void = { [weak self] in
                if presentStandalone(purpose) { self?.confirm(request) }
            }
            // A notification action can arrive on the main executor. The native alert
            // must run outside that job so its modal loop can service other app work.
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { present() }
            }
        } else {
            pending = request
        }
    }

    static func runAlert(for purpose: SetupHandoffPurpose) -> Bool {
        let (alert, confirmResponse) = makeAlert(for: purpose)
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == confirmResponse
    }

    static func makeAlert(for purpose: SetupHandoffPurpose) -> (NSAlert, NSApplication.ModalResponse) {
        let alert = NSAlert()
        alert.messageText = title(for: purpose)
        alert.informativeText = message(for: purpose)
        let confirmResponse: NSApplication.ModalResponse
        if purpose == .reset {
            let cancel = alert.addButton(withTitle: "Cancel")
            let confirm = alert.addButton(withTitle: confirmLabel(for: purpose))
            confirm.hasDestructiveAction = true
            alert.layout()
            alert.window.defaultButtonCell = nil
            confirm.keyEquivalent = ""
            cancel.keyEquivalent = "\u{1b}"
            confirmResponse = .alertSecondButtonReturn
        } else {
            alert.addButton(withTitle: confirmLabel(for: purpose))
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.layout()
            confirmResponse = .alertFirstButtonReturn
        }
        return (alert, confirmResponse)
    }

    /// Give the dialog to the visible key window, or another visible surface.
    nonisolated static func choosePresenter(from candidates: [PresenterCandidate]) -> UUID? {
        candidates.last { $0.isKey && $0.isVisible }?.id
            ?? candidates.last(where: \.isVisible)?.id
    }

    /// Runs the parked start for real. Uses the request it is handed, not `pending`, so the
    /// dialog's own dismissal (which clears `pending`) can land first without losing it.
    func confirm(_ request: Request) {
        if pending?.id == request.id { pending = nil }
        switch request.purpose {
        case .reset:
            SetupSessions.resetSetup(for: request.account, confirmed: true)
        default:
            SetupSessions.openSetup(for: request.account, onRetry: request.onRetry, confirmed: true)
        }
    }

    func cancel(_ request: Request) {
        if pending?.id == request.id { pending = nil }
    }

    /// Test seam: drop any parked request.
    func reset() { pending = nil }

    fileprivate func register(_ id: UUID, view: NSView) {
        presenters.removeAll { $0.id == id || $0.view.value == nil }
        presenters.append((id, WeakView(value: view)))
    }

    fileprivate func unregister(_ id: UUID) {
        presenters.removeAll { $0.id == id || $0.view.value == nil }
    }

    struct WeakView { weak var value: NSView? }

    // MARK: Copy

    static func title(for purpose: SetupHandoffPurpose) -> String {
        purpose == .reset ? "Sign out and set up again?" : "Sign in to OpenCode Console?"
    }

    static func confirmLabel(for purpose: SetupHandoffPurpose) -> String {
        purpose == .reset ? "Sign Out and Set Up Again" : "Sign In"
    }

    static func message(for purpose: SetupHandoffPurpose) -> String {
        purpose == .reset ? SettingsCopy.opencodeBuiltInResetWarning : SettingsCopy.opencodeBuiltInSignInWarning
    }
}

/// Draws `BuiltInSignInConfirmation`'s dialog on one surface. Attached once to the popover
/// root and once to the Settings root.
struct BuiltInSignInConfirmationModifier: ViewModifier {
    @State private var registration = BuiltInSignInPresenterRegistration()
    private let center = BuiltInSignInConfirmation.shared

    func body(content: Content) -> some View {
        let request = center.pending.flatMap { $0.presenter == registration.id ? $0 : nil }
        content
            .background(PresenterViewReader { registration.resolved($0, in: center) })
            .onAppear { registration.appeared(in: center) }
            .onDisappear { registration.disappeared(in: center) }
            .confirmationDialog(
                request.map { BuiltInSignInConfirmation.title(for: $0.purpose) } ?? "",
                isPresented: Binding(
                    get: { request != nil },
                    set: { if !$0, let request { center.cancel(request) } }
                ),
                titleVisibility: .visible,
                presenting: request
            ) { request in
                Button(BuiltInSignInConfirmation.confirmLabel(for: request.purpose),
                       role: request.purpose == .reset ? .destructive : nil) {
                    center.confirm(request)
                }
                if request.purpose == .reset {
                    Button("Cancel", role: .cancel) { center.cancel(request) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { center.cancel(request) }
                }
            } message: { request in
                Text(BuiltInSignInConfirmation.message(for: request.purpose))
                    .fixedSize(horizontal: false, vertical: true)
            }
    }
}

/// The popover reuses its hosting view across opens, but presents only while visible.
@MainActor
final class BuiltInSignInPresenterRegistration {
    let id = UUID()
    private weak var view: NSView?
    private var isAppeared = false

    func resolved(_ view: NSView, in center: BuiltInSignInConfirmation) {
        self.view = view
        if isAppeared { center.register(id, view: view) }
    }

    func appeared(in center: BuiltInSignInConfirmation) {
        isAppeared = true
        if let view { center.register(id, view: view) }
    }

    func disappeared(in center: BuiltInSignInConfirmation) {
        isAppeared = false
        center.unregister(id)
    }
}

extension View {
    func builtInSignInConfirmation() -> some View {
        modifier(BuiltInSignInConfirmationModifier())
    }
}

/// Hands the modifier its hosting view, so the center can ask which window is key.
private struct PresenterViewReader: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
