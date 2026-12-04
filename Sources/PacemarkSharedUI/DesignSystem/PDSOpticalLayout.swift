import Foundation

#if os(macOS)
import AppKit
#endif

/// Optical coordinates are measured down from the top of a content band.
/// Include only the rails and boxes that are visible in that band.
public enum PDSOpticalLayout {
  public enum Edge: Sendable {
    case capRail(CGFloat)
    case textBaseline(CGFloat)
    case controlBox(ClosedRange<CGFloat>)
    case groupRuleEdge(CGFloat)
  }

  public struct Band: Sendable {
    public let height: CGFloat
    public let top: CGFloat
    public let bottom: CGFloat

    public init(height: CGFloat, edges: [Edge]) {
      self.height = height
      var tops: [CGFloat] = []
      var bottoms: [CGFloat] = []
      for edge in edges {
        switch edge {
        case .capRail(let y): tops.append(y)
        case .textBaseline(let y), .groupRuleEdge(let y): bottoms.append(y)
        case .controlBox(let span):
          tops.append(span.lowerBound)
          bottoms.append(span.upperBound)
        }
      }
      top = tops.min() ?? 0
      bottom = bottoms.max() ?? height
    }

    public var bottomClearance: CGFloat { height - bottom }
  }

  public struct Insets: Sendable {
    public let top: CGFloat
    public let bottom: CGFloat
    /// The shift within the band's layout frame when the hit area needs extra room.
    public let contentOffset: CGFloat
  }

  public static func insets(
    for band: Band, target: CGFloat, minimumBottom: CGFloat = 0
  ) -> Insets {
    let opticalBottom = target - band.bottomClearance
    let bottom = max(opticalBottom, minimumBottom)
    let offset = bottom - opticalBottom
    return Insets(top: target - band.top - offset, bottom: bottom, contentOffset: offset)
  }

  public static func centeredControl(height: CGFloat, in bandHeight: CGFloat) -> Edge {
    .controlBox(((bandHeight - height) / 2)...((bandHeight + height) / 2))
  }

  #if os(macOS)
  public struct TextMetrics: Sendable {
    let ascender: CGFloat
    let capHeight: CGFloat
    public let lineHeight: CGFloat

    public init(font: NSFont) {
      // SwiftUI rounds each side of its text line box to whole points.
      ascender = ceil(font.ascender)
      capHeight = font.capHeight
      lineHeight = ascender + ceil(-font.descender) + ceil(font.leading)
    }

    public func capRail(firstBaseline: CGFloat) -> Edge {
      .capRail(firstBaseline - capHeight)
    }

    public var baselineClearance: CGFloat { lineHeight - ascender }

    public func capCenter(in height: CGFloat) -> CGFloat {
      baseline(in: height) - capHeight / 2
    }

    public func baseline(in height: CGFloat, lines: Int = 1, offset: CGFloat = 0) -> CGFloat {
      let textHeight = CGFloat(lines) * lineHeight
      return (height - textHeight) / 2 + textHeight - lineHeight + ascender + offset
    }
  }
  #endif
}
