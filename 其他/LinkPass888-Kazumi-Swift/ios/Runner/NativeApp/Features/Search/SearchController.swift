import Observation

@MainActor
@Observable
final class SearchController {
    static let pageSize = 20
    static let maxPagesPerSearch = 3

    private var searchOffset = 0
    private var searchGeneration = 0

    private(set) var hasMoreSearchResults = true
    private(set) var isLoading = false
    private(set) var isTimeOut = false
    private(set) var bangumiList: [BangumiItem] = []

    func searchBangumi(_ input: String, type: String = "add") async {
        if type == "add" && (isLoading || !hasMoreSearchResults) { return }
        guard !Task.isCancelled else { return }
        let generation: Int
        if type == "add" {
            generation = searchGeneration
        } else {
            searchGeneration += 1
            generation = searchGeneration
        }

        isLoading = true
        isTimeOut = false
        if type != "add" {
            bangumiList = []
            searchOffset = 0
            hasMoreSearchResults = true
        }
        guard !shouldAbandon(generation) else { return }

        let filterState = SearchParser(input).toFilterState()
        if let id = Int(filterState.id), !filterState.id.isEmpty {
            let item = await BangumiAPI.info(id: id)
            guard !shouldAbandon(generation) else { return }
            if let item { bangumiList = [item] }
            hasMoreSearchResults = false
            isLoading = false
            isTimeOut = bangumiList.isEmpty
            return
        }

        var pagesFetched = 0
        repeat {
            guard !shouldAbandon(generation) else { return }
            let page = await BangumiAPI.search(
                keyword: filterState.keyword,
                tags: filterState.tags,
                limit: Self.pageSize,
                offset: searchOffset,
                sort: filterState.sort,
                airDateRange: filterState.effectiveDateRange.map { [$0.start, $0.end] },
                rankFilter: filterState.rankRange.map { range in
                    var filter: [String] = []
                    if let min = range.min { filter.append(">=\(min)") }
                    if let max = range.max { filter.append("<=\(max)") }
                    return filter
                },
                scoreFilter: filterState.scoreRange.map { range in
                    var filter: [String] = []
                    if let min = range.min { filter.append(">=\(min)") }
                    if let max = range.max { filter.append("<=\(max)") }
                    return filter
                },
                weekdays: filterState.weekdays
            )
            guard !shouldAbandon(generation) else { return }
            guard let page else { break }
            pagesFetched += 1
            searchOffset += page.rawCount
            hasMoreSearchResults = page.rawCount == Self.pageSize
            bangumiList.append(contentsOf: page.items)
            if !bangumiList.isEmpty || !hasMoreSearchResults { break }
        } while pagesFetched < Self.maxPagesPerSearch && !Task.isCancelled

        isLoading = false
        isTimeOut = bangumiList.isEmpty
    }

    private func shouldAbandon(_ generation: Int) -> Bool {
        guard !Task.isCancelled, generation == searchGeneration else {
            if generation == searchGeneration {
                isLoading = false
            }
            return true
        }
        return false
    }

    func clear() {
        searchGeneration += 1
        bangumiList = []
        searchOffset = 0
        hasMoreSearchResults = true
        isTimeOut = false
        isLoading = false
    }
}
