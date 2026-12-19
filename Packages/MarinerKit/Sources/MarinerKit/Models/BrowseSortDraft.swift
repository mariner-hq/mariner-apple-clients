import Foundation

/// Pure editing state for an ordered compound sort list. Duplicate fields are
/// rejected so every level is meaningful and request encoding stays stable.
public struct BrowseSortDraft: Sendable, Equatable {
    public private(set) var sorts: [BrowseSort]
    public let defaultSort: BrowseSort

    public init(sorts: [BrowseSort], defaultSort: BrowseSort = .titleAsc) {
        self.defaultSort = defaultSort
        self.sorts = BrowseSort.normalized(sorts, fallback: defaultSort)
    }

    public var primary: BrowseSort {
        sorts.first ?? defaultSort
    }

    public var tokens: [String] {
        sorts.map(\.rawValue)
    }

    public var canAddTiebreaker: Bool {
        sorts.count < BrowseSortField.allCases.count
    }

    public func canRemove(at index: Int) -> Bool {
        sorts.count > 1 && sorts.indices.contains(index)
    }

    /// Fields not already used by another level, plus the current level's
    /// field, so a field cannot silently duplicate across levels.
    public func availableFields(at index: Int) -> [BrowseSortField] {
        guard sorts.indices.contains(index) else { return BrowseSortField.allCases }
        let current = sorts[index].field
        let used = Set(sorts.enumerated().compactMap { offset, sort in
            offset == index ? nil : sort.field
        })
        return BrowseSortField.allCases.filter { $0 == current || !used.contains($0) }
    }

    public mutating func setField(_ field: BrowseSortField, at index: Int) {
        guard sorts.indices.contains(index), availableFields(at: index).contains(field) else { return }
        sorts[index] = BrowseSort(field: field, direction: sorts[index].direction)
    }

    public mutating func setDirection(_ direction: BrowseSortDirection, at index: Int) {
        guard sorts.indices.contains(index) else { return }
        sorts[index] = BrowseSort(field: sorts[index].field, direction: direction)
    }

    public mutating func toggleDirection(at index: Int) {
        guard sorts.indices.contains(index) else { return }
        let next: BrowseSortDirection = sorts[index].direction == .asc ? .desc : .asc
        setDirection(next, at: index)
    }

    @discardableResult
    public mutating func addTiebreaker() -> Bool {
        guard canAddTiebreaker else { return false }
        let used = Set(sorts.map(\.field))
        let preferred = BrowseSortField.year
        let field = !used.contains(preferred)
            ? preferred
            : BrowseSortField.allCases.first { !used.contains($0) }
        guard let field else { return false }
        sorts.append(BrowseSort(field: field, direction: .desc))
        return true
    }

    public mutating func remove(at index: Int) {
        guard canRemove(at: index) else { return }
        sorts.remove(at: index)
    }

    public mutating func reset() {
        sorts = [defaultSort]
    }

    public var appliedSorts: [BrowseSort] {
        BrowseSort.normalized(sorts, fallback: defaultSort)
    }
}
