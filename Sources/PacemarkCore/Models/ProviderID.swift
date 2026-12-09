/// Stable identifier for a usage provider. A struct rather than a closed enum so a
/// third provider can be added (R13) without changing this type.
public struct ProviderID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }

    public static let claude = ProviderID("claude")
    public static let codex = ProviderID("codex")
    public static let grok = ProviderID("grok")
    /// The legacy subscription source key also identifies the `agent` CLI slot.
    /// Keep its raw value for existing accounts, meters, and notification settings.
    public static let cursor = ProviderID("cursor")

    public var subscriptionCardID: ProviderID { self == .cursor ? .grok : self }

    /// Names the tool a person runs, never the subscription they pay for. Setup, sign-in and
    /// install copy keeps it, so a card branded "ChatGPT" still sends people to the Codex CLI.
    public var toolName: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        default: displayName
        }
    }

    /// The card's name follows the product the user pays for, not the CLI that reports it.
    public var brandsSubscriptionName: Bool {
        switch subscriptionCardID {
        case .grok, .codex, .antigravity: true
        default: false
        }
    }

    public var subscriptionGlyph: MenuBarGlyphKind {
        subscriptionCardID == .grok ? .xSubscription : .providerMark(self)
    }

    public var grokBuildSourceName: String? {
        switch self {
        case .grok: "Grok Build CLI"
        case .cursor: "Agent CLI"
        default: nil
        }
    }

    public static let copilot = ProviderID("copilot")
    /// KTD13 (OpenCode plan): the raw value is stored and synced, so it never changes.
    public static let opencode = ProviderID("opencode")
    /// The raw value is stored and synced, so it never changes.
    public static let antigravity = ProviderID("antigravity")

    /// Human-facing provider name. Registry-backed so display strings never reach for a
    /// Claude-or-Codex ternary (KTD9 switch-site inventory). An unknown id falls back to a
    /// capitalized raw so a future provider still reads reasonably before it is named here.
    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "ChatGPT"
        case .grok, .cursor: "X Subscription"
        case .copilot: "Copilot"
        case .opencode: "OpenCode"
        case .antigravity: "Google AI Ultra"
        default: raw.capitalized
        }
    }

    public var description: String { raw }
}

/// Presentation for a subscription card and all of its sources.
public struct SubscriptionProviderPresentation: Equatable, Sendable {
    public let name: String
    public let glyph: MenuBarGlyphKind
    public let titleHelp: String?

    public init(providerID: ProviderID, name: String? = nil) {
        let card = providerID.subscriptionCardID
        self.name = card.brandsSubscriptionName ? card.displayName : (name ?? card.displayName)
        glyph = card.subscriptionGlyph
        titleHelp = card == .grok
            ? "Usage reported by the Grok Build CLI or Agent CLI. A shared allowance can include Grok chat usage."
            : nil
    }
}
