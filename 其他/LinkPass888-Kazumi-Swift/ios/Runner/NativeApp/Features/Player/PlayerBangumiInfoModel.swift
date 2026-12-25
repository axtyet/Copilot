//
//  PlayerBangumiInfoModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：宽屏非全屏左栏下方信息卡使用的
//  番剧元数据缓存。
//
//  只给信息卡兜底用（评分 / 开播 / 简介 / 标签），库里有条目时
//  以库为准。
//
//  标 @MainActor：load 是 async，写回 item 时必须落在主线程，
//  跟 PlayerSurfaceModel / PlayerSurfaceFeedbackModel 同一个写法。
//

import Foundation

/// 播放页番剧信息缓存（`PlayerScreen` 里 `@State` 持有）。
@MainActor
@Observable
final class PlayerBangumiInfoModel {
    var item: BangumiItem?

    /// 先读缓存，没有再请求。
    func load(id: Int) async {
        if let cached = BangumiSubjectCache.shared.item(for: id) {
            item = cached
        } else if id > 0 {
            item = await BangumiAPI.info(id: id)
        }
    }
}
