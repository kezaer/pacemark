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
        case .codex: "Codex"
        case .grok, .cursor: "Grok Build"
        case .copilot: "Copilot"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        default: raw.capitalized
        }
    }

    public var description: String { raw }
}

/// Presentation for a subscription card and all of its sources. Its mark may change
/// with the reading. ProviderID and AccountKey continue to identify the source.
public struct SubscriptionProviderPresentation: Equatable, Sendable {
    public let name: String
    public let glyph: MenuBarGlyphKind
    public let titleHelp: String?

    public init(providerID: ProviderID, name: String? = nil, liveReadings: [UsageSnapshot] = []) {
        let isGrokBuild = providerID.subscriptionCardID == .grok
        let isShared = isGrokBuild && !liveReadings.isEmpty && liveReadings.allSatisfy(\.usesUnifiedGrokBilling)
        self.name = isShared ? "X" : (name ?? providerID.displayName)
        glyph = isShared ? .xSubscription : .providerMark(providerID)
        titleHelp = if isShared {
            "Shared X Subscription usage: Grok chat, Grok Build and Grok Bot draw from this pool."
        } else if isGrokBuild {
            "Grok Build coding allowance. Grok chat usage on X Premium isn’t reported by any official tool."
        } else {
            nil
        }
    }
}
