//
//  PlayerCommentsModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：评论那一组状态与加载 / 排序逻辑。
//
//  归属：这部番的吐槽（按需加载，进页面不拉）、加载代号（切集 / 重载时
//  作废上一轮请求）、排序方向（最新优先还是最早优先；切换时只在本地
//  重排，不再请求）与当前看的是哪一集的评论（nil 就是整部番）。
//

import Foundation

/// 播放页评论状态与加载逻辑（`PlayerScreen` 里 `@State` 持有）。
/// 标 @MainActor：加载是 async，写回评论状态时必须落在主线程，
/// 跟 PlayerBangumiInfoModel 同一个写法。
@MainActor
@Observable
final class PlayerCommentsModel {
    /// 这部番的吐槽（按需加载，进页面不拉）。
    var comments: [BangumiCommentItem] = []
    var commentTotal = 0
    var isLoadingComments = false
    var commentRequestGeneration = 0
    var commentLoadFailed = false
    /// 评论：最新优先还是最早优先；切换时只在本地重排，不再请求。
    var isCommentsAscending = false
    /// 当前看的是哪一集的评论（nil 就是整部番），切集时用。
    var commentEpisode: Int?

    /// 进评论页才拉，拉过就不重复拉；切集或刷新时也走 load。
    private func defaultEpisode(currentEpisode: Int?, episodeCount: Int) -> Int? {
        guard let ep = currentEpisode, ep >= 1, ep <= episodeCount else { return nil }
        return ep
    }

    func ensureDefaultEpisode(currentEpisode: Int, episodeCount: Int) {
        // 只在「还没定过集」时默认到当集；用户切过就不再覆盖
        if commentEpisode == nil, let ep = defaultEpisode(currentEpisode: currentEpisode, episodeCount: episodeCount) {
            commentEpisode = ep
        }
    }

    func loadIfNeeded(bangumiID: Int, currentEpisode: Int?, episodeCount: Int) {
        guard comments.isEmpty, !isLoadingComments else { return }
        Task { await reload(bangumiID: bangumiID, currentEpisode: currentEpisode, episodeCount: episodeCount) }
    }

    func reload(bangumiID: Int, currentEpisode: Int?, episodeCount: Int) async {
        commentRequestGeneration &+= 1
        let generation = commentRequestGeneration
        isLoadingComments = true
        defer {
            if generation == commentRequestGeneration { isLoadingComments = false }
        }
        // 评论区默认只看当集：没定过就按当前集补上，失败才退回上一口径
        if commentEpisode == nil, let ep = defaultEpisode(currentEpisode: currentEpisode, episodeCount: episodeCount) {
            commentEpisode = ep
        }
        let episode = commentEpisode
        let page: BangumiCommentPage
        if let ep = episode, let eid = await BangumiAPI.episodeID(subjectID: bangumiID, episode: ep) {
            guard generation == commentRequestGeneration, episode == commentEpisode else { return }
            page = await BangumiAPI.episodeComments(episodeID: eid)
        } else {
            // 兜底：当集还没解析出来或取不到 episodeID 时，退回整部番（避免空屏）
            guard generation == commentRequestGeneration, episode == commentEpisode else { return }
            page = await BangumiAPI.comments(subjectID: bangumiID)
        }
        guard generation == commentRequestGeneration, episode == commentEpisode else { return }
        var items = page.items
        // 排序：主分支在拿到就排好，这里沿用同一规则（按 updatedAt）
        items.sort { isCommentsAscending ? $0.updatedAt < $1.updatedAt : $0.updatedAt > $1.updatedAt }
        comments = items
        commentTotal = page.total
    }

    func switchEpisode(_ episode: Int?, bangumiID: Int, currentEpisode: Int?, episodeCount: Int) {
        commentRequestGeneration &+= 1
        commentEpisode = episode
        comments = []
        commentTotal = 0
        Task { await reload(bangumiID: bangumiID, currentEpisode: currentEpisode, episodeCount: episodeCount) }
    }

    func applySort() {
        guard !comments.isEmpty else { return }
        comments.sort { isCommentsAscending ? $0.updatedAt < $1.updatedAt : $0.updatedAt > $1.updatedAt }
    }
}
