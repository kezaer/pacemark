import AppKit

/// Measures the hovered Settings plate and the straight part of the shell's lower edge.
enum FooterCapture {
    static let exteriorInset = 4
    private static let tolerance = 8.0 / 255

    private struct Node: Decodable {
        let id: String
        let x: Double
        let y: Double
        let w: Double
        let h: Double
        var maxX: Double { x + w }
        var maxY: Double { y + h }
        var midX: Double { x + w / 2 }
    }

    private struct Report: Decodable {
        let geometry: [Node]
    }

    struct Measurement: Encodable {
        let plateGaps: [Double]
        let sideInsets: [Double]
        let edgeDelta: Double
        let violations: [String]

        var description: String {
            "Plate gaps \(plateGaps[0]) / \(plateGaps[1]) pt, viewport side insets "
                + "\(sideInsets[0]) / \(sideInsets[1]) pt, edge delta \((edgeDelta * 255).rounded())/255"
        }
    }

    static func measure(imagePath: String, reportData: Data, scale: Int) throws -> Measurement {
        let report = try JSONDecoder().decode(Report.self, from: reportData)
        let imageData = try Data(contentsOf: URL(fileURLWithPath: imagePath))
        guard let window = report.geometry.first,
              let viewport = report.geometry.first(where: { $0.id == "popover.cards" }),
              let card = report.geometry.first(where: { $0.id.hasPrefix("popover.card.") }),
              let settings = report.geometry.first(where: { $0.id == "popover.footer.settings" }),
              let refresh = report.geometry.first(where: { $0.id == "popover.footer.refresh" }),
              let image = NSBitmapImageRep(data: imageData),
              scale == 1 || scale == 2 else { throw Failure("Incomplete Ledger footer capture") }

        func pixel(_ points: Double) -> Int { Int((points * Double(scale)).rounded()) }
        let edge = pixel(window.h)
        guard image.pixelsWide == pixel(window.w), image.pixelsHigh == edge + exteriorInset * scale else {
            throw Failure("Ledger footer capture does not match the \(scale)x window and edge crop")
        }
        func brightness(_ x: Int, _ y: Int) throws -> Double {
            guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                throw Failure("Couldn't sample the Ledger footer capture")
            }
            return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        }

        // Contrast against the adjacent gap between targets isolates the plate from any
        // row-wide change in shell brightness. The central strip clears the plate corners.
        let gapX = pixel((refresh.maxX + settings.x) / 2)
        let plateStrip = pixel(settings.midX - 3)..<pixel(settings.midX + 3)
        let rows = try (pixel(card.maxY)..<edge).filter { row in
            let background = try brightness(gapX, row)
            let sum = try plateStrip.reduce(0.0) { try $0 + brightness($1, row) }
            return abs(sum / Double(plateStrip.count) - background) > tolerance
        }
        guard let first = rows.first, let last = rows.last, abs(rows.count - 24 * scale) <= 1,
              rows.count == last - first + 1 else { throw Failure("Couldn't isolate the painted 24 pt Settings plate") }

        let top = first - pixel(card.maxY)
        let bottom = edge - last - 1
        var strongestEdge = 0.0
        // Sample the middle half of the shell, clear of both rounded corners. The
        // preceding interior is flat over the fixture's uniform substrate.
        for x in (image.pixelsWide / 4)..<(3 * image.pixelsWide / 4) {
            let inside = try brightness(x, edge - 4 * scale)
            let outside = try brightness(x, edge + 2 * scale)
            for y in (edge - scale)..<edge {
                strongestEdge = max(strongestEdge, abs(try brightness(x, y) - inside))
            }
            for y in edge..<(edge + scale) {
                strongestEdge = max(strongestEdge, try brightness(x, y) - max(inside, outside))
            }
        }
        func points(_ pixels: Int) -> Double { Double(pixels) / Double(scale) }
        let trailingInset = window.w - viewport.maxX
        var violations: [String] = []
        if strongestEdge > tolerance { violations.append("Ledger popover has a visible bottom hairline") }
        let inset = 8 * scale
        if abs(top - bottom) > 1 || abs(top - inset) > 1 || abs(bottom - inset) > 1 {
            violations.append("Ledger Settings plate must have equal 8 pt gaps above and below")
        }
        if abs(pixel(viewport.x) - inset) > 1 || abs(pixel(trailingInset) - inset) > 1 {
            violations.append("Ledger viewport must have 8 pt side insets")
        }
        return Measurement(plateGaps: [points(top), points(bottom)], sideInsets: [viewport.x, trailingInset],
                           edgeDelta: strongestEdge, violations: violations)
    }
}
