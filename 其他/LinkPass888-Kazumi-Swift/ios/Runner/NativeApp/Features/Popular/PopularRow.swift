import Foundation

enum PopularListSource: Hashable, Sendable {
    case trending
    case season
    case ranked
    case collected
    case tag(String)

    var title: String {
        switch self {
        case .trending: String(localized: "热门番组")
        case .season: String(localized: "本季新番")
        case .ranked: String(localized: "综合排名")
        case .collected: String(localized: "收藏榜")
        case .tag(let tag): tag
        }
    }
}

struct PopularRow: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var items: [PopularPoster]
    var list: PopularListSource?

    init(id: String, title: String, items: [PopularPoster], list: PopularListSource?) {
        self.id = id
        self.title = title
        self.items = items
        self.list = list
    }
}
