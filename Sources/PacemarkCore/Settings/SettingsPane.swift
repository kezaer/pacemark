import Foundation

/// The case order is the Settings sidebar order.
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general
    case accounts
    case menuBar
    case pace
    case appearance
    case notifications
    case warmUp
    case expiringResets
    case apiSpend
    case agents
    case about

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .general: "General"
        case .accounts: "Accounts"
        case .menuBar: "Menu Bar"
        case .pace: "Pace"
        case .appearance: "Popover"
        case .notifications: "Notifications"
        case .warmUp: "Warm-Up"
        case .expiringResets: "Expiring Resets"
        case .apiSpend: "API Spend"
        case .agents: "Agents"
        case .about: "About"
        }
    }

}
