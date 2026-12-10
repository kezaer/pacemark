#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

/// Sidebar column of the Settings window (R1/R3): identity block on top, then the
/// destinations below it. Their order is read straight off
/// `SettingsPane`, so there is no second list to keep in sync.
///
/// KTD1: the list is a value-driven `List(selection:)`, never `NavigationLink(destination:)`
/// — the latter leaves the detail column blank on the first selection on macOS 15.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane?
    let softwareUpdates: SoftwareUpdateControlling

    @Environment(\.controlActiveState) private var controlState
    @Environment(\.colorScheme) private var scheme

    /// R2M8: the window opens with the destination list focused, so arrow keys move between
    /// rooms without a mouse trip first. Nothing here animates — a keyboard-initiated pane
    /// change rides the same 120ms cross-fade a click does, which is M6B's decision, and
    /// focus itself is instant by construction.
    @FocusState private var listFocused: Bool

    /// L10A: gap between the identity block and the first navigation row.
    private static let navigationGap: CGFloat = PDS.Space.m

    private static let rowContentPadding = PDS.Space.s
    // The 16 pt symbol slot puts the General glyph 2 pt inside the row.
    private static let glyphLeading: CGFloat = 2
    private static let nativeListTopInset: CGFloat = 10
    private static let brandTitle = "Pacemark"

    var body: some View {
        let _ = BenchCounters.hit("SettingsSidebar")
        VStack(alignment: .leading, spacing: .zero) {
            header
                .padding(.top, PDS.Space.xl + PDS.Space.l)
                .padding(.horizontal, PDS.Metrics.nativeSidebarRowInset + Self.rowContentPadding)
                .padding(.bottom, Self.navigationGap - Self.nativeListTopInset)

            List(selection: $selection) {
                ForEach(SettingsPane.allCases) { pane in
                    PDSSidebarRow(pane.label, symbol: pane.symbolName)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.rowContentPadding)
                        .foregroundStyle(selection == pane ? selectionInk : PDS.Ink.ink)
                        .background {
                            if selection == pane {
                                RoundedRectangle(cornerRadius: PDS.Radius.control)
                                    .fill(selectionFill)
                                    .padding(.horizontal, -PDS.Space.xs)
                            }
                        }
                        .background(SidebarSelectionChrome())
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("pane.\(pane.rawValue)")
                        .tag(pane)
                }
            }
            .listStyle(.sidebar)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .focused($listFocused)

            SettingsSidebarActions(softwareUpdates: softwareUpdates)
        }
        // R2M8: focus the destination list when the window opens.
        .defaultFocus($listFocused, true)
    }

    private var selectionInk: Color {
        controlState == .key || scheme == .dark ? .white : .black
    }

    private var selectionFill: Color {
        controlState == .key
            ? Color(nsColor: .selectedContentBackgroundColor).mix(with: .black, by: 0.20)
            : Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
    }

    /// Identity block replacing the removed window title and Done footer (KD3). Text only:
    /// its leading edge is the navigation glyphs' edge, so it reads as the list's heading.
    private var header: some View {
        HStack(spacing: .zero) {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                Text(Self.brandTitle)
                    .font(PDS.Typography.rowTitle)
                    .kerning(-0.2)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, -OpticalLeading.leadingInkBearing(for: Self.brandTitle, size: PDS.Typography.rowTitleSize, weight: .semibold))
                if let version = Self.versionLabel {
                    // Quiet stamp under the name. Hidden under `swift run` (no bundle
                    // Info.plist) rather than showing a placeholder.
                    Text(version)
                        .font(SettingsType.footnote.monospacedDigit())
                        .foregroundStyle(PDS.Ink.inkSecondary)
                        .padding(.leading, -OpticalLeading.leadingInkBearing(for: version, size: PDS.Typography.secondarySize, weight: .regular))
                }
            }
            Spacer(minLength: .zero)
        }
        .padding(.leading, Self.glyphLeading)
        .accessibilityElement(children: .combine)
    }

    /// The sidebar and About share the version stamped in the bundle.
    static var versionLabel: String? { AppVersionLabel.prefixed }
}

/// Keep the table's keyboard and accessibility selection while the row paints its pill.
private struct SidebarSelectionChrome: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var ancestor = superview
            while let view = ancestor {
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    return
                }
                ancestor = view.superview
            }
        }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

extension SettingsPane {
    /// SF Symbol per destination. Kept beside the sidebar rather than in Core: the
    /// enum is the pure identity, the glyph is presentation.
    var symbolName: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .appearance: "rectangle.portrait.topthird.inset.filled"
        case .menuBar: "menubar.rectangle"
        case .pace: "speedometer"
        // R1 (notifications plan): the outline bell, matching the sidebar's outline family.
        case .warmUp: "sunrise"
        case .expiringResets: "clock.arrow.circlepath"
        case .notifications: "bell"
        case .accounts: "person.2"
        case .apiSpend: "key"
        case .agents: "point.3.filled.connected.trianglepath.dotted"
        case .about: "info.circle"
        }
    }

}

/// Observe update progress at the footer, without rebuilding the destination list or
/// app scene when Sparkle changes state. Actions sit outside the selectable navigation.
private struct SettingsSidebarActions: View {
    let softwareUpdates: SoftwareUpdateControlling

    var body: some View {
        if softwareUpdates.canCheckForUpdates,
           let title = softwareUpdates.presentation.availability.title {
            Button(action: softwareUpdates.checkForUpdates) {
                Label(title, systemImage: softwareUpdates.presentation.availability.symbol)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SetupChipButtonStyle(size: .regular))
            .disabled(!softwareUpdates.presentation.canCheckForUpdates)
            .help("Open the Pacemark software updater")
            .padding(.horizontal, PDS.Space.s)
            .padding(.vertical, PDS.Space.m)
        }
    }
}

/// The app's version label, read once from the bundle. Nil under `swift run`.
enum AppVersionLabel {
    static let plain = label(in: Bundle.main.infoDictionary ?? [:])

    static func developmentDescription(in info: [String: Any]) -> String? {
        if let description = info["PacemarkBuildDescription"] as? String, !description.isEmpty {
            return description
        }
        if info["CFBundleShortVersionString"] as? String == "0.0.0" {
            return "0.0.0-dev"
        }
        return nil
    }

    static func label(in info: [String: Any]) -> String? {
        if let description = developmentDescription(in: info) {
            return description
        }
        guard let short = info["CFBundleShortVersionString"] as? String,
              !short.isEmpty else { return nil }
        if let build = info["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }

    /// "v1.0 (1)" — the sidebar identity block's form.
    static var prefixed: String? { plain.map { "v\($0)" } }
}

struct SettingsAppIcon: View {
    let size: CGFloat
    var body: some View {
        if let image = AppIconGlyph.tile {
            Image(nsImage: image)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// Loads the Pacemark mark straight from its bundled SVG (mirrors `ProviderLogoView`'s
/// `BrandIconImage` lookup) so the Settings sidebar always renders crisp, resolution-
/// independent art instead of depending on the OS's cached app-icon snapshot.
enum AppIconGlyph {
    static let image = url(forResource: "pacemark-mark").flatMap(NSImage.init(contentsOf:))
    static let tile = url(forResource: "pacemark-icon").flatMap(NSImage.init(contentsOf:))

    private static func url(forResource name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "svg") {
            return url
        }
        let swiftPMBundleURL = Bundle.main.bundleURL
            .appendingPathComponent("Pacemark_PacemarkApp.bundle")
        return Bundle(url: swiftPMBundleURL)?
            .url(forResource: name, withExtension: "svg")
    }
}
