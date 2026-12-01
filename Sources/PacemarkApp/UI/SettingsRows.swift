#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore


struct SettingsHelpText: View {
    private let text: AttributedString

    init(text: String) {
        self.text = AttributedString(text)
    }

    init(attributed text: AttributedString) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(SettingsType.help)
            .lineSpacing(2)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            // W2A: cap the measure at ~75 characters (≈460pt at 11pt SF), the width a
            // help line stays comfortably readable at. Without it these lines inherit
            // the pane's 640 content cap, which stretches a two-line string until the
            // second line is a one- or two-word orphan.
            .frame(maxWidth: 460, alignment: .leading)
    }
}

/// PB13: the window's one affirmative-state row — a check in a tinted disc beside a quiet
/// 11pt label (T4: regular, the status role's weight). Only the checkmark carries the success
/// treatment; the text stays quiet so this reads as status, not a celebratory badge
/// competing with the row title.
/// Shared by "Saved securely" (API Spend) and "Connected" (Accounts), which used to be two
/// unrelated drawings of the same idea.
struct SettingsSuccessStatus: View {
    let text: String
    /// Defaults to the visible text; API Spend spells its state out for VoiceOver.
    var accessibilityText: String?

    @Environment(\.colorScheme) private var scheme

    init(text: String, accessibilityText: String? = nil) {
        self.text = text
        self.accessibilityText = accessibilityText
    }

    var body: some View {
        HStack(spacing: PDS.Space.xs) {
            Image(systemName: "checkmark")
                .font(PDS.Typography.smallControl)
                .foregroundStyle(ClaudeSetupStyle.connectedInk(dark: scheme == .dark))
                .frame(width: 16, height: 16)
                .background(
                    ClaudeSetupStyle.connectedBackground(dark: scheme == .dark),
                    in: Circle()
                )
                .accessibilityHidden(true)
            Text(text)
                .font(SettingsType.help)
                .foregroundStyle(PDS.Ink.inkSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText ?? text)
    }
}

/// Persistent configured state for credential rows.
struct SavedCredentialStatus: View {
    var body: some View {
        SettingsSuccessStatus(text: "Saved securely", accessibilityText: "Key saved securely")
    }
}


/// Shared metrics for the Settings window's panes.
enum SettingsMetrics {
    /// One trailing-control width for every segmented picker (Theme / provider window /
    /// Period). The old window ran three widths (280 / 200 / unconstrained), so the
    /// eye re-learned the layout per row.
    static let segmentedMaxWidth: CGFloat = 220

    // R2C19: one spacing scale for the whole window. Every container used to spend a single
    // value on both "header → its content" and "sibling → sibling" (pane 14/14, tile 18/18,
    // swatch tiles 16/16), which put three levels of hierarchy inside a 4pt band — the reason
    // Appearance read as one long list rather than three named tiles. Header→content is now
    // the tightest gap in the window and container→container the widest, so the level a gap
    // separates is legible from the gap alone. System Settings runs ~8 header→box, ~20
    // box→box.

    /// A title to the first thing it heads (pane title → first tile, tile title → first group).
    static let headerToContent: CGFloat = 10
    /// Sibling groups inside one tile (a switch with its help lines → the next control).
    static let groupToGroup: CGFloat = 20
    /// Sibling tiles inside a pane.
    static let tileToTile: CGFloat = 28
    /// A control's own label to the control (inline rows).
    static let labelToControl: CGFloat = 4
    /// A label stacked above what it names: `ResponsiveControlRow` once stacked, and a group
    /// label over its swatch grid or preview well (T6: those ran 4, 6 and 8 for one job).
    static let labelToStackedControl: CGFloat = 6
    /// Siblings inside one group — account rows, a switch's indented sub-options, a key
    /// editor's parts. Tighter than `groupToGroup`, so the group still reads as one unit.
    static let withinGroup: CGFloat = 8
}

/// T1 (2026-09-24 type audit): the window's type ramp, one role per step. Seven roles used
/// to share 11pt secondary and differ only by weight, which at that size and ink the eye
/// can't separate, and group labels ran quieter than the swatch labels they headed. Each
/// step now differs from its neighbour in size or ink, not weight alone, and maps to a
/// macOS text style.
enum SettingsType {
    /// The pane's own title (T5: 20, up from 17 — at 17 it was a twin of the 15pt tile
    /// titles under it). 20 is where SF switches to its Display cut.
    static let paneTitle = PDS.Typography.paneTitle
    static let paneTitleKerning: CGFloat = -0.3
    /// A tile's title (title3, emphasized).
    static let tileTitle = PDS.Typography.rowTitle
    static let tileTitleKerning: CGFloat = -0.2
    /// A label naming a group — swatch rows, preview wells, provider group headers
    /// (headline). Primary ink: a heading is never quieter than what it heads.
    static let groupLabel = PDS.Typography.rowTitle
    /// Help lines, counts, and statuses (subheadline). Regular weight only; a status sets
    /// itself apart with an icon or colour. Warning-coloured statuses keep `.medium`.
    static let help = PDS.Typography.secondary
    /// The caption under a swatch or thumbnail (T7: 11, off the 10.5 half-step).
    static let swatchLabel = PDS.Typography.secondary
    /// Small print: emails, tags, preview captions (footnote).
    static let footnote = PDS.Typography.secondary
}

/// T1: the one group-label treatment — Format / Shape / Fill, Display, In your menu bar,
/// and every other label that names the controls under it.
struct SettingsGroupLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(SettingsType.groupLabel)
    }
}

/// Settings copy that more than one pane prints, so the two can never drift into two
/// wordings of one rule.
enum SettingsCopy {
    /// R2B1/PB9: one constant for the "off" consequence, shown as an Accounts help line and
    /// as the Menu Bar pane's Off-tag tooltip. No trailing stop — it is a label, not prose,
    /// and the two sites used to disagree on exactly that.
    static let providerOffNotice = "Not read while this provider is off"

    /// The same notice as a clause after the Menu Bar pane's "Off" tag, derived rather than
    /// retyped so VoiceOver and the tooltip stay one sentence.
    static let providerOffAccessibilityLabel =
        "Off: " + providerOffNotice.prefix(1).lowercased() + providerOffNotice.dropFirst()

    /// KTD21 (OpenCode plan): one OpenCode home sees only the Console workspace its client has
    /// active. Visible help under the OpenCode group in Settings › Accounts, and the planned
    /// tooltip on the no-Go row; one constant so the two never drift.
    static let opencodeWorkspaceScope = "OpenCode reports only the active Console workspace"

    /// D7/AE7 (OpenCode plan): the built-in sign-in warning, printed by the popover and
    /// Settings. U12 (b): a Console login adds an OAuth credential and makes it the active
    /// one; a stored API key is kept. KTD10: a user who moved OpenCode's data with XDG
    /// variables has a Terminal that reads elsewhere, so the Terminal claim stays "normally".
    static let opencodeBuiltInSignInWarning = "This adds an OpenCode Console login to the default OpenCode setup on this Mac, which Terminal normally uses too, and makes it the active login. A saved API key stays saved. To track a different Console account without changing this one, add it as a separate account."

    /// KTD11: upstream's logout asks in Terminal which login to remove and removes only that one.
    static let opencodeBuiltInResetWarning = "OpenCode asks in Terminal which login to sign out, then signs in to Console again. This changes the default OpenCode setup on this Mac, which Terminal normally uses too. Only the login you pick is removed. To track a different Console account instead, add it as a separate account."
}


/// R2M6: the hover flag `SettingsSwatchButtonStyle` publishes to the selection chrome inside
/// its label. The chrome owns every fill and border a swatch draws, so hover has to reach it
/// rather than stack a second neutral wash on top of a selected swatch's accent fill.
private struct SettingsSwatchHoverKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var settingsSwatchHovering: Bool {
        get { self[SettingsSwatchHoverKey.self] }
        set { self[SettingsSwatchHoverKey.self] = newValue }
    }
}

/// R2M6: the press-and-hover pair for the 17 Appearance swatches — the third control family
/// in the app, and the only one PA11b's "every custom button needs a press state" never
/// reached. Until this, clicking an already-selected swatch did literally nothing and the
/// first feedback on an unselected one arrived after the commit.
///
/// Hover lives in the chrome (see the environment flag above); this style owns the press.
/// No hover scale — a swatch is a plate in a grid, and lifting one shifts its neighbours'
/// apparent alignment.
struct SettingsSwatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsSwatchBody(configuration: configuration)
    }

    private struct SettingsSwatchBody: View {
        let configuration: Configuration

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        /// The disabled Tube swatch opts out of both bands: it already reads at 0.45 and a
        /// hover fill under a control that cannot be clicked teaches a false affordance.
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            // S3A: feedback lands on pointer-down and returns on settle.
            let pressAnimation = configuration.isPressed ? PacemarkMotion.pressDown : PacemarkMotion.settle
            configuration.label
                .environment(\.settingsSwatchHovering, hovering && isEnabled)
                // S2A: scaling is movement, so Reduce Motion drops it while the chrome's
                // fills below keep their timing — the `HoverButtonStyle` split.
                .scaleEffect(configuration.isPressed ? PacemarkMotion.pressScale : 1)
                .animation(
                    PacemarkMotion.resolved(pressAnimation, .movement, reduceMotion: reduceMotion),
                    value: configuration.isPressed
                )
                .onHover { hovering = $0 }
        }
    }
}

/// SM1: whether a swatch row's selection plate travels. Set by `settingsSelectionGroup(value:)`;
/// false outside a group or under Reduce Motion, where the chrome falls back to cross-fading
/// the ring in place.
private struct SettingsSelectionTravelsKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var settingsSelectionPlateTravels: Bool {
        get { self[SettingsSelectionTravelsKey.self] }
        set { self[SettingsSelectionTravelsKey.self] = newValue }
    }
}

/// SP1: what the selected swatch tells its row's plate: where it is, and whether the pointer
/// is over it (R2M6's deeper hover fill).
struct SettingsSelectionPlateAnchor {
    let bounds: Anchor<CGRect>
    let hovering: Bool
}

/// SP1: the selected swatch's anchor, read once by the row that owns the plate.
struct SettingsSelectionPlateKey: PreferenceKey {
    static var defaultValue: SettingsSelectionPlateAnchor? { nil }

    static func reduce(value: inout SettingsSelectionPlateAnchor?, nextValue: () -> SettingsSelectionPlateAnchor?) {
        value = value ?? nextValue()
    }
}

/// SM1: one picker row whose selection plate travels. Each row draws its own plate, so
/// Format, Shape, and Fill never trade plates with each other.
///
/// SP1 (2026-10-30): the plate is one view in the row's background, framed from the selected
/// swatch's anchor, not a `matchedGeometryEffect` hop between swatches. On macOS 15 the
/// matched plate's slide terminated the app. By the backtrace, SwiftUI rendered it
/// asynchronously, and the Settings window's root `NSHostingView` then cancelled that render
/// and re-marked its constraints on every Update Constraints pass until AppKit threw
/// (`_postWindowNeedsUpdateConstraints`, "more Update Constraints in Window passes than there
/// are views in the window"). A frame read off a layout anchor only resolves in a main-thread
/// layout pass, the path Format always took because its specimen changes height. macOS 26
/// never crashed. Bisected in a macOS 15.7.7 VM; see
/// `docs/solutions/ui/settings-matched-geometry-crash-macos15.md`. Don't bring
/// `matchedGeometryEffect` back to Settings without re-running that matrix.
private struct SettingsSelectionGroup<Value: Equatable>: ViewModifier {
    let value: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let travels = !reduceMotion
        content
            .environment(\.settingsSelectionPlateTravels, travels)
            // Behind every swatch, so the plate sits under each swatch's content as the
            // per-swatch plate did; the selected swatch's own layer is clear (see the chrome).
            .backgroundPreferenceValue(SettingsSelectionPlateKey.self) { plate in
                if travels, let plate {
                    GeometryReader { proxy in
                        let rect = proxy[plate.bounds]
                        SettingsSelectionPlate(hovering: plate.hovering)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // The anchor stops at its own row.
            .transformPreference(SettingsSelectionPlateKey.self) { $0 = nil }
            // The row-level scope is what animates the plate's frame from the old swatch to the
            // new one; each swatch's own `isSelected` scope below carries the same spring, so
            // the two can never disagree.
            .animation(
                PacemarkMotion.resolved(PacemarkMotion.selectionTravel, .movement, reduceMotion: reduceMotion),
                value: value
            )
    }
}

/// SM1: the travelling plate: an accent fill under a 2pt accent ring.
private struct SettingsSelectionPlate: View {
    let hovering: Bool

    var body: some View {
        let shape = SettingsSelectionChrome.shape
        shape
            .fill(SettingsSelectionChrome.plateFill(hovering: hovering))
            .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
    }
}

/// PB13: one selection ring for every picker in Settings. `MeterStyleTile`,
/// `ThemeThumbnailPicker`, and `InAppDisplayTile` each carried a verbatim copy of this
/// ring, accent fill, and animation, so the three pickers standing side by side in
/// Appearance could silently drift apart on any one edit.
///
/// SM1 (2026-09-22): inside a `settingsSelectionGroup`, the accent ring and fill are one
/// plate that slides from the old swatch to the new one, the way a segmented control's
/// thumb does, instead of one ring fading out while another fades in two swatches away.
/// Every unselected swatch keeps its own hairline and hover fill; the plate passes under them.
private struct SettingsSelectionChrome: ViewModifier {
    let isSelected: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsSwatchHovering) private var hovering
    @Environment(\.settingsSelectionPlateTravels) private var travels

    /// R2B3: 11, concentric with the r6 well the swatch body draws inside 5pt of padding.
    /// At r8 the ring was less round than the well it framed — the loudest "feels off"
    /// there is — and fixing it here fixes all three pickers at once.
    static let cornerRadius: CGFloat = 11

    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var shape: RoundedRectangle { Self.shape }

    /// R2M6: a selected swatch *deepens* its own accent fill rather than stacking a neutral
    /// hover wash on top of it, so hover reads as one surface responding, not two.
    static func plateFill(hovering: Bool) -> Color {
        Color.accentColor.opacity(hovering ? 0.12 : 0.08)
    }

    /// The per-swatch layer. With a travelling plate, a selected swatch's own layer goes
    /// quiet (clear fill, no hairline) because the row's plate under it draws the selected
    /// state; a hairline on top would cut into the plate's ring.
    private var fillColor: Color {
        if isSelected { return travels ? .clear : Self.plateFill(hovering: hovering) }
        return hovering ? Color.primary.opacity(0.05) : .clear
    }

    private var borderColor: Color {
        if isSelected { return travels ? .clear : .accentColor }
        return hovering
            ? Color.primary.opacity(0.14)
            : ClaudeSetupStyle.hairline(dark: colorScheme == .dark)
    }

    private var selectionAnimation: Animation? {
        // R2B4: `settle`, not `pressDown`. Selection is a settled state change; the 100ms
        // press curve belongs to the press that caused it, which the style above owns.
        // S2A: the in-place ring is colour work, so Reduce Motion keeps the cross-fade;
        // the travelling plate only exists when motion is allowed.
        travels
            ? PacemarkMotion.selectionTravel
            : PacemarkMotion.resolved(PacemarkMotion.settle, .crossfade, reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .contentShape(shape)
            .background {
                shape
                    .fill(fillColor)
                    .overlay {
                        shape.strokeBorder(borderColor, lineWidth: isSelected && !travels ? 2 : 1)
                    }
            }
            // SP1: inside the button label, so the anchor carries the press scale and the
            // plate presses with its swatch, as it did when each swatch drew its own.
            .anchorPreference(key: SettingsSelectionPlateKey.self, value: .bounds) { bounds in
                isSelected && travels ? SettingsSelectionPlateAnchor(bounds: bounds, hovering: hovering) : nil
            }
            .animation(selectionAnimation, value: isSelected)
            // S3A: hover in fast, out slow — the fill is there when the pointer arrives and
            // lingers a beat when it leaves.
            .animation(
                PacemarkMotion.resolved(
                    hovering ? PacemarkMotion.hoverIn : PacemarkMotion.hoverOut,
                    .crossfade,
                    reduceMotion: reduceMotion
                ),
                value: hovering
            )
    }
}

extension View {
    /// The selected/unselected chrome for a Settings swatch or thumbnail (PB13).
    func selectionChrome(isSelected: Bool) -> some View {
        modifier(SettingsSelectionChrome(isSelected: isSelected))
    }

    /// SM1: marks one picker row — the grid holding its swatches — so the selection plate
    /// slides between them. `value` is the row's current selection.
    func settingsSelectionGroup<Value: Equatable>(value: Value) -> some View {
        modifier(SettingsSelectionGroup(value: value))
    }
}

private struct SettingsRevealTransitionModifier: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .offset(y: active ? 4 : 0)
            .blur(radius: active ? 1.5 : 0)
    }
}

extension AnyTransition {
    /// Enter with the settle vocabulary (opacity + 4pt rise + slight blur), exit
    /// opacity-only — exits softer than enters.
    static var settingsReveal: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: SettingsRevealTransitionModifier(active: true),
                identity: SettingsRevealTransitionModifier(active: false)
            ),
            removal: .opacity
        )
    }

    /// R2M7/S2A: the same reveal, split by kind. The rise and the blur are movement and drop
    /// under Reduce Motion; the fade is a cross-fade and keeps its timing. A `.animation`
    /// scope cannot split a transition from the layout change beside it, so the split has to
    /// live in the transition itself — which is why the API-spend reveal could only choose
    /// between "no fade at all" and "a 4pt rise under Reduce Motion" before.
    ///
    /// RM1: under Reduce Motion the fade carries its own `settle`, so the scope that inserts
    /// it can resolve as `.movement` and let the height snap.
    static func settingsReveal(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? PacemarkMotion.fade(PacemarkMotion.settle, reduceMotion: true) : .settingsReveal
    }

    /// SM2: the Settings pane switch. The incoming pane fades in out of a slight blur on
    /// `paneIn`; the outgoing one fades out fast on `paneOut`, so the two never sit on screen
    /// at half opacity together. S2A: the blur is movement and drops under Reduce Motion;
    /// both fades keep their timing.
    static func settingsPane(reduceMotion: Bool) -> AnyTransition {
        let insertion: AnyTransition = reduceMotion
            ? .opacity
            : .modifier(
                active: SettingsPaneTransitionModifier(active: true),
                identity: SettingsPaneTransitionModifier(active: false)
            )
        return .asymmetric(
            insertion: insertion.animation(PacemarkMotion.paneIn),
            removal: AnyTransition.opacity.animation(PacemarkMotion.paneOut)
        )
    }
}

private struct SettingsPaneTransitionModifier: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active ? 3 : 0)
    }
}

extension View {
    func settingsPreviewWell(
        dark: Bool,
        verticalPadding: CGFloat,
        horizontalPadding: CGFloat = 9,
        cornerRadius: CGFloat
    ) -> some View {
        self
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                ProviderStyle.recessedWell(dark: dark),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
    }
}
