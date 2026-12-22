import Foundation

/// Retained ID membership for one paginated listing. Stores rebuild it when
/// the visible array is replaced and append through it on page loads, avoiding
/// a full ID scan on every incremental page. Memory is bounded to the IDs the
/// listing currently holds and is released on reset or replacement.
struct StoreMembership: Sendable {
    private var ids: Set<String> = []

    init() {}

    mutating func reset() {
        ids = []
    }

    mutating func replace<Element>(with elements: [Element], id: (Element) -> String) {
        ids = []
        guard !elements.isEmpty else { return }
        ids.reserveCapacity(elements.count)
        for element in elements {
            ids.insert(id(element))
        }
    }

    /// Appends elements whose ID is not already present, preserving incoming
    /// order and first occurrence across page boundaries.
    mutating func appendUnique<Element>(
        _ incoming: [Element],
        to existing: inout [Element],
        id: (Element) -> String
    ) {
        for element in incoming {
            if ids.insert(id(element)).inserted {
                existing.append(element)
            }
        }
    }

    /// Removes one ID when a store drops a row from its visible array.
    mutating func remove(_ id: String) {
        ids.remove(id)
    }
}
