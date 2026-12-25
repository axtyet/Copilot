//
//  PlayerWatchProgress.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：把一次播放位置写进观看历史的自由函数。
//

/// 把一次播放位置写进观看历史（对应原版 history 记录）。
///
/// 抽成自由函数是为了让 `surface.onFinish` 那个长期存活的开包
/// 也能直接写进度，而不必把整个 View 捕进去。
/// 保留真实观看进度写入历史（含结尾 5 秒内，保证历史页进度条与 `isFinished` 状态准确）；
/// 下次起播时由恢复逻辑跳过最后 5 秒的续播定位，直接从头播。
@MainActor
func persistWatchProgress(
    library: LibraryStore,
    privateMode: Bool,
    controller: PlayerController,
    position: Double,
    duration: Double
) {
    // 隐身模式：不写观看记录（LP 清单「隐身模式」，Ato：进历史前判一下）。
    guard !privateMode else { return }
    // 没真播过就不进历史（LP 2026-10-25）：「剧集查询失败」那种一次都没起播的，
    // 位置停在 0、时长也拿不到，写进去就是一条 0 进度的空记录。
    guard position.isFinite, duration.isFinite, duration > 0, position >= 1 else { return }
    let progress = min(position, duration)
    // 离线从历史进来时播放源可能一直没重建出来：规则名按卡片上那条算，
    // 剧名退回已经存过的记录。用空串去写会新建一条空白历史，本次离线进度
    // 就回不到原来那张卡片上（#27）。
    let pluginName = controller.effectivePluginName
    let entry = library.entry(for: controller.bangumiID)
    let storedName = [
        controller.source?.itemName,
        library.record(for: controller.bangumiID, pluginName: pluginName)?.bangumiName,
        entry?.displayName,
    ].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    let storedImage = entry?.imageURL ?? ""
    // 走 store 那一个入口写进度：同一「规则 + 番剧」只留一份记录，
    // 每一集各带自己的线路号（main 的 History.progresses）。
    library.recordWatch(
        bangumiID: controller.bangumiID,
        bangumiName: storedName,
        imageURL: storedImage,
        pluginName: pluginName,
        episodeNumber: controller.currentEpisode,
        // 原生这边只有 URL，没有集标题，留空由历史页回退成「第 N 话」。
        episodeTitle: "",
        // 下次从详情页「开始观看」时按这条线路接上（main 记线路的原因）。
        road: controller.selectedRoad,
        position: progress,
        duration: duration.isFinite && duration > 0 ? duration : 0
    )

    // 没追过番的条目，名字和封面在上面都是空串，记录就成了空壳。
    // Colo 3554：缺的那几样用番剧 ID 向 Bangumi 取一次、写回同一条记录；
    // 这里补、不在列表里就地补，别处读同一条记录也就都有名字了。
    guard storedName.isEmpty || storedImage.isEmpty else { return }
    let bangumiID = controller.bangumiID
    Task { @MainActor in
        guard let item = await BangumiAPI.info(id: bangumiID) else { return }
        library.backfillHistoryMeta(
            bangumiID: bangumiID,
            name: item.displayName,
            imageURL: item.largeImage
        )
    }
}
