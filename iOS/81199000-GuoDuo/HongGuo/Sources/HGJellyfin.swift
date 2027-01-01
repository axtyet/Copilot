import Foundation
import UIKit

/// 家里 NAS 上的 Jellyfin 影库。地址和登录令牌只存在本机钥匙串，密码不保存。
struct HGJellyfinAccount: Codable, Equatable {
    var base: String
    var server: String
    var userID: String
    var userName: String
    var token: String
}

struct HGJellyfinItem: Decodable, Identifiable, Hashable {
    struct Progress: Decodable, Hashable { var PlaybackPositionTicks: Int64?; var Played: Bool? }
    let Id: String
    let Name: String?
    let `Type`: String?
    let CollectionType: String?
    let ProductionYear: Int?
    let RunTimeTicks: Int64?
    let ImageTags: [String: String]?
    let UserData: Progress?
    let SeriesName: String?
    let ParentIndexNumber: Int?
    let IndexNumber: Int?
    let Overview: String?
    let CommunityRating: Double?
    let PrimaryImageAspectRatio: Double?
    var id: String { Id }
    var title: String { Name ?? "未命名" }
    var isSeries: Bool { `Type` == "Series" }
    var position: Double { Double(UserData?.PlaybackPositionTicks ?? 0) / 1e7 }
    var duration: Double { Double(RunTimeTicks ?? 0) / 1e7 }
    var subtitle: String? {
        if `Type` == "Episode" { return [SeriesName, IndexNumber.map { "第 \($0) 集" }].compactMap { $0 }.joined(separator: " · ") }
        let parts = [ProductionYear.map(String.init), duration >= 60 ? "\(Int(duration / 60)) 分钟" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct HGJellyfinPage: Decodable { let Items: [HGJellyfinItem]; let TotalRecordCount: Int? }

/// 一次播放：地址 + 回报进度要用的几个编号
struct HGJellyfinPlay {
    let url: URL
    let itemID: String
    let sourceID: String
    let session: String
    let direct: Bool
}

enum HGJellyfinError: LocalizedError {
    case address, notJellyfin, denied, expired, http(Int), noSource, needHTTPS, quickOff
    var errorDescription: String? {
        switch self {
        case .address: "地址不对，例如 192.168.1.10:8096"
        case .notJellyfin: "这个地址上没找到 Jellyfin"
        case .denied: "用户名或密码不对"
        case .expired: "登录已失效，请断开后重新连接"
        case .http(let c): "Jellyfin 返回错误（\(c)）"
        case .noSource: "这部片没有能播放的文件"
        case .needHTTPS: "外网地址要用 https"
        case .quickOff: "这台 Jellyfin 没开「快速连接」，请用密码登录"
        }
    }
}

@MainActor @Observable final class HGJellyfin {
    static let shared = HGJellyfin()
    private static let key = "jellyfin.account.v1", deviceKey = "jellyfin.device.v1"
    private(set) var account: HGJellyfinAccount?

    private init() {
        if let s = HGKeychain.get(Self.key) { account = try? JSONDecoder().decode(HGJellyfinAccount.self, from: Data(s.utf8)) }
    }

    // MARK: 连接

    /// 补全协议和默认端口；填了路径（反向代理）就原样保留
    nonisolated static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return nil }
        let bare = !s.contains("://")
        if bare { s = "http://" + s }
        guard var c = URLComponents(string: s), let h = c.host, !h.isEmpty, ["http", "https"].contains(c.scheme ?? "") else { return nil }
        if bare, c.port == nil { c.port = 8096 }
        c.query = nil; c.fragment = nil
        return c.string
    }

    private struct PublicInfo: Decodable { let ServerName: String?; let ProductName: String?; let Id: String? }
    func probe(_ raw: String) async throws -> (base: String, name: String) {
        guard let base = Self.normalize(raw) else { throw HGJellyfinError.address }
        let data = try await send(base, "/System/Info/Public", token: nil)
        guard let i = try? JSONDecoder().decode(PublicInfo.self, from: data), i.Id != nil else { throw HGJellyfinError.notJellyfin }
        return (base, i.ServerName ?? "Jellyfin")
    }

    private struct Auth: Decodable { struct User: Decodable { let Id: String; let Name: String? }; let User: User; let AccessToken: String }
    private func store(_ data: Data, base: String, server: String) throws {
        let a = try JSONDecoder().decode(Auth.self, from: data)
        let acc = HGJellyfinAccount(base: base, server: server, userID: a.User.Id, userName: a.User.Name ?? "", token: a.AccessToken)
        HGKeychain.set(Self.key, String(decoding: try JSONEncoder().encode(acc), as: UTF8.self))
        account = acc
    }

    func signIn(_ raw: String, user: String, password: String) async throws {
        let s = try await probe(raw)
        do {
            try store(try await send(s.base, "/Users/AuthenticateByName", token: nil, body: ["Username": user, "Pw": password]), base: s.base, server: s.name)
        } catch HGJellyfinError.expired { throw HGJellyfinError.denied }
    }

    struct Quick: Decodable { let Secret: String; let Code: String; let Authenticated: Bool? }
    func quickStart(_ raw: String) async throws -> (base: String, name: String, quick: Quick) {
        let s = try await probe(raw)
        guard let d = try? await send(s.base, "/QuickConnect/Initiate", token: nil, body: [:]), let q = try? JSONDecoder().decode(Quick.self, from: d) else { throw HGJellyfinError.quickOff }
        return (s.base, s.name, q)
    }
    /// true = 已在别的设备上批准并登录好
    func quickPoll(_ s: (base: String, name: String, quick: Quick)) async throws -> Bool {
        let d = try await send(s.base, "/QuickConnect/Connect", query: ["secret": s.quick.Secret], token: nil)
        guard (try? JSONDecoder().decode(Quick.self, from: d))?.Authenticated == true else { return false }
        try store(try await send(s.base, "/Users/AuthenticateWithQuickConnect", token: nil, body: ["Secret": s.quick.Secret]), base: s.base, server: s.name)
        return true
    }

    func signOut() {
        if let a = account { Task { _ = try? await send(a.base, "/Sessions/Logout", token: a.token, body: [:]) } }
        HGKeychain.delete(Self.key); account = nil
    }

    // MARK: 影库

    func libraries() async throws -> [HGJellyfinItem] {
        let all: HGJellyfinPage = try await get("/Users/{u}/Views")
        return all.Items.filter { ["movies", "tvshows", "homevideos", "mixed", nil].contains($0.CollectionType) }
    }
    func resume() async throws -> [HGJellyfinItem] {
        let p: HGJellyfinPage = try await get("/Users/{u}/Items/Resume", ["Limit": "12", "MediaTypes": "Video"])
        return p.Items
    }
    func items(in library: String?, search: String = "", byName: Bool = false, start: Int = 0, genre: String = "") async throws -> HGJellyfinPage {
        var q = ["Recursive": "true", "IncludeItemTypes": "Movie,Series,Video", "StartIndex": "\(start)", "Limit": "60",
                 "SortBy": byName ? "SortName" : "DateCreated,SortName", "SortOrder": byName ? "Ascending" : "Descending"]
        if let library { q["ParentId"] = library }
        if !search.isEmpty { q["SearchTerm"] = search }
        if !genre.isEmpty { q["Genres"] = genre }
        q["Fields"] = "Overview,PrimaryImageAspectRatio"
        return try await get("/Users/{u}/Items", q)
    }
    func genres(in library: String) async throws -> [String] {
        let p: HGJellyfinPage = try await get("/Genres", ["userId": account?.userID ?? "", "ParentId": library, "SortBy": "SortName"])
        return p.Items.compactMap(\.Name)
    }
    func episodes(_ series: String) async throws -> [HGJellyfinItem] {
        let p: HGJellyfinPage = try await get("/Shows/\(series)/Episodes", ["userId": account?.userID ?? ""])
        return p.Items
    }
    /// 片塔用的小图；不是 NAS 封面就原样返回
    static func small(_ u: URL) -> URL {
        URL(string: u.absoluteString.replacingOccurrences(of: "fillWidth=1000&fillHeight=1500", with: "fillWidth=480&fillHeight=720")) ?? u
    }
    /// 封面接口不用登录，地址里不带令牌
    func poster(_ i: HGJellyfinItem) -> URL? {
        guard let a = account, let tag = i.ImageTags?["Primary"] else { return nil }
        return URL(string: "\(a.base)/Items/\(i.Id)/Images/Primary?fillWidth=1000&fillHeight=1500&quality=90&tag=\(tag)")
    }

    // MARK: 播放

    private struct Info: Decodable {
        struct Stream: Decodable { let `Type`: String?; let Codec: String?; let IsTextSubtitleStream: Bool? }
        struct Source: Decodable { let Id: String; let SupportsDirectPlay: Bool?; let TranscodingUrl: String?; let MediaStreams: [Stream]? }
        let MediaSources: [Source]
        let PlaySessionId: String?
    }

    /// 系统播放器能直接放的给原文件；MKV、特殊音轨让 Jellyfin 换封装（画面尽量不重压，NAS 不吃力）。
    /// 带文字字幕的也走 HLS，字幕才会出现在系统播放器的字幕菜单里。
    func play(_ item: HGJellyfinItem, forceConvert: Bool = false) async throws -> HGJellyfinPlay {
        guard let a = account else { throw HGJellyfinError.expired }
        var info = try await playbackInfo(item.Id, a, direct: !forceConvert, safe: forceConvert)
        guard var s = info.MediaSources.first else { throw HGJellyfinError.noSource }
        // 只对 H.264：HEVC 只能用 mp4 分片，那样外挂字幕出不来，不如直接放原文件
        if !forceConvert, s.SupportsDirectPlay == true, s.MediaStreams?.contains(where: { $0.IsTextSubtitleStream == true }) == true,
           s.MediaStreams?.first(where: { $0.`Type` == "Video" })?.Codec == "h264",
           let again = try? await playbackInfo(item.Id, a, direct: false), let t = again.MediaSources.first, t.TranscodingUrl != nil {
            info = again; s = t
            return try hls(s, info, item, a)
        }
        if !forceConvert, s.SupportsDirectPlay == true {
            guard let u = URL(string: "\(a.base)/Videos/\(item.Id)/stream?static=true&mediaSourceId=\(s.Id)&ApiKey=\(a.token)") else { throw HGJellyfinError.noSource }
            return HGJellyfinPlay(url: u, itemID: item.Id, sourceID: s.Id, session: info.PlaySessionId ?? "", direct: true)
        }
        return try hls(s, info, item, a)
    }
    private func hls(_ s: Info.Source, _ info: Info, _ item: HGJellyfinItem, _ a: HGJellyfinAccount) throws -> HGJellyfinPlay {
        guard let t = s.TranscodingUrl, // 服务端不会自己带上这个参数，少了它字幕不进播放列表
              let u = URL(string: a.base + t + (t.contains("SubtitleMethod=") ? "" : "&SubtitleMethod=Hls")) else { throw HGJellyfinError.noSource }
        return HGJellyfinPlay(url: u, itemID: item.Id, sourceID: s.Id, session: info.PlaySessionId ?? "", direct: false)
    }
    /// safe：原来的画面编码放不了时，整个重转成 H.264（NAS 会比较吃力，所以只在放失败后用）
    private func playbackInfo(_ id: String, _ a: HGJellyfinAccount, direct: Bool, safe: Bool = false) async throws -> Info {
        // H.264 用 ts 分片：Jellyfin 的字幕时间是按 ts 写的，配 mp4 分片时系统播放器一条都不显示（实测）。HEVC 苹果只认 mp4 分片。
        func hls(_ container: String, _ codec: String) -> [String: Any] {
            ["Type": "Video", "Context": "Streaming", "Protocol": "hls", "Container": container, "VideoCodec": codec,
             "AudioCodec": "aac,ac3,eac3", "MaxAudioChannels": "6", "MinSegments": 1, "BreakOnNonKeyFrames": true, "EnableSubtitlesInManifest": true]
        }
        let profile: [String: Any] = [
            "MaxStreamingBitrate": 200_000_000, "MaxStaticBitrate": 200_000_000,
            "DirectPlayProfiles": [["Type": "Video", "Container": "mp4,m4v,mov", "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3,mp3,alac"]],
            "TranscodingProfiles": safe ? [hls("ts", "h264")] : [hls("ts", "h264"), hls("mp4", "hevc")],
            "SubtitleProfiles": [["Format": "vtt", "Method": "Hls"]],
        ]
        let d = try await send(a.base, "/Items/\(id)/PlaybackInfo", query: ["userId": a.userID], token: a.token,
                               body: ["DeviceProfile": profile, "MaxStreamingBitrate": 200_000_000, "EnableDirectPlay": direct, "EnableDirectStream": direct,
                                      "EnableTranscoding": true, "AllowVideoStreamCopy": !safe, "AllowAudioStreamCopy": true, "AutoOpenLiveStream": false])
        return try JSONDecoder().decode(Info.self, from: d)
    }

    enum Report: String { case start = "", progress = "/Progress", stop = "/Stopped" }
    func report(_ r: Report, _ p: HGJellyfinPlay, seconds: Double, paused: Bool) {
        guard let a = account, seconds.isFinite else { return }
        let body: [String: Any] = ["ItemId": p.itemID, "MediaSourceId": p.sourceID, "PlaySessionId": p.session, "PositionTicks": Int64(max(0, seconds) * 1e7),
                                   "IsPaused": paused, "CanSeek": true, "PlayMethod": p.direct ? "DirectPlay" : "Transcode"]
        Task { _ = try? await send(a.base, "/Sessions/Playing" + r.rawValue, token: a.token, body: body) }
    }

    // MARK: 请求

    private func get<T: Decodable>(_ path: String, _ q: [String: String] = [:]) async throws -> T {
        guard let a = account else { throw HGJellyfinError.expired }
        return try JSONDecoder().decode(T.self, from: try await send(a.base, path.replacingOccurrences(of: "{u}", with: a.userID), query: q, token: a.token))
    }

    private var deviceID: String {
        if let s = HGKeychain.get(Self.deviceKey) { return s }
        let s = UUID().uuidString; HGKeychain.set(Self.deviceKey, s); return s
    }

    private func send(_ base: String, _ path: String, query: [String: String] = [:], token: String?, body: [String: Any]? = nil) async throws -> Data {
        guard var c = URLComponents(string: base + path) else { throw HGJellyfinError.address }
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let u = c.url else { throw HGJellyfinError.address }
        var r = URLRequest(url: u, timeoutInterval: 20)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        var auth = "MediaBrowser Client=\"GuoDuo\", Device=\"\(device)\", DeviceId=\"\(deviceID)\", Version=\"\(HGUpdateChecker.currentVersion)\""
        if let token { auth += ", Token=\"\(token)\"" }
        r.setValue(auth, forHTTPHeaderField: "Authorization")
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 { throw HGJellyfinError.expired }
            guard (200..<300).contains(code) else { throw path.hasPrefix("/System") ? HGJellyfinError.notJellyfin : HGJellyfinError.http(code) }
            return d
        } catch let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection { throw HGJellyfinError.needHTTPS }
    }
}
