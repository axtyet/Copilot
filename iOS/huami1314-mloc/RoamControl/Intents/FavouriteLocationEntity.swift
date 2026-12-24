import AppIntents
import Foundation

/// 把收藏地点暴露给「快捷指令」，作为位置模拟指令的可选参数。
struct FavouriteLocationEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "收藏地点")
    }

    static var defaultQuery = FavouriteLocationQuery()

    let id: String
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double

    var displayRepresentation: DisplayRepresentation {
        if subtitle.isEmpty {
            return DisplayRepresentation(title: "\(name)")
        }
        return DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)")
    }

    var target: LocationTarget {
        LocationTarget(
            name: name,
            subtitle: subtitle,
            latitude: latitude,
            longitude: longitude
        )
    }

    init(_ target: LocationTarget) {
        self.id = target.id
        self.name = target.name
        self.subtitle = target.subtitle
        self.latitude = target.latitude
        self.longitude = target.longitude
    }
}

struct FavouriteLocationQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [FavouriteLocationEntity] {
        // 收藏数据由主线程隔离的 AppModel 持有，这里显式跳到主线程读取。
        await MainActor.run {
            AppModel.shared.favouriteLocations
                .filter { identifiers.contains($0.id) }
                .map(FavouriteLocationEntity.init)
        }
    }

    /// 快捷指令在选择参数时展示的候选，即用户收藏的全部地点。
    func suggestedEntities() async throws -> [FavouriteLocationEntity] {
        await MainActor.run {
            AppModel.shared.favouriteLocations.map(FavouriteLocationEntity.init)
        }
    }
}
