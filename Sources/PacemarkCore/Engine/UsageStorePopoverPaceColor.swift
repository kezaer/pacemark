import Foundation

@MainActor
extension UsageStore {
    /// Whether this popover limit takes its pace color. A saved choice wins; otherwise the
    /// default ticks weekly limits (or every non-5-hour limit for an account without one).
    /// A merged display row reads every key it represents, with the displayed key last.
    public func colorsPopoverWindowByPace(for key: AccountKey, kind: WindowKind, among kinds: [WindowKind]) -> Bool {
        let others = displayGroupKeys(for: key).subtracting([key]).sorted { $0.description < $1.description }
        let saved = (others + [key]).compactMap { popoverPaceColorChoices[$0]?[kind.persistentID] }.last
        return saved ?? PopoverPaceColoring.colorsByDefault(kind, among: kinds)
    }

    public func setPopoverWindowColorsByPace(_ colors: Bool, for key: AccountKey, kind: WindowKind,
                                             among kinds: [WindowKind]) {
        let id = kind.persistentID
        let isDefault = colors == PopoverPaceColoring.colorsByDefault(kind, among: kinds)
        var updated = popoverPaceColorChoices
        for member in displayGroupKeys(for: key) {
            var choices = updated[member] ?? [:]
            if isDefault {
                choices[id] = nil
            } else if choices[id] != nil || choices.count < PopoverPaceColoring.limit {
                choices[id] = colors
            }
            updated[member] = choices.isEmpty ? nil : choices
        }
        if updated != popoverPaceColorChoices { popoverPaceColorChoices = updated }
    }
}
