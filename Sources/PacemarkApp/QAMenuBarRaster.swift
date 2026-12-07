import AppKit
import PacemarkCore

/// Offscreen rendering for the QA matrix. No status item, window or provider is created.
@MainActor
enum QAMenuBarRaster {
    static func run(in directory: URL) throws {
        var rows: [String] = ["icon,text,weight,number,tick,stroke,mark,appearance,scale,width,height,painted"]
        var missingPaint = 0
        let badge = MenuBarMeterSelection.Item.trimmedLabel("WWWWWWWW")
        let epoch = Date(timeIntervalSince1970: 0)
        let pace = MenuBarPace(usedFraction: 0, duration: 100, reset: epoch.addingTimeInterval(60), now: epoch)
        let reading = MenuBarMeter(summary: .init(text: "100%", providerID: .codex, detail: "Weekly", isNeutral: false),
                                   fill: 1, isLiveReading: true, glyph: .providerMark(.codex), badge: badge,
                                   pace: pace)
        let signedOut = MenuBarMeter(summary: .init(text: "", providerID: .grok, detail: "Billing period",
                                                    isNeutral: true, needsAttention: true),
                                     fill: nil, glyph: ProviderID.grok.subscriptionGlyph)
        for tuning in tunings {
            let key: [String] = [String(tuning.iconSize.rawValue), tuning.textSize.rawValue, tuning.labelWeight.rawValue,
                                 String(tuning.showNumber), String(tuning.showPaceTick), String(tuning.ringLineWidth),
                                 String(tuning.markScale)]
            for dark in [false, true] {
                let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark), tuning: tuning, heightLimit: 24)
                let strip = renderer.strip(meters: [reading, signedOut])
                let rangesFit = strip.ranges.count == 2 && strip.ranges.allSatisfy {
                    $0.lowerBound >= 0 && $0.upperBound <= strip.image.size.width
                }
                for scale in [1, 2] {
                    let bitmap = try MenuBarRenderHarness.rasterize(strip.image, scale: scale)
                    let painted = bitmap.bitmapData.map { bytes in
                        stride(from: 3, to: bitmap.bytesPerRow * bitmap.pixelsHigh, by: 4).contains {
                            bytes[$0] > 0
                        }
                    } ?? false
                    if !painted || !rangesFit { missingPaint += 1 }
                    let values = key + [dark ? "dark" : "light", String(scale), String(bitmap.pixelsWide),
                                        String(bitmap.pixelsHigh), String(painted && rangesFit)]
                    rows.append(values.joined(separator: ","))
                }
            }
        }
        try rows.joined(separator: "\n").appending("\n").write(
            to: directory.appendingPathComponent("raster-matrix.csv"), atomically: true, encoding: .utf8
        )
        print("QA raster matrix: \(rows.count - 1) captures, \(missingPaint) invalid")
        if missingPaint > 0 { throw CocoaError(.fileWriteUnknown) }
    }

    private static var tunings: [MenuBarMeterTuning] {
        var result: [MenuBarMeterTuning] = []
        for icon in MenuBarMeterTuning.IconSize.allCases {
            for size in MenuBarMeterTuning.TextSize.allCases {
                for weight in MenuBarMeterTuning.LabelWeight.allCases {
                    for number in [false, true] {
                        for tick in [false, true] {
                            for stroke in MenuBarMeterTuning.ringWidths {
                                for mark in MenuBarMeterTuning.markScales {
                                    result.append(.init(showNumber: number, labelWeight: weight, showPaceTick: tick,
                                                        ringLineWidth: stroke, markScale: mark, iconSize: icon, textSize: size))
                                }
                            }
                        }
                    }
                }
            }
        }
        return result
    }
}
