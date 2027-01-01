import Foundation

struct HGSeries: Codable, Identifiable, Hashable {
    let series_id: String
    let series_title: String
    var cover: String?
    var episode_count: Int?
    var description: String?
    var tags: [String]?
    /// 榜单名次（只有榜单里有）
    var rank: Int? = nil
    /// 播放量（榜单 / 找剧带回）
    var plays: Int? = nil
    /// 封面左下角：「4381万热度」「共62万人在追」「3805万期待」（官方卡片同款，服务端给的原文）
    var heat: String? = nil
    /// 「爆剧」「新剧」「爆款新剧」等运营角标
    var badge: String? = nil
    /// 预约中（还没上线，不能播）
    var upcoming: Bool? = nil
    var id: String { series_id }
    var coverURL: URL? { cover.flatMap { $0.isEmpty ? nil : URL(string: $0) } }
    /// 红果之外的来源（西饭 / 河马）编号带前缀；弹幕和热评只有红果有。
    var source: HGSourceKind { HGSourceKind(id: series_id) }

    init(series_id: String, series_title: String, cover: String? = nil, episode_count: Int? = nil, description: String? = nil, tags: [String]? = nil) {
        self.series_id = series_id; self.series_title = series_title; self.cover = cover
        self.episode_count = episode_count; self.description = description; self.tags = tags
    }
}

enum HGSourceKind: String, CaseIterable, Identifiable {
    case hongguo, xifan, hema, external
    /// 搜索里能选的来源；external = 「我的片源」里的 NAS / 影视接口
    static let allCases: [HGSourceKind] = [.hongguo, .xifan, .hema]
    init(id: String) { self = id.hasPrefix("nas:") || id.hasPrefix("vod:") ? .external : id.hasPrefix("xifan:") ? .xifan : id.hasPrefix("hema:") ? .hema : .hongguo }
    var id: String { rawValue }
    var title: String { switch self { case .hongguo: "红果"; case .xifan: "西饭"; case .hema: "河马"; case .external: "我的片源" } }
}

struct HGGenre: Codable, Hashable, Identifiable {
    let slug: String
    let label: String
    var id: String { slug }
}

struct HGPage: Codable {
    let results: [HGSeries]
    let hasMore: Bool?
    let page: Int?
    let cursor: HGCursor?
    let genres: [HGGenre]?
}

struct HGCursor: Codable, Hashable {
    let search_id: String?
    let passback: String?
    let next_offset: Int?
}

struct HGEpisode: Codable, Hashable, Identifiable {
    let vid: String
    let number: Int
    var locked: Bool?
    var id: String { vid }
}

struct HGDetail: Codable, Hashable {
    let series_id: String
    let series_title: String
    let cover: String?
    let description: String?
    let episodes: [HGEpisode]
}

struct HGVariant: Codable, Hashable {
    let url: String
    let contentKey: String?
    let codec: String
    let quality: String
    let userAgent: String
    let referer: String
    /// 画面宽高、码率（bit/s）：清晰度切换按它挑；其他片源可能没有
    let width: Int?
    let height: Int?
    let bitrate: Int?
}

struct HGSource: Codable {
    let vid: String
    let variants: [HGVariant]
    var width: Int?
    var height: Int?
    /// 片源画幅（取源就带回来，不用下载）；接口没给宽高时 nil
    var isLandscape: Bool? {
        guard let w = width, let h = height, w > 0, h > 0 else { return nil }
        return w > h
    }
}

struct HGDanmakuItem: Codable {
    let time: Double
    let text: String
    let color: String?
    let mode: String?
    let id: String?
    let uid: String?
    let likes: Int?
}

struct HGReview: Codable, Hashable, Identifiable {
    let author: String
    let avatar: String?
    let content: String
    let created_at: Double?
    var likes: Int?
    /// 下面几项只有绿果核心给，有编号才能点赞、回复
    var cid: String? = nil
    var uid: String? = nil
    var liked: Bool? = nil
    var replies: Int? = nil
    var images: [HGReviewImage]? = nil
    var replyTo: String? = nil
    var id: String { cid ?? "\(author)|\(created_at ?? 0)|\(content.prefix(24))" }
}

struct HGReviewImage: Codable, Hashable { let url: String; let width: Double; let height: Double }

extension HGReview {
    init(core x: [String: Any]) {
        func s(_ k: String) -> String? { (x[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func n(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        let pics = (x["images"] as? [[String: Any]] ?? []).compactMap { i in
            (i["url"] as? String).flatMap { $0.isEmpty ? nil : HGReviewImage(url: $0, width: n(i["width"]), height: n(i["height"])) }
        }
        self.init(author: s("user") ?? "", avatar: s("avatar"), content: s("text") ?? "", created_at: n(x["created"]) * 1000,
                  likes: Int(n(x["likes"])), cid: s("id"), uid: s("userId"), liked: x["liked"] as? Bool ?? false,
                  replies: Int(n(x["replyCount"])), images: pics, replyTo: s("replyTo"))
    }
}

struct HGCommentPage { var items: [HGReview]; var total: Int?; var cursor: String; var hasMore: Bool }

struct HGComments: Codable {
    let total: Int?
    var items: [HGReview]
    var episodeLikes: Int? = nil
    var favorites: Int? = nil
    /// App 接口才有：翻页
    var next: Int? = nil
    var hasMore: Bool? = nil
    /// 新接口（登录后，真昵称）的翻页游标
    var cursor: String? = nil
}

struct HGEpisodeStat: Codable, Hashable { let vid: String; let comments: Int?; let likes: Int? }
struct HGSeriesStats: Codable { let follows: Int?; let plays: Int?; let episodes: [HGEpisodeStat] }

struct HGAccountProfile: Codable, Hashable { let id: String; let nickname: String }
struct HGAccountStatus: Codable { let signedIn: Bool; let account: HGAccountProfile? }
struct HGQRLogin: Codable { let loginId: String; let image: String; let expiresIn: Int }
struct HGPhoneStep: Codable { let state: String; var number: String? = nil; var content: String? = nil }
struct HGQRPoll: Codable { let status: String?; let signedIn: Bool?; let error: String? }

struct HGCloudHistoryRow: Codable, Hashable, Identifiable {
    let series_id: String
    let series_title: String
    let cover: String?
    let episode_id: String
    let vid_index: Int
    let currentTime: Double
    let total: Int?
    /// 最后观看时间（毫秒）；旧接口没有
    var updatedAt: Double? = nil
    var id: String { series_id }
    var series: HGSeries { HGSeries(series_id: series_id, series_title: series_title, cover: cover, episode_count: (total ?? 0) > 0 ? total : nil) }
}

struct HGCloudHistory: Codable { let results: [HGCloudHistoryRow]? }

/// 红果首页「推荐」一页：登录了是账号个性化推荐（personal）；next / session 续页
struct HGForYouPage: Codable {
    let results: [HGSeries]
    let next: Int
    let session: String
    let hasMore: Bool
    let personal: Bool?
}

/// 官方榜单目录：分区（全部 / 真人剧 / 漫剧 / AI 剧 / 系列剧）→ 各自的榜
struct HGRankBoard: Codable, Hashable, Identifiable { let id: String; let name: String }
struct HGRankZone: Codable, Hashable, Identifiable { let id: String; let name: String; let boards: [HGRankBoard] }
struct HGRankPage: Codable {
    let results: [HGSeries]
    let next: Int
    let session: String
    let hasMore: Bool
    let zones: [HGRankZone]?
}

/// 找剧筛选：一组（类型 / 排序 / 上新 / 题材 / 人设 / 背景 / 频道）
struct HGFindOption: Codable, Hashable, Identifiable { let id: String; let name: String }
struct HGFindFilter: Codable, Hashable, Identifiable {
    let type: String
    let name: String
    let items: [HGFindOption]
    var id: String { type }
}
struct HGFindPage: Codable {
    let results: [HGSeries]
    let next: Int
    let session: String
    let hasMore: Bool
    let filters: [HGFindFilter]?
}

/// 详情补充：播放 / 在追 / 热度、角标、题材、演员、第几季、完结状态、系列编号
struct HGSeriesInfo: Codable, Hashable {
    let plays: Int?
    let followers: Int?
    let heat: Int?
    let badge: String?
    let tags: [String]?
    let actors: String?
    let season: Int?
    let status: String?
    let album: String?
    /// 真正的剧情简介（片单里的 description 有时是热评）
    var intro: String?
}
/// 系列剧的一季
struct HGSeason: Codable, Hashable, Identifiable {
    let season: Int
    let series_id: String
    let series_title: String
    let cover: String?
    let episode_count: Int?
    var id: String { series_id }
    var series: HGSeries { HGSeries(series_id: series_id, series_title: series_title, cover: cover, episode_count: episode_count) }
}
struct HGSeasons: Codable { let results: [HGSeason]; let album: String? }
/// 剧评（整部剧）
struct HGSeriesReview: Codable, Hashable, Identifiable {
    let id: String
    let author: String
    let avatar: String?
    let content: String
    let created_at: Double?
    let likes: Int?
    let score: Int?
}
struct HGSeriesReviews: Codable { let items: [HGSeriesReview]; let total: Int; let next: Int; let hasMore: Bool }

/// 作者 = 红果资料里的出品方
struct HGAuthor: Codable, Hashable, Identifiable { let id: String; let name: String; var avatar: String? = nil; var followed: Bool? = nil }
/// 演职员；漫剧 / AI 剧里是角色（comic），一样能进主页、能关注
struct HGCastMember: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let avatar: String
    let group: String
    let role: String
    let comic: Bool
    var followed: Bool? = nil
}
struct HGSeriesPeople: Codable { var signedIn: Bool? = nil; var author: HGAuthor? = nil; let cast: [HGCastMember] }
struct HGAuthorProfile: Codable, Hashable {
    let signedIn: Bool
    let name: String
    let avatar: String
    let intro: String
    let fans: Int
    let likes: Int
    /// 有账号但带登录读失败时没有这一项
    var followed: Bool? = nil
}
struct HGAuthorWorks: Codable { let results: [HGSeries]; let cursor: String; let hasMore: Bool }
struct HGFollowResult: Codable { let signedIn: Bool; var followed: Bool? = nil; var confirmed: Bool? = nil }

/// 红果账号资料（「我的」顶部）
struct HGAccountInfo: Codable, Hashable {
    let signedIn: Bool
    var uid: String? = nil
    var name: String? = nil
    var avatar: String? = nil
    var signature: String? = nil
    var vip: Bool? = nil
    var watchMinutes: Int? = nil
    var activeDays: Int? = nil
    var follows: Int? = nil
    var fans: Int? = nil
    var likes: Int? = nil
}
struct HGReservations: Codable { let results: [HGSeries] }

/// 红果 App 云端收藏（追剧书架）
struct HGCloudFavorite: Codable, Hashable {
    let series_id: String
    let series_title: String
    let cover: String?
    let episode_count: Int?
    var series: HGSeries { HGSeries(series_id: series_id, series_title: series_title, cover: cover, episode_count: (episode_count ?? 0) > 0 ? episode_count : nil) }
}
struct HGCloudFavorites: Codable { let results: [HGCloudFavorite]? }

enum HGCategory: String, CaseIterable, Identifiable {
    case hot = "hot-drama", real = "real-drama", comic = "comic-drama", ai = "ai-drama", hotReal = "hot-real-drama"
    case xifan = "xifan", hema = "hema"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hot: return "热播榜"
        case .real: return "真人剧"
        case .comic: return "漫剧"
        case .ai: return "AI 剧"
        case .hotReal: return "真人热播"
        case .xifan: return "西饭"
        case .hema: return "河马"
        }
    }
    /// 只有红果分类页返回题材筛选
    var supportsGenres: Bool { [.real, .comic, .ai].contains(self) }
}

/// Swift 侧对 JS 核心的类型化封装。
enum HGAPI {
    private static var core: HGCore { HGCore.shared }

    static func browse(_ category: HGCategory, page: Int, genre: String = "") async throws -> HGPage {
        try core.decode(HGPage.self, try await core.call("browse", [category.rawValue, page, genre]))
    }

    static func search(_ keyword: String, source: HGSourceKind, page: Int, cursor: HGCursor?) async throws -> HGPage {
        let c = cursor.flatMap { try? String(decoding: JSONEncoder().encode($0), as: UTF8.self) } ?? ""
        return try core.decode(HGPage.self, try await core.call("search", [keyword, page, c, source.rawValue]))
    }

    /// 全集列表、取流先走绿果核心（LVCore），失败再退回 JS 核心
    static func detail(_ seriesID: String) async throws -> HGDetail {
        do { return try await LVCore.shared.detail(seriesID) }
        catch { HGTrace.log("lvcore detail \(seriesID) 失败，退回 JS：\(error.localizedDescription)") }
        return try core.decode(HGDetail.self, try await core.call("episodes", [seriesID]))
    }

    static func source(_ vid: String) async throws -> HGSource {
        #if DEBUG
        let skipLV = ProcessInfo.processInfo.environment["HG_SKIP_LVCORE"] == "1" // 自测 JS 备用核心
        #else
        let skipLV = false
        #endif
        var verifying = false
        if !skipLV {
            do { return try await LVCore.shared.source(vid) }
            catch {
                HGTrace.log("lvcore source \(vid) 失败，退回 JS：\(error.localizedDescription)")
                // 取源接口的「内容审核中」错误码（红果 App 自己的定义）
                verifying = error.localizedDescription.range(of: #"业务错误码 (101137|101002)\b"#, options: .regularExpression) != nil
            }
        }
        do { return try await jsSource(vid) }
        catch {
            // 备用线路也没有：原始错误码用户看不懂，换成能看懂的话
            if verifying, !(error is CancellationError) { throw HGError.message("这一集还在审核中，暂时放不了，过一会儿再点重试") }
            throw error
        }
    }

    /// 只走 JS 核心取源（直连片源）：绿果核心本地流放不出来时换线路用
    static func jsSource(_ vid: String) async throws -> HGSource {
        try core.decode(HGSource.self, try await core.call("source", [vid, "auto"]))
    }

    /// 一个时间窗的弹幕；next = 下一窗的起点（毫秒），nil = 没有了。
    static func danmaku(series: String, vid: String, startMs: Int, durationMs: Int) async throws -> (items: [DYDanmaku], next: Int?) {
        struct R: Codable { let items: [HGDanmakuItem]; let next: Int? }
        let r = try core.decode(R.self, try await core.call("danmaku", [series, vid, startMs, durationMs]))
        let hidden = HGDanmakuHidden.all
        let items = r.items.enumerated().compactMap { i, d -> DYDanmaku? in
            let cid = d.id.flatMap { $0.isEmpty ? nil : $0 }
            if let cid, hidden.contains(cid) { return nil }
            return DYDanmaku(id: "\(vid)-\(i)-\(Int(d.time * 1000))", text: d.text, offset: d.time, cid: cid, uid: d.uid, likes: d.likes ?? 0)
        }
        return (items, r.next)
    }

    static func comments(series: String, vid: String, offset: Int = 0, cursor: String? = nil) async throws -> HGComments {
        try core.decode(HGComments.self, try await core.call("comments", [series, vid, offset, cursor ?? ""]))
    }

    /// 发评论（挂整部剧，带当前集）/ 发弹幕（这一集这个时间点）；要登录
    /// 回 verified：true = 发完回读在红果评论区里找到了；false = 红果收下但没落库（被静默丢弃）；nil = 没法确认
    struct PostResult: Codable { let commentId: String?; let verified: Bool?; let status: Int? }
    static func postComment(series: String, vid: String, text: String) async throws -> PostResult {
        try core.decode(PostResult.self, try await core.call("postComment", [series, vid, text]))
    }
    /// 发弹幕交给绿果核心，跟它发出去的请求保持一致；登录态从钥匙串取，只交给核心
    @discardableResult
    static func postDanmaku(series: String, vid: String, text: String, offsetMs: Int, addOneParent: String? = nil) async throws -> PostResult {
        let login = try danmakuLogin()
        let r = try await LVCore.shared.sendDanmaku(series: series, vid: vid, text: text, offsetMs: offsetMs, cookie: login.cookie, device: login.device, addOneParent: addOneParent)
        return PostResult(commentId: r.id, verified: nil, status: r.status)
    }

    /// 对一条弹幕做操作：like / dislike / addOne / report / reply
    static func danmakuAct(_ kind: String, on: Bool = true, danmaku d: DYDanmaku, series: String, vid: String, extra: [String: Any] = [:]) async throws {
        guard let cid = d.cid else { throw HGError.message("这条弹幕不能操作") }
        let login = try danmakuLogin()
        var params: [String: Any] = ["kind": kind, "on": on, "commentId": cid, "id": series, "vid": vid, "text": d.text]
        params.merge(extra) { $1 }
        try await LVCore.shared.danmakuAct(params, cookie: login.cookie, device: login.device)
    }

    static var hasLogin: Bool { (try? danmakuLogin()) != nil }

    /// 评论都走绿果核心；登录了就带上账号和登录时那台设备
    private static func commentCall(_ action: String, _ base: [String: Any], needsLogin: Bool = true) async throws -> [String: Any] {
        var p = base
        do {
            let login = try danmakuLogin()
            p["cookie"] = login.cookie
            if let d = login.device { p["deviceId"] = d.id; p["installId"] = d.iid; p["cdid"] = d.cdid }
        } catch { if needsLogin { throw error } }
        do {
            let r = try await LVCore.shared.call(action, p) as? [String: Any] ?? [:]
            if needsLogin { HGTrace.log("lvcore \(action) 成功") }
            return r
        } catch {
            HGTrace.log("lvcore \(action) 失败：\(error.localizedDescription)")
            throw error
        }
    }

    private static func commentPage(_ r: [String: Any]) -> HGCommentPage {
        let cursor = r["cursor"] as? String ?? ""
        return HGCommentPage(items: (r["items"] as? [[String: Any]] ?? []).map(HGReview.init(core:)),
                             total: (r["total"] as? NSNumber)?.intValue, cursor: cursor,
                             hasMore: r["has_more"] as? Bool == true && !cursor.isEmpty)
    }

    static func commentList(series: String, vid: String, cursor: String = "") async throws -> HGCommentPage {
        commentPage(try await commentCall("comments", ["id": series, "vid": vid, "cursor": cursor], needsLogin: false))
    }

    static func commentReplies(series: String, vid: String, comment: String, cursor: String = "") async throws -> HGCommentPage {
        commentPage(try await commentCall("comments.replies", ["seriesId": series, "vid": vid, "commentId": comment, "cursor": cursor], needsLogin: false))
    }

    static func likeComment(_ id: String, liked: Bool, isReply: Bool) async throws {
        _ = try await commentCall("comments.like", ["commentId": id, "id": id, "liked": liked, "isReply": isReply])
    }

    /// comment 有值 = 回复这条评论；reply 是楼里被回复的那一条
    static func sendComment(series: String, vid: String, text: String, jpeg: Data?, comment: String? = nil, reply: HGReview? = nil) async throws -> HGReview {
        var p: [String: Any] = ["id": series, "seriesId": series, "vid": vid, "text": text]
        if let jpeg {
            p["images"] = [try await commentCall("comments.upload", ["data": jpeg.base64EncodedString(), "name": "comment.jpg", "mime": "image/jpeg"])]
        }
        guard let comment else { return HGReview(core: try await commentCall("comments.send", p)) }
        p["commentId"] = comment
        if let reply { p["replyId"] = reply.cid ?? ""; p["userId"] = reply.uid ?? "" }
        return HGReview(core: try await commentCall("comments.reply", p))
    }

    private static func danmakuLogin() throws -> (cookie: String, device: (id: String, iid: String, cdid: String)?) {
        guard let raw = HGKeychain.get("hg.account.session"),
              let saved = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let cookie = saved["cookie"] as? String, !cookie.isEmpty else { throw HGError.message("请先登录红果账号") }
        var device: (id: String, iid: String, cdid: String)?
        if let id = saved["deviceId"] as? String, let iid = saved["installId"] as? String, let cdid = saved["cdid"] as? String,
           !id.isEmpty, !iid.isEmpty, !cdid.isEmpty { device = (id, iid, cdid) }
        return (cookie, device)
    }

    static func stats(series: String) async throws -> HGSeriesStats {
        try core.decode(HGSeriesStats.self, try await core.call("stats", [series]))
    }

    static func resolveShare(_ text: String) async throws -> String {
        struct R: Codable { let series_id: String }
        return try core.decode(R.self, try await core.call("resolveShare", [text])).series_id
    }

    static func accountStatus() async throws -> HGAccountStatus {
        let st = try core.decode(HGAccountStatus.self, try await core.call("accountStatus", []))
        // 观看记录 / 收藏 / 点赞按账号分开：状态一出来就切到这个账号那份（没登录 = 游客那份）
        await MainActor.run { HGLibrary.shared.switchAccount(st.signedIn ? st.account?.id : nil) }
        return st
    }
    static func startLogin() async throws -> HGQRLogin { try core.decode(HGQRLogin.self, try await core.call("accountStartLogin", [])) }
    static func pollLogin(_ id: String) async throws -> HGQRPoll { try core.decode(HGQRPoll.self, try await core.call("accountPollLogin", [id])) }
    static func cancelLogin(_ id: String) async { _ = try? await core.call("accountCancelLogin", [id]) }
    /// 手机号登录：发验证码
    static func phoneSend(_ phone: String) async throws { _ = try await core.call("accountPhoneSend", [phone]) }
    /// 手机号登录：验证码登录 / 上行短信验证后确认（state: ok / mfa / pending / cancelled）
    static func phoneLogin(_ code: String) async throws -> HGPhoneStep { try core.decode(HGPhoneStep.self, try await core.call("accountPhoneLogin", [code])) }
    static func phoneVerify() async throws -> HGPhoneStep { try core.decode(HGPhoneStep.self, try await core.call("accountPhoneVerify", [])) }
    static func phoneCancel() async { _ = try? await core.call("accountPhoneCancel", []) }
    static func logout() async throws {
        _ = try await core.call("accountLogout", [])
        await MainActor.run { HGLibrary.shared.switchAccount(nil) }
    }
    static func cloudHistory(refresh: Bool) async throws -> [HGCloudHistoryRow] {
        try core.decode(HGCloudHistory.self, try await core.call("accountHistory", [refresh])).results ?? []
    }
    /// 完整云端观看记录（分页拉完，最新在前）
    static func cloudHistoryAll() async throws -> [HGCloudHistoryRow] {
        try core.decode(HGCloudHistory.self, try await core.call("accountHistoryAll", [])).results ?? []
    }
    /// 收藏写回官方账号；失败只记日志
    static func syncFavorite(_ sid: String, add: Bool) async {
        struct R: Codable { let signedIn: Bool; let confirmed: Bool? }
        do {
            let r = try core.decode(R.self, try await core.call("accountSetFavorite", [sid, add]))
            HGTrace.log("account fav \(add ? "+" : "-") \(sid) signedIn=\(r.signedIn) confirmed=\(r.confirmed ?? false)")
        } catch { HGTrace.log("account fav \(sid) 失败：\(error.localizedDescription)") }
    }
    /// 点赞写回官方账号；失败只记日志
    static func syncLike(_ sid: String, vid: String, like: Bool) async {
        do { _ = try await core.call("accountSetLike", [sid, vid, like]); HGTrace.log("account like \(like ? "+" : "-") \(vid) ok") }
        catch { HGTrace.log("account like \(vid) 失败：\(error.localizedDescription)") }
    }
    /// 观看进度写回官方账号；失败只记日志
    static func syncProgress(_ sid: String, vid: String, index: Int, positionMs: Int) async {
        do { _ = try await core.call("accountReportProgress", [sid, vid, index, positionMs]) }
        catch { HGTrace.log("account progress \(sid) 失败：\(error.localizedDescription)") }
    }
    static func cloudFavorites() async throws -> [HGCloudFavorite] {
        try core.decode(HGCloudFavorites.self, try await core.call("accountFavorites", [])).results ?? []
    }
    static func rank(zone: String, board: String, offset: Int, session: String) async throws -> HGRankPage {
        try core.decode(HGRankPage.self, try await core.call("rank", [zone, board, offset, session]))
    }
    static func find(_ select: [String: String], offset: Int, session: String) async throws -> HGFindPage {
        let json = (try? String(decoding: JSONEncoder().encode(select), as: UTF8.self)) ?? "{}"
        return try core.decode(HGFindPage.self, try await core.call("find", [json, offset, session]))
    }
    /// 红果首页推荐流；登录了带账号 cookie
    static func suggest(_ q: String) async throws -> [String] {
        struct R: Codable { let results: [String] }
        return try core.decode(R.self, try await core.call("suggest", [q])).results
    }
    /// 联想（带类型 / 封面 / 小字）：剧名条有 series_id + 封面；演员条有「参演短剧·68部」
    static func suggestItems(_ q: String) async throws -> [HGSuggestItem] {
        struct R: Codable { let items: [HGSuggestItem]? }
        return try core.decode(R.self, try await core.call("suggest", [q])).items ?? []
    }
    /// 联想里没带封面的剧名：按剧名搜一次取同名那部的编号和封面（没找到返回 nil）
    static func suggestCover(_ title: String) async throws -> HGSeries? {
        struct R: Codable { let series_id: String?; let cover: String?; let episode_count: Int? }
        let r = try core.decode(R.self, try await core.call("suggestCover", [title]))
        guard let id = r.series_id, let c = r.cover, !c.isEmpty else { return nil }
        return HGSeries(series_id: id, series_title: title, cover: c, episode_count: r.episode_count)
    }
    /// 手机扫电视登录码：第 1 步扫码（电视显示「已扫码」），返回要登录的来源和 csrf
    static func tvLoginScan(_ text: String) async throws -> HGTVLoginTicket {
        try core.decode(HGTVLoginTicket.self, try await core.call("tvLoginScan", [text]))
    }
    /// 第 2 步：确认登录
    static func tvLoginConfirm(_ t: HGTVLoginTicket) async throws {
        _ = try await core.call("tvLoginConfirm", [t.token, t.csrf_token ?? "", t.csrf_ts ?? ""])
    }
    static func isLoginQR(_ text: String) async -> Bool {
        struct R: Codable { let ok: Bool }
        return (try? core.decode(R.self, try await core.call("isLoginQR", [text])).ok) ?? false
    }
    static func seriesInfo(_ sid: String) async throws -> HGSeriesInfo { try core.decode(HGSeriesInfo.self, try await core.call("seriesInfo", [sid])) }
    /// 这部剧的作者（出品方）和演职员
    static func seriesPeople(_ sid: String) async throws -> HGSeriesPeople {
        try core.decode(HGSeriesPeople.self, try await core.call("seriesAuthor", [sid]))
    }
    static func authorProfile(_ uid: String) async throws -> HGAuthorProfile { try core.decode(HGAuthorProfile.self, try await core.call("authorProfile", [uid])) }
    static func authorWorks(_ uid: String, cursor: String) async throws -> HGAuthorWorks {
        try core.decode(HGAuthorWorks.self, try await core.call("authorWorks", [uid, cursor]))
    }
    static func followAuthor(_ uid: String, follow: Bool) async throws -> HGFollowResult {
        try core.decode(HGFollowResult.self, try await core.call("authorFollow", [uid, follow]))
    }
    static func seasons(_ sid: String, album: String?) async throws -> HGSeasons {
        try core.decode(HGSeasons.self, try await core.call("seasons", [sid, album ?? ""]))
    }
    static func reviews(_ sid: String, offset: Int) async throws -> HGSeriesReviews {
        try core.decode(HGSeriesReviews.self, try await core.call("reviews", [sid, offset]))
    }
    static func accountInfo() async throws -> HGAccountInfo { try core.decode(HGAccountInfo.self, try await core.call("accountProfile", [])) }
    static func reservations() async throws -> [HGSeries] { try core.decode(HGReservations.self, try await core.call("accountReservations", [])).results }
    /// 登录保活；回 true = 仍登录
    @discardableResult static func keepAlive() async -> Bool {
        struct R: Codable { let signedIn: Bool }
        return (try? core.decode(R.self, try await core.call("accountKeepAlive", [])))?.signedIn ?? false
    }
    /// channel：16 推荐 / 39 真人剧 / 36 漫剧
    static func forYou(offset: Int, session: String, channel: String = "16") async throws -> HGForYouPage {
        try core.decode(HGForYouPage.self, try await core.call("forYou", [offset, session, channel]))
    }
}


/// 搜索联想一条（红果 query_result_v2）
struct HGSuggestItem: Codable, Hashable, Identifiable {
    let text: String
    /// series（带封面的剧）/ title（剧名，没封面）/ actor（演员）/ query（普通搜索词）
    let kind: String
    var series_id: String?
    var cover: String?
    var abstract: String?
    var episodes: Int?
    var id: String { text }
}


/// 扫到的电视登录码（红果网页扫码登录）
struct HGTVLoginTicket: Codable, Identifiable, Equatable {
    let token: String
    let title: String
    var desc: String?
    var csrf_token: String?
    var csrf_ts: String?
    var id: String { token }
}
