#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import PacemarkCore
import SwiftUI

@MainActor
final class FirstLaunchImport: NSObject, NSWindowDelegate {
    private static var presenter: FirstLaunchImport?
    private static var imported = false
    private let loginChoice = ImportLoginChoice()
    private static let sourceID = "com.kylezantos.headroom"
    private var window: NSWindow?

    static func run(bundleID: String? = Bundle.main.bundleIdentifier,
                    inert: Bool = AppComposition.usesIsolatedServices(),
                    importPreferences: @MainActor () -> Bool = importPreferences) {
        guard bundleID == "com.kezaer.pacemark", !inert else { return }
        imported = importPreferences()
    }

    private static func importPreferences() -> Bool {
        let defaults = UserDefaults.standard
        return PacemarkImport.apply(from: {
            CFPreferencesCopyMultiple(nil, sourceID as CFString, kCFPreferencesCurrentUser,
                                      kCFPreferencesAnyHost) as? [String: Any] ?? [:]
        }, to: defaults, domain: "com.kezaer.pacemark")
    }

    static func showIfImported() {
        guard imported else { return }
        imported = false
        let presenter = FirstLaunchImport()
        Self.presenter = presenter
        presenter.show()
    }

    private func show() {
        let defaults = UserDefaults.standard
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.sourceID)
        let warn = PacemarkImport.warnAboutRunningApp(running: !running.isEmpty, defaults: defaults)
        let notice = PacemarkImportNotice(running: warn, loginChoice: loginChoice) { choice in
            if warn {
                if choice { running.forEach { $0.terminate() } }
                else { defaults.set(true, forKey: PacemarkImport.keepBoth) }
            }
            self.window?.close()
        }
        let panel = NSWindow(contentViewController: NSHostingController(rootView: notice))
        panel.styleMask = [.titled, .closable]
        panel.title = "Welcome to Pacemark"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        window = panel
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        do { try loginChoice.apply(to: LaunchAtLogin()) }
        catch { NSApp.presentError(error) }
        window = nil
        Self.presenter = nil
    }
}

@MainActor @Observable
final class ImportLoginChoice {
    var enabled = true

    func apply(to launchControl: any LaunchAtLoginControlling) throws {
        try launchControl.setEnabled(enabled)
    }
}

struct PacemarkImportNotice: View {
    private static let contentInset: CGFloat = 20
    // The one-time notice leaves room for its explanation and both actions.
    private static let noticeWidth: CGFloat = 380
    private static let iconSize: CGFloat = 40
    static let footerBand = PDSOpticalLayout.Band(height: PDS.Metrics.control, edges: [
        // The final row centers the regular native buttons in the control band.
        PDSOpticalLayout.centeredControl(
            height: NSButton(title: "OK", target: nil, action: nil).fittingSize.height,
            in: PDS.Metrics.control
        ),
    ])
    static let footerInset = PDSOpticalLayout.insets(for: footerBand, target: contentInset).bottom
    let running: Bool
    @Bindable var loginChoice: ImportLoginChoice
    let finish: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PDS.Space.m) {
            SettingsAppIcon(size: Self.iconSize)
            Text("Imported your settings and accounts from your previous app.")
            Toggle("Open Pacemark at login", isOn: $loginChoice.enabled).toggleStyle(.checkbox)
            Text("If your previous app opens at login, its login item stays until you remove it in System Settings.")
                .foregroundStyle(PDS.Ink.inkSecondary)
            if running { Text("Your previous app is running. Both apps will read the same accounts.") }
            PDSSheetFooter {
                if running { Button("Quit Previous App") { finish(true) } }
                Button(running ? "Keep Both" : "OK") { finish(false) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.regular)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: PDS.Metrics.control)
        }
        .padding(.horizontal, Self.contentInset)
        .padding(.top, Self.contentInset)
        .padding(.bottom, Self.footerInset)
        .frame(width: Self.noticeWidth)
        .fixedSize(horizontal: false, vertical: true)
    }
}
