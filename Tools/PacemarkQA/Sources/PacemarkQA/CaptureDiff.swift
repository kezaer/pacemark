import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func compareCaptures(reference: String, actual: String, diff: String) throws {
    let expected = try CapturePixels(path: reference)
    let candidate = try CapturePixels(path: actual)
    let width = max(expected.width, candidate.width)
    let height = max(expected.height, candidate.height)
    var marked = [UInt8](repeating: 255, count: width * height * 4)
    var differences = 0
    for y in 0..<height {
        for x in 0..<width {
            let output = (y * width + x) * 4
            guard x < expected.width, x < candidate.width, y < expected.height, y < candidate.height else {
                differences += 1
                marked[output + 1] = 0
                continue
            }
            let before = (y * expected.width + x) * 4
            let after = (y * candidate.width + x) * 4
            let red = abs(Int(expected.bytes[before]) - Int(candidate.bytes[after]))
            let green = abs(Int(expected.bytes[before + 1]) - Int(candidate.bytes[after + 1]))
            let blue = abs(Int(expected.bytes[before + 2]) - Int(candidate.bytes[after + 2]))
            let delta = max(red, green, blue)
            if delta > 8 {
                differences += 1
                marked[output + 1] = 32
                marked[output + 2] = 96
            } else {
                for channel in 0..<3 { marked[output + channel] = candidate.bytes[after + channel] / 3 }
            }
        }
    }
    let fraction = Double(differences) / Double(width * height)
    let sameSize = expected.width == candidate.width && expected.height == candidate.height
    print("\(URL(fileURLWithPath: actual).lastPathComponent): \(differences) differing pixels (\(fraction.formatted(.percent)))")
    // Allow small antialiasing differences, while moved glyphs and borders still fail.
    if !sameSize || fraction > 0.0015 {
        let image = try marked.withUnsafeMutableBytes { bytes in
            guard let context = CapturePixels.context(width: width, height: height, data: bytes.baseAddress),
                  let image = context.makeImage() else { throw Failure("Could not create capture diff") }
            return image
        }
        guard let output = CGImageDestinationCreateWithURL(URL(fileURLWithPath: diff) as CFURL,
                                                            UTType.png.identifier as CFString, 1, nil)
        else { throw Failure("Could not open \(diff)") }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw Failure("Could not write \(diff)") }
        throw Failure("Ledger capture differs from the reference. See \(diff)")
    }
}

private struct CapturePixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init(path: String) throws {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure("Could not decode \(path)") }
        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        try buffer.withUnsafeMutableBytes { bytes in
            guard let context = Self.context(width: width, height: height, data: bytes.baseAddress)
            else { throw Failure("Could not read pixels at \(path)") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.width = width
        self.height = height
        bytes = buffer
    }

    static func context(width: Int, height: Int, data: UnsafeMutableRawPointer?) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
