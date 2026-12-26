import Foundation

@MainActor
@Observable
final class PlayerCommentsModel {
    var comments: [BangumiCommentItem] = []
    var commentTotal = 0
    var isLoadingComments = false
    var commentRequestGeneration = 0
    var commentLoadFailed = false
    var isCommentsAscending = false
    var commentEpisode: Int?

    private func defaultEpisode(currentEpisode: Int?, episodeCount: Int) -> Int? {
        guard let ep = currentEpisode, ep >= 1, ep <= episodeCount else { return nil }
        return ep
    }

    func ensureDefaultEpisode(currentEpisode: Int, episodeCount: Int) {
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
        if commentEpisode == nil, let ep = defaultEpisode(currentEpisode: currentEpisode, episodeCount: episodeCount) {
            commentEpisode = ep
        }
        let episode = commentEpisode
        let page: BangumiCommentPage
        if let ep = episode, let eid = await BangumiAPI.episodeID(subjectID: bangumiID, episode: ep) {
            guard generation == commentRequestGeneration, episode == commentEpisode else { return }
            page = await BangumiAPI.episodeComments(episodeID: eid)
        } else {
            guard generation == commentRequestGeneration, episode == commentEpisode else { return }
            page = await BangumiAPI.comments(subjectID: bangumiID)
        }
        guard generation == commentRequestGeneration, episode == commentEpisode else { return }
        var items = page.items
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
