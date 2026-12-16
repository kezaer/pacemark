import AppKit
import PacemarkCore
import SwiftUI

struct MenuBarStatusLabel: View {
    let store: UsageStore
    var appearanceOverride: Bool?
    var callouts: MenuBarCalloutController?
    private var controls = MenuBarMeterControls()
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.menuBarOverflow) private var overflow

    var body: some View {
        let _ = BenchCounters.hit("MenuBarStatusLabel")
        let renderer = MenuBarGaugeRenderer(
            palette: MenuBarPalette(
                isDarkMenuBar: appearanceOverride ?? MenuBarAppearanceMonitor.shared.isDarkMenuBar,
                increasedContrast: contrast == .increased,
                paceColors: store.paceColors
            ), tuning: controls.tuning)
        let presentation = overflow?.presentation ?? .full
        let artwork = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: presentation,
                                           selection: callouts?.meterSelection)
        Image(nsImage: artwork.image)
            .accessibilityLabel(artwork.accessibilityLabel)
            .onChange(of: Widths(full: artwork.fullWidth, displayed: artwork.image.size.width,
                                 withoutPercentages: artwork.widthWithoutPercentages,
                                 presentation: presentation), initial: true) { _, widths in
                overflow?.updateWidths(full: widths.full, displayed: widths.displayed,
                                       withoutPercentages: widths.withoutPercentages, presentation: widths.presentation)
            }
            .onChange(of: artwork.geometry, initial: true) { _, geometry in
                callouts?.artwork = geometry
            }
    }

    private struct Widths: Equatable {
        let full: CGFloat
        let displayed: CGFloat
        let withoutPercentages: CGFloat?
        let presentation: MenuBarOverflowPolicy.Presentation
    }
}

@MainActor
struct MenuBarStatusArtwork {
    let meters: [MenuBarMeter]
    let image: NSImage
    let fullWidth: CGFloat
    let widthWithoutPercentages: CGFloat?
    let accessibilityLabel: String
    let geometry: MenuBarCalloutGeometry

    init(store: UsageStore, renderer: MenuBarGaugeRenderer, presentation: MenuBarOverflowPolicy.Presentation,
         date: Date? = nil, highlighting key: AccountKey? = nil, selection: MenuBarCalloutSelection? = nil) {
        let configured = store.menuBarMeters(at: date)
        let layout = renderer.uniformRingLayout(meters: configured)
        let full = renderer.strip(meters: configured, highlighting: key, selection: selection, layout: layout)
        fullWidth = full.image.size.width
        let withoutPercentages: (image: NSImage, ranges: [Range<CGFloat>])?
        if renderer.tuning.showNumber, store.menuBarMeterSelection.mode == .chosen,
           configured.contains(where: { !$0.summary.isNeutral }) {
            withoutPercentages = renderer.compact.strip(meters: configured, highlighting: key, selection: selection, layout: layout)
        } else {
            withoutPercentages = nil
        }
        if let width = withoutPercentages?.image.size.width, width < full.image.size.width {
            widthWithoutPercentages = width
        } else {
            widthWithoutPercentages = nil
        }
        var displayed = (meters: configured, strip: full)
        if presentation == .withoutPercentages, let withoutPercentages {
            displayed = (configured, withoutPercentages)
        } else if presentation.usesCompactStrip {
            let compactMeters = store.compactMenuBarMeters(at: date)
            let compact = renderer.compact.strip(meters: compactMeters, highlighting: key, selection: selection,
                                                 layout: renderer.compactLayout(matching: layout))
            if presentation.drawsCompactArtwork(fullWidth: fullWidth, compactWidth: compact.image.size.width) {
                displayed = (compactMeters, compact)
            }
        }
        meters = displayed.meters
        image = Self.statusImage(displayed.strip.image)
        geometry = .init(width: image.size.width, meters: meters, ranges: displayed.strip.ranges)

        let description = meters.compactMap(\.accessibilityReading).joined(separator: ". ")
        let readings = description.isEmpty ? "Pacemark" : description
        accessibilityLabel = store.menuBarNeedsSignIn ? "\(readings). Account sign-in required" : readings
    }

    // A drawing-handler image runs CTLineDraw at the host's current transform.
    // CoreGraphics keeps glyph bitmaps for each scale, including intermediate ones.
    // Draw only the selected strip, at the two native display scales.
    private static func statusImage(_ strip: NSImage) -> NSImage {
        guard let standard = MenuBarGaugeRenderer.rasterize(strip, scale: 1),
              let retina = MenuBarGaugeRenderer.rasterize(strip, scale: 2) else { return strip }
        let image = NSImage(size: strip.size)
        image.addRepresentations([standard, retina])
        return image
    }
}

/// The live appearance of the menu bar itself (L1A).
///
/// `MenuBarExtra` hands out no `NSStatusItem`, so there is no supported handle on the status
/// item's button. We find its AppKit window through the same discovery as overflow and
/// observe `effectiveAppearance`. The system sets it from the menu bar's backplate, so it
/// reports dark over a dark wallpaper even when the system appearance is light.
///
/// `NSApp.effectiveAppearance` is deliberately **not** the source: it is the process
/// appearance (which Pacemark's own theme switch pins), and it would answer "light" for the
/// light-system / dark-menu-bar case that this decision exists to fix. It is used only as a
/// first-paint fallback before the status window exists.
@MainActor
@Observable
final class MenuBarAppearanceMonitor {
    static let shared = MenuBarAppearanceMonitor()

    /// Defaults to dark: that is what the menu bar is in most of the day, and it is the
    /// palette that shipped, so the pre-attach frame is never a regression.
    private(set) var isDarkMenuBar = true

    @ObservationIgnored private weak var observedWindow: NSWindow?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var attachTask: Task<Void, Never>?

    private init() {}

    /// Begin (or re-begin) tracking. Safe to call repeatedly — the status item's window is
    /// created after the scene's first paint, and can be torn down and rebuilt, so a lost
    /// window simply restarts the search.
    func start() {
        guard observedWindow == nil else { return }
        attachTask?.cancel()
        attachTask = Task { [weak self] in
            // The status window shows up a runloop turn or two after the scene appears.
            // Poll briefly, then back off; give up rather than spin forever, leaving the
            // process-appearance fallback in place.
            for attempt in 0..<40 {
                guard let self, !Task.isCancelled else { return }
                if self.bind() { return }
                try? await Task.sleep(for: .milliseconds(attempt < 10 ? 100 : 500))
            }
        }
    }

    /// Re-read the current appearance, re-attaching if the status window was replaced.
    /// Called on OS theme flips, which can swap the menu bar backplate without the KVO
    /// having a window to fire from yet.
    func refresh() {
        if observedWindow == nil {
            start()
        } else {
            readCurrentAppearance()
        }
    }

    private func bind() -> Bool {
        guard let window = NSApplication.shared.windows.first(where: { MenuBarPlacement.statusButton(in: $0) != nil }) else {
            readCurrentAppearance()
            return false
        }
        observedWindow = window
        // `.initial` gives us the first value synchronously; later fires cover wallpaper
        // changes, display moves, and OS theme flips.
        observation = window.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.readCurrentAppearance() }
        }
        return true
    }

    private func readCurrentAppearance() {
        guard let window = observedWindow else {
            isDarkMenuBar = Self.isDark(NSApplication.shared.effectiveAppearance)
            return
        }
        // Measured on macOS 26 (2026-09-04): the status window carries no explicit
        // `appearance`, and its `effectiveAppearance` is NOT the inherited process one — it
        // reported `NSAppearanceNameVibrantLight` and then `VibrantDark` while
        // `NSApp.appearance` sat pinned at `NSAppearanceNameDarkAqua` throughout. So this is
        // genuinely the menu bar's backplate and Pacemark's own theme pin does not taint it.
        // The light→dark settle took ~45ms at launch, before the item is drawn.
        isDarkMenuBar = Self.isDark(window.effectiveAppearance)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
