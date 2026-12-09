#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import PacemarkCore

struct ProviderLogoView: View {
    let providerID: ProviderID
    var size: CGFloat = 16
    /// Drop the slot's trailing slack and take the mark's own ink width, for a mark set
    /// *beside* text with no shared axis to hold — the pill cards' centred names, where the
    /// slack read as extra gap, widest on the narrow Cursor and Grok marks.
    var hugsInk = false
    var measuresLeadingEdge = false
    var alignment: Alignment = .center
    var glyph: MenuBarGlyphKind? = nil
    var isLedgerHeader = false

    @Environment(\.colorScheme) private var scheme

    // Ledger padding uses the provider's established optical height inside the shared slot.
    // A replacement glyph applies its optical correction to that height.
    nonisolated static func ledgerHeaderInkHeight(for provider: ProviderID) -> CGFloat {
        let height = CGFloat(PacemarkBrandMark.markSize(for: provider.raw, slot: Double(PDS.Metrics.providerMark)).height)
        guard let key = provider.subscriptionGlyph.markKey, key != provider.raw else { return height }
        return height * CGFloat(PacemarkBrandMark.massCorrection(for: key))
    }

    var body: some View {
        // OA2: the SVGs are trimmed to their ink, so the mark's rendered size is the shared
        // measured rule (`PacemarkBrandMark`) rather than a per-provider guess — larger ink
        // dimension = 13/15 of the slot, aspect preserved. The mark is centred in its slot
        // (Sep 2026): the marks differ in width by up to 3pt, and a shared left edge put all
        // of that difference into the gap before the title, which is the gap the eye reads.
        // Vertical centring already lines the mark up on the title's cap.
        let glyph = glyph ?? .providerMark(providerID)
        let slot = isLedgerHeader ? PDS.Metrics.providerMark : size
        let mark = PacemarkBrandMark.markSize(for: glyph.markKey ?? providerID.raw, slot: Double(slot))
        let markHeight = isLedgerHeader ? Self.ledgerHeaderInkHeight(for: providerID) : CGFloat(mark.height)
        let markWidth = isLedgerHeader ? markHeight * CGFloat(mark.width / mark.height) : CGFloat(mark.width)
        Group {
            if let image = BrandIconImage.image(for: glyph, scheme: scheme) {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(image.isTemplate ? .template : .original)
                    .scaledToFit()
                    .foregroundStyle(PDS.Ink.ink)
                    .saturation(image.isTemplate || scheme != .dark ? 1
                        : PacemarkBrandMark.darkSurfaceSaturation(for: glyph.markKey ?? providerID.raw))
            } else {
                Image(systemName: ProviderStyle.symbol(for: providerID))
                    .font(PDS.Typography.secondary.weight(.semibold))
                    .foregroundStyle(ProviderStyle.accent(for: providerID))
            }
        }
        .frame(width: markWidth, height: markHeight)
        .accessibilityHidden(true)
        .overlay {
            if measuresLeadingEdge {
                Color.clear.accessibilityElement(children: .ignore)
                    .accessibilityLabel("Provider mark")
                    .accessibilityIdentifier("ledger.providerMark")
            }
        }
        .frame(width: hugsInk ? markWidth : slot, height: slot, alignment: alignment)
    }
}

enum BrandIconImage {
    /// PA15: the bake below is a bundle lookup, an SVG decode, and a 256px offscreen
    /// rasterization, and it ran from `body` — up to ~24 marks every time the popover opens,
    /// on a surface whose entrance animation was deleted because any delay there reads as
    /// latency. Same static cache as `VesselGlyph`, keyed on the two things that change the
    /// bitmap: which provider, and which of the light/dark monochrome pairs is showing.
    @MainActor private static var cache: [Key: NSImage] = [:]

    private struct Key: Hashable {
        let glyph: MenuBarGlyphKind
        let isDark: Bool
    }

    @MainActor
    static func image(for glyph: MenuBarGlyphKind, scheme: ColorScheme) -> NSImage? {
        let key = Key(glyph: glyph, isDark: scheme == .dark)
        if let cached = cache[key] { return cached }
        guard let baked = bake(for: glyph, scheme: scheme) else { return nil }
        cache[key] = baked
        return baked
    }

    private static func bake(for glyph: MenuBarGlyphKind, scheme: ColorScheme) -> NSImage? {
        guard let name = ProviderStyle.svgResourceName(for: glyph, scheme: scheme),
              let url = url(forResource: name),
              let svg = NSImage(contentsOf: url) else {
            return nil
        }
        // The brand SVGs are small (a 9–24pt viewBox). `ImageRenderer` (the marketing hero
        // export) rasterizes nested images at their intrinsic size and upscales — blurring a
        // 10pt mark ~8×. Bake a high-res bitmap once so the offscreen export stays crisp; the
        // live app draws this `.resizable()` and downsamples cleanly, so it's unaffected.
        //
        // OA2: bake at the SVG's own aspect, not a square. `NSImage.draw(in:)` *stretches*
        // rather than letterboxes, so squaring the bake would distort the trimmed non-square
        // marks (Grok, Cursor) instead of preserving the ink box we just measured.
        let side = 256.0
        let aspect = svg.size.height > 0 ? svg.size.width / svg.size.height : 1
        let pixels = aspect >= 1
            ? NSSize(width: side, height: side / aspect)
            : NSSize(width: side * aspect, height: side)
        let hi = NSImage(size: pixels)
        hi.lockFocus()
        svg.draw(in: NSRect(origin: .zero, size: pixels))
        hi.unlockFocus()
        hi.isTemplate = glyph == .xSubscription
        return hi
    }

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
