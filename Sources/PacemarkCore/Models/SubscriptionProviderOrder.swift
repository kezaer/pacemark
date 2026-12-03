import Foundation

enum SubscriptionProviderOrder {
    static func merging(_ saved: [ProviderID], with builtIn: [ProviderID]) -> [ProviderID] {
        (saved + builtIn).uniqued()
    }

    /// Replace only the slots belonging to the surface that initiated the reorder.
    /// Off, untracked and unrecognized providers retain their positions.
    static func replacing(_ subset: [ProviderID], in order: [ProviderID]) -> [ProviderID] {
        let ids = Set(subset)
        guard ids.count == subset.count, ids.isSubset(of: Set(order)) else { return order }
        var replacements = subset.makeIterator()
        return order.map { id in
            ids.contains(id) ? replacements.next() ?? id : id
        }
    }

    static func moving(_ provider: ProviderID, by offset: Int, in order: [ProviderID]) -> [ProviderID] {
        guard let from = order.firstIndex(of: provider), offset != 0,
              offset >= -from, offset < order.count - from else { return order }
        var result = order
        result.remove(at: from)
        result.insert(provider, at: from + offset)
        return result
    }
}
