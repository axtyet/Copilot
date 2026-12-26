import Foundation

@MainActor
@Observable
final class PlayerBangumiInfoModel {
    var item: BangumiItem?

    func load(id: Int) async {
        if let cached = BangumiSubjectCache.shared.item(for: id) {
            item = cached
        } else if id > 0 {
            item = await BangumiAPI.info(id: id)
        }
    }
}
