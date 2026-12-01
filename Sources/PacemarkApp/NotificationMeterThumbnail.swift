import AppKit
import PacemarkCore

@MainActor
enum NotificationMeterThumbnail {
    // Fits beside the two lines of banner copy. Keep a 2x raster for Retina banners.
    static let side: CGFloat = 44
    static let scale: CGFloat = 2
    // A square 256px source for the system's circular sender image.
    static let senderSide: CGFloat = 128

    static func image(
        for meter: NotificationMeter, percentageMode: UsagePercentageMode, tuning: MenuBarMeterTuning,
        palette: MenuBarPalette, side: CGFloat = side
    ) -> CGImage? {
        var tuning = tuning
        tuning.showNumber = false
        tuning.iconSize = .base
        let renderer = MenuBarGaugeRenderer(palette: palette, tuning: tuning, heightLimit: Self.side)
        let artwork = renderer.image(meters: [meter.gauge(percentageMode: percentageMode)])
        let pixels = Int(side * scale)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        // An opaque well keeps the meter readable even if the system appearance changes
        // between posting and opening Notification Center.
        context.setFillColor(PacemarkMeterColorValues.wellBackground(dark: palette.isDarkMenuBar).menuBarColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        // The status-item artwork already includes horizontal room around the ring.
        let fit = side / max(artwork.size.width, artwork.size.height)
        let width = artwork.size.width * fit
        let height = artwork.size.height * fit
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        artwork.draw(in: NSRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height),
                     from: .zero, operation: .sourceOver, fraction: 1)
        return context.makeImage()
    }

    static func png(
        for meter: NotificationMeter, percentageMode: UsagePercentageMode, tuning: MenuBarMeterTuning,
        palette: MenuBarPalette, side: CGFloat = side
    ) -> Data? {
        image(for: meter, percentageMode: percentageMode, tuning: tuning, palette: palette, side: side)
            .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
