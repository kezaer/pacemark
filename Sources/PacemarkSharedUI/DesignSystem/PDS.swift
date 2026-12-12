import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Visual roles shared by the Mac settings window and the menu bar panel.
public enum PDS {
  public enum Space {
    public static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16,
      xl: CGFloat = 24
  }
  public enum Radius {
    public static let card: CGFloat = 12, chip: CGFloat = 8, control: CGFloat = 6
  }
  public enum Typography {
    public static let paneTitle = Font.system(size: 20, weight: .semibold)
    public static let secondarySize: CGFloat = 11
    public static let smallControlSize: CGFloat = 10
    public static let sectionLabel = Font.system(size: secondarySize, weight: .semibold)
    public static let smallControl = Font.system(size: smallControlSize, weight: .semibold)
    public static let rowTitleSize: CGFloat = 13
    public static let rowTitle = Font.system(size: rowTitleSize, weight: .semibold)
    public static let body = Font.system(size: 13)
    public static let secondary = Font.system(size: secondarySize)
    public static let calloutSize: CGFloat = 12
    public static let callout = Font.system(size: calloutSize)
    // Tabular figures: any value that updates in place or sits in a column (percentages,
    // counts, countdowns, ages, money, clocks) takes one of these, so its width never jiggles.
    // Names and prose stay proportional. AppKit text uses `NSFont.monospacedDigitSystemFont`.
    public static let number = rowTitle.monospacedDigit()
    public static let numberLarge = Font.system(size: 18, weight: .semibold).monospacedDigit()
    public static let numberSmall = secondary.monospacedDigit()
    public static let chipNumber = smallControl.monospacedDigit()
    /// Commands and paths shown for copying, in the system monospaced face.
    public static let code = Font.system(size: 10.5, design: .monospaced)
  }
  public enum SetupChip {
    public static let fontSize = Typography.secondarySize
    public static let font = Font.system(size: fontSize, weight: .semibold)
    public static let smallHorizontalPadding = Space.s
    public static let smallVerticalPadding = Space.xs
  }
  public enum Ink {
    public static let ink = Color.primary, inkSecondary = Color.primary.opacity(0.89),
      inkTertiary = Color.primary.opacity(0.85)
    public static func link(_ scheme: ColorScheme) -> Color {
      scheme == .dark ? Color(red: 180/255, green: 236/255, blue: 1) : Color(red: 0.02, green: 0.28, blue: 0.55)
    }
    public static func paceWarning(_ scheme: ColorScheme) -> Color {
      scheme == .dark ? Color(red: 1, green: 0.77, blue: 0.43) : Color(red: 0.48, green: 0.25, blue: 0)
    }
    public static func paceCritical(_ scheme: ColorScheme) -> Color {
      ProviderStyle.severityColor(for: .critical, scheme: scheme)
    }
    public static let disabledText = Color.primary.opacity(0.68)
    public static let separator = Color.primary.opacity(0.20),
      cardFill = Color.primary.opacity(0.045)
    public static let cardStroke = Color.primary.opacity(0.12), accent = Color.accentColor
  }
  public enum Metrics {
    public static let row: CGFloat = 28, rowCompact: CGFloat = 24, control: CGFloat = 24
    public static let sliderTrackWidth: CGFloat = 160
    public static let cardHorizontalInset = Space.m
    public static let cardVerticalInset = Space.xs
    public static let metadataChipHeight = 2 * Space.s
    public static let compactMetadataChipHeight: CGFloat = 13
    public static let sidebarRow: CGFloat = 28, sidebarIcon: CGFloat = 16
    public static let nativeSidebarRowInset: CGFloat = 16
    public static let sidebarLabelGap = Space.s
    public static let dividerSlot: CGFloat = 1
    public static let sectionHeader: CGFloat = 26
    public static let cardHeader = sectionHeader + Space.xs
    public static let rowMark: CGFloat = 12, providerMark: CGFloat = 14
    // A compact, square hover plate for glyph actions in dense rows.
    public static let compactGlyphTarget: CGFloat = 22
  }
}

/// A single-line section title.
public struct PDSSectionHeader: View {
  @Environment(\.isEnabled) private var enabled
  let title: String
  public init(_ title: String) {
    self.title = title
  }
  public var body: some View {
    Text(title).font(PDS.Typography.sectionLabel.monospacedDigit())
      .foregroundStyle(enabled ? PDS.Ink.inkSecondary : PDS.Ink.disabledText).lineLimit(1)
      .accessibilityAddTraits(.isHeader)
  }

  public static func accountLabel(_ title: String, count: Int, capacity: Int? = nil) -> String {
    if let capacity { return "\(title), \(count) of \(capacity) account slots used" }
    return "\(title), \(count) \(count == 1 ? "account" : "accounts")"
  }
}

/// Reserve a blank table cell that still speaks its status in VoiceOver.
public struct PDSBlankCell: View {
  private let label: String
  private let height: CGFloat

  public init(_ label: String, height: CGFloat = PDS.Space.s) {
    self.label = label
    self.height = height
  }

  public var body: some View {
    Color.clear.frame(height: height)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
      .accessibilityAddTraits(.isStaticText)
      .accessibilityIdentifier("pds.cell.blank")
  }
}

/// A missing limit has visible ink and an explanation for hover and VoiceOver.
public struct PDSUnavailableTableCell: View {
  private let label: String
  private let explanation: String

  public init(_ label: String, explanation: String) {
    self.label = label
    self.explanation = explanation
  }

  public var body: some View {
    Text("–")
      .font(PDS.Typography.number)
      .foregroundStyle(PDS.Ink.disabledText)
      .help(explanation)
      .accessibilityLabel("\(label). \(explanation)")
      .accessibilityIdentifier("pds.cell.unavailable")
  }
}

/// An icon-only native checkbox within a table column.
public struct PDSCheckboxCell: View {
  private static let outlineRadius: CGFloat = 3
  private let label: String
  private let outlined: Bool
  @Binding private var isOn: Bool

  public init(_ label: String, isOn: Binding<Bool>, outlined: Bool = false) {
    self.label = label
    self.outlined = outlined
    _isOn = isOn
  }

  public var body: some View {
    Toggle(label, isOn: $isOn).toggleStyle(.checkbox).labelsHidden()
      .overlay {
        if outlined {
          RoundedRectangle(cornerRadius: Self.outlineRadius)
            .strokeBorder(PDS.Ink.disabledText)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }
}

private extension ContainerValues {
  @Entry var ownsFormPadding = false
  @Entry var startsTable = false
}

public extension EnvironmentValues {
  /// Card geometry reserves space for each control, including its interaction area.
  @Entry var insidePDSCard = false
  /// Cards whose rows group themselves keep the divider slot but leave it unpainted.
  @Entry var pdsCardDrawsDividers = true
}

/// Explicit rhythm for cards whose rows already supply their content heights.
public struct PDSCardRhythm: Sendable {
  public let headerHeight: CGFloat
  public let headerGap: CGFloat
  public let rowGap: CGFloat
  public let topInset: CGFloat
  public let bottomInset: CGFloat

  public init(headerHeight: CGFloat, headerGap: CGFloat, rowGap: CGFloat, topInset: CGFloat = 0, bottomInset: CGFloat) {
    self.headerHeight = headerHeight
    self.headerGap = headerGap
    self.rowGap = rowGap
    self.topInset = topInset
    self.bottomInset = bottomInset
  }

  /// Preserve the centered header's whole-point height and the final row's half-point rhythm.
  public init(header: PDSOpticalLayout.Band, headerGap: CGFloat, rowGap: CGFloat,
              lastRow: PDSOpticalLayout.Band, headerMarkHeight: CGFloat? = nil) {
    let inset = PDS.Metrics.cardHorizontalInset
    let headerPadding = inset - header.top.rounded()
    let headerHeight = header.height + 2 * headerPadding
    // Reserve space above the mark without changing the header-to-first-row pitch.
    let topPadding = headerMarkHeight.map { max(0, inset - (headerHeight - $0).rounded() / 2) } ?? 0
    let bottomPadding = inset - (lastRow.bottomClearance * 2).rounded() / 2
    self.init(headerHeight: headerHeight, headerGap: headerGap, rowGap: rowGap,
              topInset: topPadding, bottomInset: bottomPadding)
  }
}

/// The section surface, including the header gutter and border.
public struct PDSCard<Mark: View, Accessory: View, Content: View>: View {
  private static var isQAFixture: Bool { ProcessInfo.processInfo.arguments.contains("--qa-display") }
  let title: String?
  let titleAccessibilityLabel: String?
  let titleHelp: String?
  let rhythm: PDSCardRhythm?
  let mark: Mark
  let accessory: Accessory
  let content: Content
  public init(
    _ title: String? = nil, titleAccessibilityLabel: String? = nil, titleHelp: String? = nil,
    rhythm: PDSCardRhythm? = nil,
    @ViewBuilder mark: () -> Mark = { EmptyView() }, @ViewBuilder accessory: () -> Accessory,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.titleAccessibilityLabel = titleAccessibilityLabel
    self.titleHelp = titleHelp
    self.rhythm = rhythm
    self.mark = mark()
    self.accessory = accessory()
    self.content = content()
  }
  @Environment(\.pdsCardDrawsDividers) private var drawsDividers
  @Environment(\.pdsSettingsCardInsets) private var settingsInsets
  @Environment(\.pdsSettingsCardFrameProbe) private var frameProbe

  private func header(_ title: String) -> some View {
    HStack(spacing: PDS.Space.xs) {
      mark.pdsOpticalBox()
      let heading = PDSSectionHeader(title)
        .accessibilityLabel(titleAccessibilityLabel ?? title)
        .accessibilityIdentifier("pds.card.title", isEnabled: rhythm != nil)
      if let titleHelp {
        heading.pdsHoverTip(titleHelp)
      } else {
        heading
      }
      Spacer(minLength: 0)
      accessory
    }
  }

  public var body: some View {
    let usesSettingsInsets = settingsInsets && rhythm == nil
    let measuresFrames = settingsInsets && frameProbe != nil
    let layout = usesSettingsInsets
      ? AnyLayout(PDSSettingsCardLayout(hasTitle: title != nil))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
    layout {
      if let title {
        let header = header(title).controlSize(.small).pdsSettingsCardContentFrame(measuresFrames)
        if let rhythm {
          header.frame(height: rhythm.headerHeight)
            .background {
              if Self.isQAFixture {
                Color.clear.accessibilityElement(children: .ignore)
                  .accessibilityLabel("Card header").accessibilityIdentifier("pds.card.headerBand")
              }
            }
          Color.clear.frame(height: rhythm.headerGap)
        } else {
          header.padding(.vertical, PDS.Space.s).frame(minHeight: PDS.Metrics.cardHeader)
        }
      }
      Group(subviews: content) { rows in
        ForEach(rows) { row in
          if row.id != rows.first?.id && !row.containerValues.startsTable {
            let gap = rhythm?.rowGap ?? PDS.Metrics.dividerSlot
            if drawsDividers {
              PDSDivider().frame(height: gap)
            } else {
              Color.clear.frame(height: gap)
            }
          }
          let padding = rhythm != nil || row.containerValues.ownsFormPadding ? 0 : PDS.Space.s
          row.pdsSettingsCardContentFrame(measuresFrames)
            .padding(.vertical, padding)
            .layoutValue(key: PDSCardRowPadding.self, value: padding)
            .background {
              if Self.isQAFixture {
                Color.clear.accessibilityElement(children: .ignore)
                  .accessibilityLabel("Card item").accessibilityIdentifier("pds.item")
              }
            }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, PDS.Metrics.cardHorizontalInset)
    .padding(.top, usesSettingsInsets ? 0 : rhythm?.topInset ?? (title == nil ? PDS.Metrics.cardVerticalInset : .zero))
    .padding(.bottom, usesSettingsInsets ? 0 : rhythm?.bottomInset ?? PDS.Metrics.cardVerticalInset)
    .modifier(PDSCardSurface())
    .backgroundPreferenceValue(PDSSettingsCardContentFrames.self) { anchors in
      if settingsInsets, let frameProbe {
        PDSSettingsCardFrameReader(title: title, anchors: anchors, report: frameProbe)
      }
    }
    .environment(\.insidePDSCard, true)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("pds.card")
  }
}

public extension EnvironmentValues {
  /// Form cards use the same inset at the cap rail, last baseline or visible box, and sides.
  @Entry var pdsSettingsCardInsets = false
  @Entry var pdsSettingsCardFrameProbe: PDSSettingsCardFrameProbe? = nil
  @Entry var pdsSettingsColumnFrameProbe: PDSSettingsColumnFrameProbe? = nil
}

public typealias PDSSettingsCardFrameProbe = @MainActor (Namespace.ID, String?, CGRect, [CGRect]) -> Void
public typealias PDSSettingsColumnFrameProbe = @MainActor (Namespace.ID, String, CGRect) -> Void

private struct PDSSettingsCardContentFrames: PreferenceKey {
  static var defaultValue: [Anchor<CGRect>] { [] }

  static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
    value.append(contentsOf: nextValue())
  }
}

private struct PDSSettingsCardFrameReader: View {
  let title: String?
  let anchors: [Anchor<CGRect>]
  let report: PDSSettingsCardFrameProbe
  @Namespace private var id

  var body: some View {
    GeometryReader { geometry in
      let bounds = geometry.frame(in: .global)
      let frames = [bounds] + anchors.map { geometry[$0].offsetBy(dx: bounds.minX, dy: bounds.minY) }
      Color.clear.onChange(of: frames, initial: true) { _, frames in
        report(id, title, frames[0], Array(frames.dropFirst()))
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private extension View {
  func pdsSettingsCardContentFrame(_ enabled: Bool) -> some View {
    anchorPreference(key: PDSSettingsCardContentFrames.self, value: .bounds) { enabled ? [$0] : [] }
  }
}

private struct PDSCardRowPadding: LayoutValueKey {
  static let defaultValue: CGFloat = 0
}

private enum PDSOpticalGuide {
  enum Top: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
  }

  enum Bottom: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
  }

  static let top = VerticalAlignment(Top.self)
  static let bottom = VerticalAlignment(Bottom.self)
}

public extension View {
  /// A specimen or native control participates by its box rather than any text inside it.
  func pdsOpticalBox(verticalInset: CGFloat = 0) -> some View {
    alignmentGuide(PDSOpticalGuide.top) { $0.height > 0 ? verticalInset : .infinity }
      .alignmentGuide(PDSOpticalGuide.bottom) { $0.height > 0 ? $0.height - verticalInset : -.infinity }
  }
}

private struct PDSSettingsCardLayout: Layout {
  let hasTitle: Bool

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let layout = measure(proposal.width, subviews)
    return CGSize(width: layout.width, height: layout.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let layout = measure(bounds.width, subviews)
    var y = bounds.minY + layout.top
    for (index, entry) in zip(subviews, layout.dimensions).enumerated() {
      let (subview, size) = entry
      subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: layout.width, height: nil))
      y += size.height
      if index == 0 { y += layout.headerAdjustment }
    }
  }

  private func measure(_ width: CGFloat?, _ subviews: Subviews)
    -> (width: CGFloat, height: CGFloat, top: CGFloat, headerAdjustment: CGFloat, dimensions: [ViewDimensions]) {
    let width = width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    let proposal = ProposedViewSize(width: width, height: nil)
    let dimensions = subviews.map { $0.dimensions(in: proposal) }
    let height = dimensions.reduce(CGFloat.zero) { $0 + $1.height }
    guard let first = dimensions.first(where: { $0.height > 0 }),
          let lastIndex = dimensions.lastIndex(where: { $0.height > 0 }) else {
      return (width, height, 0, 0, dimensions)
    }
    let last = dimensions[lastIndex]
    let boxTop = first[explicit: PDSOpticalGuide.top].flatMap { $0.isFinite ? $0 : nil }
    let boxBottom = last[explicit: PDSOpticalGuide.bottom].flatMap { $0.isFinite ? $0 : nil }
    let baseline = first[explicit: .firstTextBaseline]
    #if os(macOS)
      let font = NSFont.systemFont(
        ofSize: hasTitle ? PDS.Typography.secondarySize : PDS.Typography.rowTitleSize,
        weight: hasTitle ? .semibold : .regular
      )
      let cap = baseline.map { PDSOpticalLayout.TextMetrics(font: font).capRail(firstBaseline: $0) }
    #else
      let cap = baseline.map { PDSOpticalLayout.Edge.capRail($0 - PDS.Space.s) }
    #endif
    var edges = [PDSOpticalLayout.Edge]()
    if let cap { edges.append(cap) }
    if let boxTop { edges.append(.controlBox(boxTop...boxTop)) }
    if cap == nil, boxTop == nil { edges.append(.capRail(PDS.Space.s)) }
    let lastTop = height - last.height
    if let baseline = last[explicit: .lastTextBaseline] {
      edges.append(.textBaseline(lastTop + baseline))
    } else if boxBottom == nil {
      edges.append(.textBaseline(height - PDS.Space.s))
    }
    if let boxBottom { edges.append(.groupRuleEdge(lastTop + boxBottom)) }
    let insets = PDSOpticalLayout.insets(
      for: .init(height: height, edges: edges), target: PDS.Metrics.cardHorizontalInset,
      minimumBottom: -.infinity
    )
    // A composite row can forward a baseline from a label above its controls.
    // When that rail would crop the row, inset from the content box instead.
    let rowPadding = subviews[lastIndex][PDSCardRowPadding.self]
    let bottom = insets.bottom < -rowPadding ? PDS.Metrics.cardHorizontalInset - rowPadding : insets.bottom
    let headerAdjustment = hasTitle && dimensions.count > 1 ? insets.top : 0
    return (width, height + insets.top + headerAdjustment + bottom, insets.top, headerAdjustment, dimensions)
  }
}

/// Section fill and physical-pixel border for fixed-height summary cards.
public struct PDSCardSurface: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var displayScale
  public init() {}
  public func body(content: Content) -> some View {
    content
      .background(PDS.Ink.cardFill, in: RoundedRectangle(cornerRadius: PDS.Radius.card))
      .background {
        if scheme == .dark {
          RoundedRectangle(cornerRadius: PDS.Radius.card).fill(.background.opacity(0.35))
        }
      }
      .overlay {
        RoundedRectangle(cornerRadius: PDS.Radius.card).strokeBorder(
          PDS.Ink.cardStroke, lineWidth: 1 / displayScale
        ).allowsHitTesting(false)
      }
  }
}

/// Keep each table row a single layout subview so reordering layouts can still position it.
public struct PDSTableRows<Content: View>: View {
  let content: Content
  let followsHeadings: Bool
  public init(followsHeadings: Bool = false, @ViewBuilder content: () -> Content) {
    self.followsHeadings = followsHeadings
    self.content = content()
  }
  public var body: some View {
    Group(subviews: content) { rows in
      ForEach(rows) { row in
        row.overlay(alignment: .top) {
          if followsHeadings || row.id != rows.first?.id { PDSDivider() }
        }
      }
    }
  }
}

/// A card table has its own header padding and shares the card's content rails.
public struct PDSSettingsTable<Column: Hashable & Sendable, Heading: View, Rows: View>: View {
  private let columns: PDSFittedColumns<Column>
  private let heading: () -> Heading
  private let rows: (PDSFittedColumns<Column>) -> Rows

  public init(
    columns: PDSFittedColumns<Column>, @ViewBuilder heading: @escaping () -> Heading,
    @ViewBuilder rows: @escaping (PDSFittedColumns<Column>) -> Rows
  ) {
    self.columns = columns
    self.heading = heading
    self.rows = rows
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      PDSSettingsTableRow(columns: columns) { heading() }
        .padding(.vertical, PDS.Space.s)
      PDSTableRows(followsHeadings: true) { rows(columns) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .pdsTableStart()
    .containerValue(\.ownsFormPadding, true)
  }
}

/// Adaptive window material shared by the Settings and menu bar hosts.
public struct PDSSurface: ViewModifier {
  let radius: CGFloat
  let tint: Color
  let opacity: Double
  let clear: Bool
  let drawsLegacyMaterialBorder: Bool
  public init(radius: CGFloat, tint: Color, opacity: Double, clear: Bool = false,
              drawsLegacyMaterialBorder: Bool = true) {
    self.radius = radius
    self.tint = tint
    self.opacity = opacity
    self.clear = clear
    self.drawsLegacyMaterialBorder = drawsLegacyMaterialBorder
  }
  public func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if #available(macOS 26, *) {
      let glass: Glass = clear ? .clear : .regular
      content.background {
        // Apply the configured wash above the material. Glass.tint alone can leave
        // small ledger labels directly over saturated desktop colours.
        Color.clear.glassEffect(glass, in: shape)
          .overlay { shape.fill(tint.opacity(opacity)) }
      }
    } else {
      content.background(.regularMaterial, in: shape)
        .overlay {
          if drawsLegacyMaterialBorder && radius > 0 { shape.strokeBorder(PDS.Ink.separator, lineWidth: 0.5) }
        }
    }
  }
}

/// One physical-pixel rule used by both ledger tables and control rows.
public struct PDSDivider: View {
  @Environment(\.displayScale) private var displayScale
  public init() {}
  public var body: some View {
    Rectangle().fill(PDS.Ink.separator).frame(height: 1 / displayScale)
      .allowsHitTesting(false)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Separator")
      .accessibilityIdentifier("pds.divider")
      .accessibilityHidden(!ProcessInfo.processInfo.arguments.contains("--qa-display"))
  }
}

/// A vertically centered control row. The enclosing card owns its separators.
public struct PDSRow<Leading: View, Trailing: View>: View {
  let leading: Leading
  let trailing: Trailing
  public init(@ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
    self.leading = leading()
    self.trailing = trailing()
  }
  public var body: some View {
    HStack(spacing: PDS.Space.s) {
      leading
      Spacer(minLength: PDS.Space.s)
      trailing
    }
    .padding(.vertical, PDS.Space.s)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("pds.row")
    .pdsColumnGuide("pds.form.bounds")
    .containerValue(\.ownsFormPadding, true)
  }
}

/// Geometry shared by column labels and their values.
public enum PDSColumns {
  case text, number
  case menu(width: CGFloat)
  public func cell<V: View>(_ value: V) -> some View {
    Group {
      switch self {
      case .text: value.frame(maxWidth: .infinity, alignment: .leading)
      case .number: value.monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
      case .menu(let width):
        value.lineLimit(1).truncationMode(.tail).frame(width: width, alignment: .leading)
      }
    }
  }
}

/// Menu value and fixed trailing indicator in one picker column.
public struct PDSMenuValue<Label: View>: View {
  let width: CGFloat
  let label: Label
  public init(width: CGFloat, @ViewBuilder label: () -> Label) {
    self.width = width
    self.label = label()
  }
  public var body: some View {
    PDSColumns.menu(width: width).cell(
      HStack(spacing: PDS.Space.xs) {
        label.lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        Image(systemName: "chevron.down").accessibilityHidden(true)
      }
    )
  }
}

/// A form label with the same disabled ink as its help text.
public struct PDSRowTitle: View {
  @Environment(\.isEnabled) private var enabled
  private let title: String
  public init(_ title: String) { self.title = title }

  public var body: some View {
    Text(title).font(PDS.Typography.body)
      .foregroundStyle(enabled ? PDS.Ink.ink : PDS.Ink.disabledText)
  }
}

/// A setting with one trailing switch. Disabled, its title takes the disabled ink like its
/// help, so a row that cannot act reads as one (fix round 1, V1).
public struct PDSToggleRow: View {
  @Environment(\.isEnabled) private var enabled
  let title: String
  let help: String?
  @Binding var isOn: Bool
  public init(title: String, help: String? = nil, isOn: Binding<Bool>) {
    self.title = title
    self.help = help
    _isOn = isOn
  }
  public var body: some View {
    PDSRow {
      VStack(alignment: .leading, spacing: PDS.Space.xs) {
        PDSRowTitle(title)
        if let help { PDSHelpText(help) }
      }
    } trailing: {
      // VM1 (fix round 2): a disabled switch dims its knob and track too, so it never reads
      // as an enabled switch that is off. Half strength, the native disabled-control weight.
      Toggle(title, isOn: $isOn).pdsFormSwitch().labelsHidden()
        .opacity(enabled ? 1 : 0.5)
    }
  }
}

/// A labelled setting with a bounded picker.
public struct PDSPickerRow<Control: View>: View {
  let title: String
  let help: String?
  let control: Control
  public init(_ title: String, help: String? = nil, @ViewBuilder control: () -> Control) {
    self.title = title
    self.help = help
    self.control = control()
  }
  public var body: some View {
    PDSRow {
      VStack(alignment: .leading, spacing: PDS.Space.xs) {
        PDSRowTitle(title)
        if let help { PDSHelpText(help) }
      }
    } trailing: {
      control.pdsOpticalBox().frame(minHeight: PDS.Metrics.control)
    }
  }
}

/// A native button that opens a persistent list of independently selectable choices.
public struct PDSCheckboxPopover<ID: Hashable>: View {
  public struct Choice: Identifiable {
    public let id: ID
    public let title: String

    public init(id: ID, title: String) {
      self.id = id
      self.title = title
    }
  }

  private let title: String
  private let choices: [Choice]
  private let formatSummary: (Int, Int) -> String
  @Binding private var selection: Set<ID>
  @State private var isPresented = false

  public init(_ title: String, choices: [Choice], selection: Binding<Set<ID>>,
              summary: @escaping (Int, Int) -> String) {
    self.title = title
    self.choices = choices
    _selection = selection
    formatSummary = summary
  }

  private var choiceIDs: Set<ID> { Set(choices.map(\.id)) }
  private var selectedCount: Int { selection.intersection(choiceIDs).count }
  var summary: String { formatSummary(selectedCount, choices.count) }

  private var checklistWidth: CGFloat {
    let minimum = 10 * PDS.Space.xl
    let maximum = 15 * PDS.Space.xl
    #if os(macOS)
    let text = PDSFittedText(font: .systemFont(ofSize: PDS.Typography.rowTitleSize))
    // Include the native checkbox and its label gap.
    let preferred = (choices.map { text.width($0.title) }.max() ?? 0) + PDS.Metrics.control
    return min(maximum, max(minimum, ceil(preferred)))
    #else
    return maximum
    #endif
  }

  private var checklist: some View {
    VStack(alignment: .leading, spacing: .zero) {
      ForEach(choices) { choice in
        Toggle(isOn: selectionBinding(for: choice.id)) {
          Text(choice.title).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .font(PDS.Typography.body)
        .frame(minHeight: PDS.Metrics.control, alignment: .leading)
        .help(choice.title)
        .accessibilityLabel(choice.title)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  public var body: some View {
    Button { isPresented.toggle() } label: {
      HStack(spacing: PDS.Space.xs) {
        ZStack(alignment: .leading) {
          // Keep the popover anchor from shifting as the selection changes.
          Group {
            Text(formatSummary(choices.count, choices.count))
            Text(formatSummary(max(0, choices.count - 1), choices.count))
          }
          .hidden()
          .accessibilityHidden(true)
          Text(summary)
        }
        .font(PDS.Typography.body.monospacedDigit())
        Image(systemName: "chevron.down").font(PDS.Typography.smallControl)
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.regular)
    .fixedSize()
    .disabled(choices.isEmpty)
    .accessibilityLabel(title)
    .accessibilityValue(summary)
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: PDS.Space.s) {
        ViewThatFits(in: .vertical) {
          checklist
          ScrollView { checklist }
        }
        // The viewport can scroll for many rows or a few particularly long labels.
        .frame(maxHeight: 9 * PDS.Metrics.control)

        Divider()

        HStack(spacing: PDS.Space.xs) {
          Button("Select All") { setAll(true) }
            .disabled(selectedCount == choices.count)
          Button("Select None") { setAll(false) }
            .disabled(selectedCount == 0)
        }
        .controlSize(.small)
      }
      // Leave room for account names without taking over the settings pane.
      .frame(width: checklistWidth)
      .padding(PDS.Space.m)
      .onExitCommand { isPresented = false }
    }
  }

  func selectionBinding(for id: ID) -> Binding<Bool> {
    Binding(get: { selection.contains(id) }, set: { isSelected in
      var next = selection
      if isSelected { next.insert(id) } else { next.remove(id) }
      selection = next
    })
  }

  func setAll(_ isSelected: Bool) {
    selection = isSelected ? selection.union(choiceIDs) : selection.subtracting(choiceIDs)
  }
}

/// A whole number edited on Return or focus loss, with a native one-step control.
public struct PDSNumberField: View {
  let title: String
  let unit: String
  let range: ClosedRange<Int>
  let identifier: String
  @Binding private var value: Int
  @FocusState private var isEditing: Bool
  @State private var draft: String?

  public init(_ title: String, unit: String, value: Binding<Int>, in range: ClosedRange<Int>, identifier: String) {
    self.title = title
    self.unit = unit
    self.range = range
    self.identifier = identifier
    _value = value
  }

  public var body: some View {
    HStack(spacing: PDS.Space.xs) {
      TextField(title, text: Binding(get: { draft ?? String(value) }, set: { draft = $0 }))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .font(PDS.Typography.body.monospacedDigit())
        .multilineTextAlignment(.trailing)
        // Leave room for the bounds and an insertion caret at the standard row height.
        .frame(width: 2 * PDS.Metrics.control)
        .accessibilityLabel("\(title), \(unit)")
        .accessibilityIdentifier(identifier)
        .focused($isEditing)
        .onSubmit { commit() }
      Text(unit).font(PDS.Typography.body).accessibilityHidden(true)
      Stepper(title, value: Binding(get: { editedValue }, set: { commit($0) }), in: range)
        .labelsHidden()
        .accessibilityLabel("\(title), \(unit)")
        .accessibilityIdentifier("\(identifier).stepper")
    }
    .onChange(of: isEditing) { _, focused in
      if !focused { commit() }
    }
    .onDisappear {
      if draft != nil { commit() }
    }
  }

  private var editedValue: Int {
    let parsed = draft.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return min(range.upperBound, max(range.lowerBound, parsed ?? value))
  }

  private func commit(_ steppedValue: Int? = nil) {
    let next = steppedValue ?? editedValue
    draft = nil
    if next != value { value = next }
  }
}

/// An ordered set of supported values. Each native slider step selects one value.
public struct PDSSliderRow<Value: Equatable>: View {
  let title: String
  let help: String?
  let identifier: String
  let values: [Value]
  let displayedValue: (Value) -> String
  @Binding private var selection: Value
  @Environment(\.isEnabled) private var enabled

  public init(_ title: String, help: String? = nil, identifier: String, selection: Binding<Value>,
              values: [Value], displayedValue: @escaping (Value) -> String) {
    precondition(!values.isEmpty)
    self.title = title
    self.help = help
    self.identifier = identifier
    self.values = values
    self.displayedValue = displayedValue
    _selection = selection
  }

  public var body: some View {
    let index = values.firstIndex(of: selection) ?? 0
    let label = displayedValue(values[index])
    PDSPickerRow(title, help: help) {
      HStack(spacing: PDS.Space.s) {
        Slider(value: Binding(get: { Double(index) }, set: { select(Int($0.rounded())) }),
               in: 0...Double(max(1, values.count - 1)), step: 1) { Text(title) }
          .labelsHidden()
          .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            select(index + (press.key == .rightArrow ? 1 : -1))
            return .handled
          }
          .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: select(index + 1)
            case .decrement: select(index - 1)
            @unknown default: break
            }
          }
          .accessibilityValue(label)
          .accessibilityIdentifier(identifier)
          // Match the pace slider track and leave room for the label in a narrow pane.
          .frame(width: PDS.Metrics.sliderTrackWidth)
        ZStack(alignment: .trailing) {
          ForEach(values.indices, id: \.self) { Text(displayedValue(values[$0])).hidden() }
          Text(label)
        }
        .font(PDS.Typography.body.monospacedDigit())
        .foregroundStyle(enabled && values.count > 1 ? PDS.Ink.ink : PDS.Ink.disabledText)
        .fixedSize()
        // Keep the tracks aligned across rows whose short values use different units.
        .frame(minWidth: 2 * PDS.Space.xl, alignment: .trailing)
        .accessibilityHidden(true)
      }
      .disabled(values.count == 1)
      .pdsColumnGuide("pds.form.control")
    }
  }

  func select(_ index: Int) {
    let next = values[min(values.count - 1, max(0, index))]
    if next != selection { selection = next }
  }
}

/// The selected swatch and its group title always share this vertical gutter.
public struct PDSSwatchGroup<Content: View>: View {
  let title: String
  let content: Content
  public init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }
  public var body: some View {
    VStack(alignment: .leading, spacing: PDS.Space.s) {
      Text(title).font(PDS.Typography.body)
      content
    }
  }
}

/// A metadata chip that disappears when its entire label cannot fit.
public struct PDSChip: View {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let text: String
  let icon: String?
  let outlined: Bool
  let compact: Bool
  let rotatesIcon: Bool
  public init(text: String, icon: String? = nil, outlined: Bool = false, compact: Bool = false, rotatesIcon: Bool = false) {
    self.text = text
    self.icon = icon
    self.outlined = outlined
    self.compact = compact
    self.rotatesIcon = rotatesIcon
  }
  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: PDS.Space.xs) {
        if let icon {
          if rotatesIcon && !reduceMotion {
            TimelineView(.animation) { context in
              let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
              Image(systemName: icon).rotationEffect(.degrees(-360 * turn))
            }
          } else {
            Image(systemName: icon)
          }
        }
        Text(text)
      }.font(PDS.Typography.chipNumber)
        .foregroundStyle(enabled ? PDS.Ink.inkSecondary : PDS.Ink.disabledText).lineLimit(1)
        .padding(.horizontal, PDS.Space.xs)
        .frame(height: compact ? PDS.Metrics.compactMetadataChipHeight : PDS.Metrics.metadataChipHeight)
        .background(PDS.Ink.cardFill, in: Capsule())
        .overlay { if outlined { Capsule().strokeBorder(PDS.Ink.cardStroke) } }
        .fixedSize()
      Color.clear.frame(width: 0, height: 0)
    }
  }
}

/// Uses the native disclosure while active and a read-only summary with PDS ink when disabled.
public struct PDSDisclosureGroup<Content: View>: View {
  @Environment(\.isEnabled) private var enabled
  @Binding private var isExpanded: Bool
  private let title: String
  private let content: () -> Content

  public init(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    _isExpanded = isExpanded
    self.content = content
  }

  public var body: some View {
    if enabled {
      DisclosureGroup(isExpanded: $isExpanded, content: content) { PDSRowTitle(title) }
    } else {
      HStack(spacing: PDS.Space.s) {
        Image(systemName: "chevron.right").font(PDS.Typography.smallControl)
          .foregroundStyle(PDS.Ink.disabledText).accessibilityHidden(true)
        PDSRowTitle(title)
      }
      .accessibilityRepresentation {
        DisclosureGroup(title, isExpanded: .constant(false)) { EmptyView() }
      }
    }
  }
}

/// A selectable chip. Disabled choices keep the checkmark and use neutral ink.
public struct PDSChoiceChipStyle: ToggleStyle {
  @Environment(\.isEnabled) private var enabled
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    Group {
      if enabled {
        Button {
          configuration.isOn.toggle()
        } label: {
          chip(configuration)
        }
        .buttonStyle(.plain)
      } else {
        chip(configuration)
      }
    }
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }
        .toggleStyle(.checkbox)
    }
  }

  private func chip(_ configuration: Configuration) -> some View {
    let accented = enabled && configuration.isOn
    let ink = enabled ? (configuration.isOn ? PDS.Ink.ink : PDS.Ink.inkSecondary) : PDS.Ink.disabledText
    return HStack(spacing: PDS.Space.xs) {
      if configuration.isOn { Image(systemName: "checkmark") }
      configuration.label
    }
    .font(PDS.Typography.smallControl)
    .foregroundStyle(ink)
    .padding(.horizontal, PDS.Space.s)
    // Scope chips are a compact horizontal group, independent of form control height.
    .frame(minHeight: 20)
    .background(accented ? PDS.Ink.accent.opacity(0.16) : .clear, in: Capsule())
    .overlay {
      Capsule().strokeBorder(accented ? PDS.Ink.accent.opacity(0.6) : PDS.Ink.separator)
    }
  }
}

/// Secondary explanatory text that wraps to its available width.
public struct PDSHelpText: View {
  // At 11 pt this keeps long instructions to roughly 75 characters per line.
  private static let readableWidth: CGFloat = 460
  private static let readableLineSpacing: CGFloat = 2
  @Environment(\.isEnabled) private var enabled
  let text: Text
  private let readableMeasure: Bool

  public init(_ text: String, readableMeasure: Bool = false) {
    self.init(Text(text), readableMeasure: readableMeasure)
  }

  public init(_ text: Text, readableMeasure: Bool = false) {
    self.text = text
    self.readableMeasure = readableMeasure
  }

  public var body: some View {
    let label = text.font(PDS.Typography.secondary)
      .foregroundStyle(enabled ? PDS.Ink.inkSecondary : PDS.Ink.disabledText)
    if readableMeasure {
      label.lineSpacing(Self.readableLineSpacing).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: Self.readableWidth, alignment: .leading)
    } else {
      label.fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// A short empty-state sentence with an optional action for the current surface.
public struct PDSEmptyState<Action: View>: View {
  private let message: String
  private let messageColumn: String?
  private let action: Action

  public init(_ message: String, messageColumn: String? = nil, @ViewBuilder action: () -> Action = { EmptyView() }) {
    self.message = message
    self.messageColumn = messageColumn
    self.action = action()
  }

  public var body: some View {
    PDSRow { PDSHelpText(message).pdsSettingsTableCellColumn(messageColumn) } trailing: { action }
  }
}

/// A sheet's secondary actions lead, with Cancel and the commit action trailing.
public struct PDSSheetFooter<Leading: View, Trailing: View>: View {
  private let leading: Leading
  private let trailing: Trailing

  public init(@ViewBuilder leading: () -> Leading = { EmptyView() }, @ViewBuilder trailing: () -> Trailing) {
    self.leading = leading()
    self.trailing = trailing()
  }

  public var body: some View {
    HStack(spacing: PDS.Space.s) {
      leading
      Spacer()
      trailing
    }
  }
}

/// Settings feedback with a symbol that carries the meaning alongside the ink.
public struct PDSStatusLine: View {
  public enum Severity: Equatable { case attention, critical, success }

  let text: Text
  let severity: Severity
  @Environment(\.colorScheme) private var scheme

  public init(_ text: String, severity: Severity = .attention) {
    self.init(Text(text), severity: severity)
  }

  public init(_ text: Text, severity: Severity = .attention) {
    self.text = text
    self.severity = severity
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: PDS.Space.xs) {
      Image(systemName: symbol).accessibilityHidden(true)
      text.fixedSize(horizontal: false, vertical: true)
    }
    .font(PDS.Typography.secondary)
    .foregroundStyle(ink)
  }

  private var symbol: String {
    switch severity {
    case .attention: "exclamationmark.triangle"
    case .critical: "exclamationmark.octagon"
    case .success: "checkmark.circle"
    }
  }

  private var ink: Color {
    switch severity {
    case .attention: PDS.Ink.paceWarning(scheme)
    case .critical: ProviderStyle.statusCriticalText(scheme: scheme)
    case .success: PDS.Ink.inkSecondary
    }
  }
}

#if os(macOS)
/// A compact row-actions menu with the shared glyph hover and press treatment.
public struct PDSOverflowMenu<Content: View>: View {
  let label: String
  let content: Content

  public init(_ label: String, @ViewBuilder content: () -> Content) {
    self.label = label
    self.content = content()
  }

  public var body: some View {
    Menu {
      content
    } label: {
      Image(systemName: "ellipsis")
        .font(PDS.Typography.secondary)
        .frame(width: PDS.Metrics.compactGlyphTarget, height: PDS.Metrics.compactGlyphTarget)
    }
    .menuStyle(.button)
    .buttonStyle(HoverButtonStyle(horizontalPadding: .zero, verticalPadding: .zero))
    .foregroundStyle(PDS.Ink.ink)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(label)
  }
}
#endif

/// The content of an anchored destructive confirmation. Return and Escape both cancel.
public struct PDSConfirm: View {
  let title: String
  let message: String
  let confirmTitle: String
  let accessibilityIDPrefix: String?
  let cancel: () -> Void
  let confirm: () -> Void

  public init(_ title: String, message: String, confirmTitle: String,
              accessibilityIDPrefix: String? = nil,
              cancel: @escaping () -> Void, confirm: @escaping () -> Void) {
    self.title = title
    self.message = message
    self.confirmTitle = confirmTitle
    self.accessibilityIDPrefix = accessibilityIDPrefix
    self.cancel = cancel
    self.confirm = confirm
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: PDS.Space.s) {
      Text(title).font(PDS.Typography.rowTitle).accessibilityAddTraits(.isHeader)
      PDSHelpText(message)
      HStack(spacing: PDS.Space.s) {
        Spacer()
        Button("Cancel", action: cancel).keyboardShortcut(.defaultAction)
          .accessibilityIdentifier((accessibilityIDPrefix ?? "") + "Cancel", isEnabled: accessibilityIDPrefix != nil)
        Button(confirmTitle, role: .destructive, action: confirm)
          .accessibilityIdentifier((accessibilityIDPrefix ?? "") + "Confirm", isEnabled: accessibilityIDPrefix != nil)
      }
    }
    .padding(PDS.Space.m)
    // Keep the explanation readable and both buttons on one line in a small popover.
    .frame(width: 12 * PDS.Space.xl, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background {
      // SwiftUI registers one keyboard shortcut per button.
      Button(action: cancel) { EmptyView() }
        .keyboardShortcut(.cancelAction)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier((accessibilityIDPrefix ?? "") + "Confirmation", isEnabled: accessibilityIDPrefix != nil)
  }
}

/// Sidebar destination with one icon column and selection foreground.
public struct PDSSidebarRow: View {
  let title: String, symbol: String
  public init(_ title: String, symbol: String) {
    self.title = title
    self.symbol = symbol
  }
  public var body: some View {
    HStack(spacing: PDS.Metrics.sidebarLabelGap) {
      Image(systemName: symbol).frame(width: PDS.Metrics.sidebarIcon)
      Text(title).lineLimit(1)
    }.font(PDS.Typography.body)
      .frame(height: PDS.Metrics.sidebarRow)
  }
}

#if os(macOS)
private extension EnvironmentValues {
  @Entry var pdsWindowTracksHoverTips = false
}

/// Anchors supply help and its placement to the window's delayed presenter.
private struct PDSTipAnchor: NSViewRepresentable {
  let text: String
  var pinned: Bool
  @Environment(\.pdsWindowTracksHoverTips) private var windowTracksHoverTips
  private static let fixturePrefix: String? = {
    guard Bundle.main.bundleIdentifier == "org.pacemark.qa.fixture",
          let index = CommandLine.arguments.firstIndex(of: "--qa-tip-prefix") else { return nil }
    return CommandLine.arguments.dropFirst(index + 1).first
  }()
  func makeNSView(context: Context) -> Anchor {
    Anchor(windowTracksHoverTips: windowTracksHoverTips)
  }
  func updateNSView(_ view: Anchor, context: Context) {
    view.text = text
    view.pinned = pinned || Self.fixturePrefix.map(text.hasPrefix) == true
    view.schedulePinnedTip()
  }
  final class Anchor: NSView {
    let windowTracksHoverTips: Bool
    var text = ""
    var pinned = false

    init(windowTracksHoverTips: Bool) {
      self.windowTracksHoverTips = windowTracksHoverTips
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if windowTracksHoverTips, let window { TipHost.host(for: window).anchors.add(self) }
      schedulePinnedTip()
    }
    func schedulePinnedTip() {
      guard pinned, let window else { return }
      let host = TipHost.host(for: window)
      // SwiftUI can mount a replacement before detaching the original anchor.
      if host.anchor == nil || (host.anchor !== self && host.anchor?.text == text) {
        host.schedule(self)
      }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard !windowTracksHoverTips else { return }
      for area in trackingAreas { removeTrackingArea(area) }
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
      guard let window, !text.isEmpty else { return }
      TipHost.host(for: window).schedule(self)
    }
    override func mouseExited(with event: NSEvent) { dismiss() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow !== window {
        if let window { TipHost.hosts.object(forKey: window)?.anchors.remove(self) }
        dismiss()
      }
      super.viewWillMove(toWindow: newWindow)
    }

    func hoverArea(at location: NSPoint) -> CGFloat? {
      // SwiftUI's representable containers can report a visibleRect larger than the anchor.
      guard !text.isEmpty, !isHiddenOrHasHiddenAncestor,
            bounds.intersection(visibleRect).contains(convert(location, from: nil)) else { return nil }
      var ancestor = superview
      while let view = ancestor {
        if (view is NSClipView || view.clipsToBounds), !view.bounds.contains(view.convert(location, from: nil)) {
          return nil
        }
        ancestor = view.superview
      }
      return bounds.width * bounds.height
    }

    private func dismiss() {
      if let window, let host = TipHost.hosts.object(forKey: window), host.anchor === self { host.hide() }
    }
  }

  final class TipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  @MainActor final class TipHost {
    static let hosts = NSMapTable<NSWindow, TipHost>.weakToStrongObjects()
    let anchors = NSHashTable<Anchor>.weakObjects()
    weak var anchor: Anchor?
    var pending: Task<Void, Never>?
    var monitor: Any?
    private var panel: TipPanel?
    static func host(for window: NSWindow) -> TipHost {
      if let host = hosts.object(forKey: window) { return host }
      let host = TipHost()
      hosts.setObject(host, forKey: window)
      return host
    }

    func updatePointer(at location: NSPoint?) {
      if anchor?.pinned == true { return }
      var hovered: Anchor?
      var smallestArea = CGFloat.infinity
      if let location {
        // An exact reset time inside a summary tile takes precedence over the tile's help.
        for candidate in anchors.allObjects {
          if let area = candidate.hoverArea(at: location), area < smallestArea {
            hovered = candidate
            smallestArea = area
          }
        }
      }
      guard hovered !== anchor else { return }
      if let hovered { schedule(hovered) }
      else { hide() }
    }

    func schedule(_ source: Anchor) {
      hide()
      anchor = source
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
        self?.hide()
        return event
      }
      pending = Task { [weak self, weak source] in
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled, let self, let source, let owner = source.window, owner.isVisible, let container = owner.contentView else { return }
        let panel = self.panel ?? TipPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: true)
        self.panel = panel
        let bounds = owner.convertToScreen(container.convert(container.bounds, to: nil))
        let label = NSHostingController(rootView: PDSTipLabel(source.text, maximumWidth: bounds.width))
        // Resolve the height at the tip's actual width so long lines get space to wrap.
        let width = label.view.fittingSize.width
        let size = label.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude))
        // Keep SwiftUI size negotiation from resizing the panel after placement.
        label.sizingOptions = []
        panel.contentViewController = label
        panel.appearance = owner.effectiveAppearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        let rect = owner.convertToScreen(source.convert(source.bounds, to: nil))
        // Leave enough air to keep the badge and its outline visible.
        let gap: CGFloat = 6
        let below = rect.minY - gap - size.height
        let y = below >= bounds.minY ? below : rect.maxY + gap
        panel.setFrame(NSRect(
          x: max(bounds.minX, min(rect.minX, bounds.maxX - size.width)),
          y: max(bounds.minY, min(y, bounds.maxY - size.height)),
          width: size.width, height: size.height), display: true)
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
      }
    }
    func hide() {
      pending?.cancel()
      pending = nil
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      if let panel {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
      }
      anchor = nil
    }
  }
}
#endif

public struct PDSTipLabel: View {
  let text: String
  let maximumWidth: CGFloat
  @Environment(\.colorScheme) private var scheme
  public init(_ text: String, maximumWidth: CGFloat = 260) {
    self.text = text
    self.maximumWidth = maximumWidth
  }
  public var body: some View {
    let lines = text.split(separator: "\n", maxSplits: 1)
    let shape = RoundedRectangle(cornerRadius: PDS.Radius.chip)
    VStack(alignment: .leading, spacing: PDS.Space.xs) {
      Text(verbatim: lines.first.map(String.init) ?? "").font(PDS.Typography.body)
      if lines.count == 2 {
        Text(verbatim: String(lines[1])).font(PDS.Typography.secondary)
      }
    }
    .foregroundStyle(PDS.Ink.ink)
    .padding(PDS.Space.s)
    .frame(maxWidth: min(260, maximumWidth), alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background {
      shape.fill(scheme == .dark ? Color(white: 0.17) : .white)
        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
    }
    .overlay { shape.strokeBorder(PDS.Ink.separator, lineWidth: 0.5) }
  }
}

public struct PDSHoverTip: ViewModifier {
  let text: String
  let pinned: Bool
  public init(_ text: String, pinned: Bool = false) {
    self.text = text
    self.pinned = pinned
  }
  public func body(content: Content) -> some View {
    #if os(macOS)
      content.background { PDSTipAnchor(text: text, pinned: pinned) }.accessibilityHint(text)
    #else
      content.accessibilityHint(text)
    #endif
  }

  #if os(macOS)
  /// The popover's passive cursor tracker already receives window-local AppKit pointer events.
  /// A nil location means the pointer left or began dragging.
  @MainActor public static func updatePointer(in window: NSWindow, at location: NSPoint?) {
    PDSTipAnchor.TipHost.hosts.object(forKey: window)?.updatePointer(at: location)
  }
  #endif
}

extension View {
  public func pdsFormSwitch() -> some View {
    toggleStyle(.switch).controlSize(.regular).pdsOpticalBox().frame(minHeight: PDS.Metrics.control)
  }

  public func pdsFormPicker() -> some View {
    pickerStyle(.menu).labelsHidden().buttonStyle(.bordered).controlSize(.small)
  }
  #if os(macOS)
  public func pdsTrackHoverTipsFromWindow() -> some View {
    environment(\.pdsWindowTracksHoverTips, true)
  }

  public func pdsCellMenu() -> some View {
    menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).controlSize(.small)
  }
  #endif
  public func pdsSegmented() -> some View {
    pickerStyle(.segmented).labelsHidden().pdsSegmentedSize()
  }
  public func pdsSegmentedSize() -> some View {
    controlSize(.small).frame(height: PDS.Metrics.control)
  }
  public func pdsHoverTip(_ text: String, pinned: Bool = false) -> some View { modifier(PDSHoverTip(text, pinned: pinned)) }
}

public extension View {
  /// A table starts with its headings and draws its first divider beneath them.
  func pdsTableStart() -> some View { containerValue(\.startsTable, true) }

  /// Measure the allocated heading track, including the space around its text.
  func pdsSettingsTableHeadingColumn(_ column: String) -> some View {
    modifier(PDSSettingsColumnTrack(column: column))
  }

  @ViewBuilder func pdsSettingsTableCellColumn(_ column: String?) -> some View {
    if let column {
      modifier(PDSSettingsColumnTrack(column: "cell.\(column)"))
    } else {
      self
    }
  }

  /// Preserve the text's own frame when SwiftUI coalesces the enclosing control for VoiceOver.
  func pdsColumnGuide(_ id: String, label: String = "Column guide") -> some View {
    background {
      if ProcessInfo.processInfo.arguments.contains("--qa-display") {
        Color.clear.accessibilityElement(children: .ignore)
          .accessibilityLabel(label).accessibilityIdentifier(id)
      }
    }
  }
}

private struct PDSSettingsColumnTrack: ViewModifier {
  let column: String
  @Environment(\.pdsSettingsColumnFrameProbe) private var report
  @Namespace private var id

  func body(content: Content) -> some View {
    let guided = content.pdsColumnGuide("pds.table.column.\(column)", label: "Table column")
    if let report {
      guided.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
        report(id, column, frame)
      }
    } else {
      guided
    }
  }
}
