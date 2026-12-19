import Foundation

/// Count and state copy shared by Search, Genres and People screens.
extension AppStrings {
    public func creditCount(_ count: Int) -> String {
        String(format: count == 1 ? people.creditCountOne : people.creditCountMany, count)
    }

    public func genreCount(_ count: Int) -> String {
        String(format: count == 1 ? genres.countOne : genres.countMany, count)
    }

    public func peopleCount(_ count: Int) -> String {
        String(format: count == 1 ? people.countOne : people.countMany, count)
    }

    public func suggestion(_ text: String) -> String {
        String(format: search.suggestionFormat, text)
    }

    public func searchResultCount(_ count: Int) -> String {
        String(format: count == 1 ? search.resultCountOne : search.resultCountMany, count)
    }

    public func searchTabEmptyTitle(_ label: String) -> String {
        String(format: search.tabEmptyTitleFormat, label)
    }

    public func searchTabEmptyYetTitle(_ label: String) -> String {
        String(format: search.tabEmptyYetTitleFormat, label)
    }

    public func searchPeopleMatched(_ count: Int) -> String {
        String(format: count == 1 ? search.noMediaFoundBodyOne : search.noMediaFoundBodyMany, count)
    }
}
