import AppKit
import CoreText

private struct TextProbe: Decodable {
    let text: String
    let size: CGFloat
    let weight: String
    let design: String
    let maskScale: Int?
}

private struct ShapedText: Encodable {
    let font: String
    let advance: CGFloat
    let capHeight: CGFloat
    let ink: [CGFloat]
    let columnCoverage: [Int]?
}

private func glyphCoverage(_ line: CTLine, ink: CGRect, scale: Int) -> [Int]? {
    guard !ink.isNull, !ink.isEmpty, [1, 2].contains(scale) else { return nil }
    let inset = 2
    let width = Int(ceil(ink.width * CGFloat(scale))) + 2 * inset
    let height = Int(ceil(ink.height * CGFloat(scale))) + 2 * inset
    guard width <= 4096, height <= 256,
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    context.setShouldSmoothFonts(false)
    context.setFillColor(gray: 1, alpha: 1)
    let factor = CGFloat(scale)
    context.scaleBy(x: factor, y: factor)
    context.textPosition = CGPoint(x: CGFloat(inset) / factor - ink.minX, y: CGFloat(inset) / factor - ink.minY)
    CTLineDraw(line, context)
    var columns = [Int](repeating: 0, count: width)
    for y in 0..<height {
        for x in 0..<width where data[y * context.bytesPerRow + x] >= 64 {
            columns[x] += 1
        }
    }
    guard let first = columns.firstIndex(where: { $0 > 0 }),
          let last = columns.lastIndex(where: { $0 > 0 }) else { return nil }
    return Array(columns[first...last])
}

func textMetrics() throws {
    let probes = try JSONDecoder().decode([TextProbe].self, from: FileHandle.standardInput.readDataToEndOfFile())
    let result = probes.map { probe in
        let weight: NSFont.Weight = probe.weight == "semibold" ? .semibold : .regular
        let font = switch probe.design {
        case "monospacedDigits": NSFont.monospacedDigitSystemFont(ofSize: probe.size, weight: weight)
        case "monospaced": NSFont.monospacedSystemFont(ofSize: probe.size, weight: weight)
        default: NSFont.systemFont(ofSize: probe.size, weight: weight)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: probe.text, attributes: attributes))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return ShapedText(font: font.fontName, advance: CTLineGetTypographicBounds(line, nil, nil, nil),
                          capHeight: font.capHeight,
                          ink: ink.isNull ? [] : [ink.minX, ink.minY, ink.width, ink.height],
                          columnCoverage: probe.maskScale.flatMap { glyphCoverage(line, ink: ink, scale: $0) })
    }
    let data = try JSONEncoder().encode(result)
    print(String(decoding: data, as: UTF8.self))
}
