import Foundation

/// 用户自己添加的影视接口（苹果CMS 格式）。果多不自带、不推荐任何接口，列表只存在这台设备上。
struct HGVodSite: Codable, Identifiable, Hashable {
    struct Kind: Codable, Hashable, Identifiable { let id: String; let name: String }
    var id = UUID().uuidString
    var name: String
    var api: String
    var kinds: [Kind]
    /// 添加时试放没通过的原因；nil = 正常
    var problem: String?
    var archive: String? { HGArchive.collection(api) }
    /// 档案馆按热度排，其他接口按更新时间排
    var firstKind: String { archive == nil ? "最新更新" : "最多人看" }
}

struct HGVodEpisode: Hashable { let name: String; let url: URL }
struct HGVodLine: Hashable { let name: String; let episodes: [HGVodEpisode] }

struct HGVodItem: Identifiable, Hashable {
    let site: String
    let vod: String
    let title: String
    var cover: URL?
    var note = ""
    var year = ""
    var area = ""
    var kind = ""
    var blurb = ""
    var lines: [HGVodLine] = []
    /// 带了播放地址，但都是网页或要解析的，系统播放器放不了
    var indirect = false
    var id: String { "vod:\(site):\(vod)" }
    var subtitle: String { [year, area, note].filter { !$0.isEmpty && $0 != "0" }.joined(separator: " · ") }
}

struct HGVodPage {
    var items: [HGVodItem] = []
    var kinds: [HGVodSite.Kind] = []
    var page = 1
    var pages = 1
}

enum HGVodError: LocalizedError {
    case address, http(Int), notVod, empty, indirect, dead, needHTTPS, noFile
    var errorDescription: String? {
        switch self {
        case .address: "地址不对，要以 http:// 或 https:// 开头"
        case .http(let c): "片源返回错误（\(c)）"
        case .notVod: "返回的内容认不出来"
        case .empty: "片源里没有影片"
        case .indirect: "这个源要另外解析才能播，暂不支持"
        case .noFile: "这部片没有能直接播放的文件"
        case .dead: "片单能打开，但影片放不出来"
        case .needHTTPS: "这个地址只有 http，公网片源要用 https"
        }
    }
}

// MARK: - 请求

enum HGVodNet {
    /// 公网 http 会被系统拦：先换成 https 试，局域网地址原样走
    static func get(_ url: URL, timeout: TimeInterval = 15) async throws -> (data: Data, url: URL) {
        do { return try await raw(url, timeout) }
        catch let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection {
            guard let s = secure(url), s != url else { throw HGVodError.needHTTPS }
            do { return try await raw(s, timeout) } catch is CancellationError { throw CancellationError() } catch { throw HGVodError.needHTTPS }
        }
    }
    private static func raw(_ url: URL, _ timeout: TimeInterval) async throws -> (data: Data, url: URL) {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.setValue("okhttp/4.12.0", forHTTPHeaderField: "User-Agent")
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let c = (resp as? HTTPURLResponse)?.statusCode, !(200..<300).contains(c) { throw HGVodError.http(c) }
        return (d, resp.url ?? url)
    }
    static func secure(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http", var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        c.scheme = "https"
        if c.port == 80 { c.port = nil }
        return c.url
    }
    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || !host.contains(".") { return true }
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
    }
    static func text(_ d: Data) -> String? {
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return (String(data: d, encoding: .utf8) ?? String(data: d, encoding: gb))?
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
    }
}

// MARK: - 苹果CMS 接口（JSON / XML 两种返回）

enum HGVodAPI {
    /// 保留用户地址里原有的参数，只换掉我们要用的几个
    static func link(_ api: String, _ q: [String: String]) -> URL? {
        guard var c = URLComponents(string: api) else { return nil }
        var items = (c.queryItems ?? []).filter { !["ac", "t", "pg", "wd", "ids", "h"].contains($0.name) && !$0.name.isEmpty }
        items += q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.queryItems = items
        return c.url
    }

    static func home(_ site: HGVodSite) async throws -> HGVodPage {
        if site.archive != nil { return try await list(site, kind: nil, page: 1) }
        return try await fetch(site, ["ac": "list"])
    }
    static func list(_ site: HGVodSite, kind: String?, page: Int, search: String = "") async throws -> HGVodPage {
        if let c = site.archive { return try await HGArchive.list(c, site: site.id, kind: kind, page: page, search: search) }
        var q = ["ac": "videolist", "pg": "\(page)"]
        if let kind, !kind.isEmpty { q["t"] = kind }
        if !search.isEmpty { q["wd"] = search }
        return try await fetch(site, q)
    }
    static func detail(_ item: HGVodItem, site: HGVodSite) async throws -> HGVodItem {
        if !item.lines.isEmpty { return item }
        if site.archive != nil { return try await HGArchive.detail(item) }
        guard let full = try await fetch(site, ["ac": "videolist", "ids": item.vod]).items.first(where: { $0.vod == item.vod }) else { throw HGVodError.empty }
        if full.lines.isEmpty { throw full.indirect ? HGVodError.indirect : HGVodError.empty }
        return full
    }
    private static func fetch(_ site: HGVodSite, _ q: [String: String]) async throws -> HGVodPage {
        guard let u = link(site.api, q) else { throw HGVodError.address }
        let r = try await HGVodNet.get(u)
        guard let p = parse(r.data, site: site.id, base: r.url) else { throw HGVodError.notVod }
        return p
    }

    static func parse(_ data: Data, site: String, base: URL) -> HGVodPage? {
        guard let t = HGVodNet.text(data) else { return nil }
        if t.hasPrefix("<") { return HGVodXML.parse(t, site: site, base: base) }
        guard t.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else { return nil }
        return parse(o, site: site, base: base)
    }
    static func parse(_ o: [String: Any], site: String, base: URL) -> HGVodPage? {
        guard let list = o["list"] as? [Any] else { return nil }
        let rows = list.compactMap { $0 as? [String: Any] }
        guard o["class"] != nil || o["pagecount"] != nil || rows.contains(where: { $0["vod_id"] != nil }) else { return nil }
        let classes = (o["class"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        // 有子类的大类自己往往是空的，只留子类
        let parents = Set(classes.map { str($0["type_pid"]) }.filter { !$0.isEmpty && $0 != "0" })
        var out = HGVodPage()
        out.kinds = classes.compactMap { c in
            let id = str(c["type_id"]), n = str(c["type_name"])
            return id.isEmpty || n.isEmpty || parents.contains(id) ? nil : HGVodSite.Kind(id: id, name: n)
        }
        out.page = Int(str(o["page"])) ?? 1
        out.pages = Int(str(o["pagecount"])) ?? 1
        out.items = rows.compactMap { v in
            let id = str(v["vod_id"]), name = str(v["vod_name"])
            guard !id.isEmpty, !name.isEmpty else { return nil }
            var i = HGVodItem(site: site, vod: id, title: name)
            i.cover = picture(str(v["vod_pic"]), base)
            i.note = str(v["vod_remarks"]); i.year = str(v["vod_year"]); i.area = str(v["vod_area"]); i.kind = str(v["type_name"])
            i.blurb = plain(str(v["vod_blurb"]).isEmpty ? str(v["vod_content"]) : str(v["vod_blurb"]))
            let url = str(v["vod_play_url"])
            i.lines = lines(from: str(v["vod_play_from"]), url)
            i.indirect = i.lines.isEmpty && !url.isEmpty
            return i
        }
        return out
    }

    /// 线路用 $$$ 分，集用 # 分，集名和地址用 $ 分；只留系统播放器能直接放的地址
    static func lines(from names: String, _ urls: String) -> [HGVodLine] {
        let n = names.components(separatedBy: "$$$")
        return urls.components(separatedBy: "$$$").enumerated().compactMap { i, group in
            line(n.indices.contains(i) ? n[i] : "", group, index: i)
        }
    }
    static func line(_ name: String, _ group: String, index: Int) -> HGVodLine? {
        let eps = group.split(separator: "#").enumerated().compactMap { k, raw -> HGVodEpisode? in
            let p = raw.split(separator: "$", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let a = p.first(where: { $0.lowercased().hasPrefix("http") }), let u = URL(string: a), direct(u) else { return nil }
            let title = p.first.flatMap { $0.isEmpty || $0 == a ? nil : $0 } ?? "第\(k + 1)集"
            return HGVodEpisode(name: title, url: u)
        }
        return eps.isEmpty ? nil : HGVodLine(name: name.isEmpty ? "线路 \(index + 1)" : name, episodes: eps)
    }
    static func direct(_ u: URL) -> Bool {
        let path = u.path.lowercased()
        return [".m3u8", ".mp4", ".m4v", ".mov"].contains { path.hasSuffix($0) }
    }
    static func picture(_ s: String, _ base: URL) -> URL? {
        guard !s.isEmpty, let u = URL(string: s.hasPrefix("//") ? "https:" + s : s, relativeTo: base)?.absoluteURL else { return nil }
        return HGVodNet.isLocal(u.host() ?? "") ? u : HGVodNet.secure(u)
    }
    static func str(_ v: Any?) -> String {
        switch v {
        case let s as String: s.trimmingCharacters(in: .whitespacesAndNewlines)
        case let n as NSNumber: n.stringValue
        default: ""
        }
    }
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 真的取一部、看它的播放地址有没有响应
    static func check(_ site: HGVodSite) async throws {
        let list = try await list(site, kind: nil, page: 1).items
        guard !list.isEmpty else { throw HGVodError.empty }
        var tried = 0
        for item in list.prefix(3) {
            let full: HGVodItem
            do { full = try await detail(item, site: site) } catch HGVodError.indirect { continue } catch HGVodError.noFile { continue }
            for l in full.lines.prefix(2) {
                guard let u = l.episodes.first?.url else { continue }
                tried += 1
                if await playable(u) { return }
            }
        }
        throw tried == 0 ? HGVodError.indirect : HGVodError.dead
    }
    private static func playable(_ u: URL) async -> Bool {
        var target = u
        if u.scheme?.lowercased() == "http", !HGVodNet.isLocal(u.host() ?? "") { target = HGVodNet.secure(u) ?? u }
        var r = URLRequest(url: target, timeoutInterval: 10)
        r.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        guard let (bytes, resp) = try? await URLSession.shared.bytes(for: r) else {
            // 公网 http 的视频系统播放器能放，但这里查不了：不因此判它坏
            return u.scheme?.lowercased() == "http" && target != u
        }
        guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { return false }
        guard u.path.lowercased().hasSuffix(".m3u8") else { bytes.task.cancel(); return true }
        var head = Data()
        do { for try await b in bytes { head.append(b); if head.count >= 512 { break } } } catch {}
        bytes.task.cancel()
        return String(decoding: head, as: UTF8.self).contains("#EXTM3U")
    }
}

/// 老一点的接口返回 XML
private final class HGVodXML: NSObject, XMLParserDelegate {
    static func parse(_ t: String, site: String, base: URL) -> HGVodPage? {
        guard t.contains("<rss"), t.contains("<list") || t.contains("<class") else { return nil }
        let d = HGVodXML(site: site, base: base)
        let p = XMLParser(data: Data(t.replacingOccurrences(of: "encoding=\"gbk\"", with: "encoding=\"utf-8\"", options: .caseInsensitive).utf8))
        p.delegate = d
        guard p.parse() || !d.out.items.isEmpty else { return nil }
        return d.out
    }
    private var out = HGVodPage()
    private let site: String, base: URL
    private var text = "", attrs: [String: String] = [:], fields: [String: String]?
    private var groups: [(String, String)] = []
    init(site: String, base: URL) { self.site = site; self.base = base }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        text = ""; attrs = a
        if e == "list" { out.page = Int(a["page"] ?? "") ?? 1; out.pages = Int(a["pagecount"] ?? "") ?? 1 }
        if e == "video" { fields = [:]; groups = [] }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines); text = ""
        if e == "ty", let id = attrs["id"], !v.isEmpty { out.kinds.append(.init(id: id, name: v)); return }
        if e == "dd" { groups.append((attrs["flag"] ?? "", v)); return }
        guard let f = fields else { return }
        guard e == "video" else { fields?[e] = v; return }
        fields = nil
        guard let id = f["id"], !id.isEmpty, let name = f["name"], !name.isEmpty else { return }
        var i = HGVodItem(site: site, vod: id, title: name)
        i.cover = HGVodAPI.picture(f["pic"] ?? "", base)
        i.note = f["note"] ?? ""; i.year = f["year"] ?? ""; i.area = f["area"] ?? ""; i.kind = f["type"] ?? ""
        i.blurb = HGVodAPI.plain(f["des"] ?? "")
        i.lines = groups.enumerated().compactMap { HGVodAPI.line($1.0, $1.1, index: $0) }
        i.indirect = i.lines.isEmpty && groups.contains { !$0.1.isEmpty }
        out.items.append(i)
    }
}

// MARK: - 贴进来自动认

enum HGSourceFound {
    case live(HGLivePlaylist)
    case vod([HGVodSite], note: String)
    case jellyfin(base: String, name: String)
}

enum HGSourceError: LocalizedError {
    case unknown, onlyApps(Int), noneWork(Int), encrypted
    var errorDescription: String? {
        switch self {
        case .unknown: "认不出这个地址。支持苹果CMS 接口、TVBox 配置、m3u 和 Jellyfin，普通影视网站放不了"
        case .onlyApps(let n): "这是 TVBox 配置，里面 \(n) 个站都要靠安卓插件或脚本，iPhone 用不了"
        case .noneWork(let n): "这是 TVBox 配置，试了里面 \(n) 个能接的站，现在都放不出来"
        case .encrypted: "这个配置加密了，读不出来"
        }
    }
}

enum HGSourceDetector {
    /// 从一段分享文字里挑出地址；没写协议的，局域网补 http，其余补 https
    static func address(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "https?://[^\\s\"'<>，。；、）]+", options: [.regularExpression, .caseInsensitive]) { return URL(string: String(s[r])) }
        guard !s.isEmpty, !s.contains(where: \.isWhitespace), !s.contains("://") else { return nil }
        let host = s.split(whereSeparator: { "/:?".contains($0) }).first.map(String.init) ?? ""
        guard host.contains(".") || host == "localhost" else { return nil }
        return URL(string: (HGVodNet.isLocal(host) ? "http://" : "https://") + s)
    }

    static func detect(_ raw: String, name: String, step: @escaping @MainActor (String) -> Void) async throws -> HGSourceFound {
        guard let url = address(raw) else { throw HGVodError.address }
        let title = name.isEmpty ? (url.host() ?? "片源") : name
        if let c = HGArchive.collection(url.absoluteString) {
            await step("是互联网档案馆，正在试放…")
            return .vod([try await site("https://archive.org/details/\(c)", name: name.isEmpty ? "互联网档案馆" : name)], note: "")
        }
        await step("正在打开地址…")
        var first: Error?
        do {
            let r = try await HGVodNet.get(url, timeout: 20)
            if let hit = try await read(r.data, url: r.url, title: title, depth: 0, step: step) { return hit }
        } catch let e as HGSourceError { throw e } catch let e as HGLiveError { throw e }
        catch is CancellationError { throw CancellationError() } catch { first = error }

        await step("正在试常见接口…")
        // Jellyfin 的首页是网页，要问它的信息接口
        if let j = try? await HGJellyfin.shared.probe(root(url, keepPath: true)) { return .jellyfin(base: j.base, name: j.name) }
        // 贴的是站点首页，或接口少了参数
        for api in [url.absoluteString, root(url, keepPath: false) + "/api.php/provide/vod/"] {
            if let s = try? await site(api, name: title) { return .vod([s], note: "") }
        }
        if let first, !(first is HGVodError) || url.path.contains("api") { throw first }
        throw HGSourceError.unknown
    }

    private static func root(_ u: URL, keepPath: Bool) -> String {
        var c = URLComponents(url: u, resolvingAgainstBaseURL: true)
        c?.query = nil; c?.fragment = nil
        let path = u.path
        c?.path = keepPath ? (path.range(of: "/web").map { String(path[..<$0.lowerBound]) } ?? path) : ""
        return c?.string ?? u.absoluteString
    }

    private static func read(_ data: Data, url: URL, title: String, depth: Int, step: @escaping @MainActor (String) -> Void) async throws -> HGSourceFound? {
        guard let t = HGVodNet.text(data) else { return nil }
        if t.hasPrefix("#EXTM3U") || t.contains("#EXTINF") { return .live(try HGM3U.parse(t, base: url, title: title)) }
        if HGVodAPI.parse(data, site: "", base: url) != nil {
            await step("是影视接口，正在试放…")
            return .vod([try await site(url.absoluteString, name: title)], note: "")
        }
        guard let o = config(t) else {
            if t.count > 200, t.allSatisfy(\.isHexDigit) { throw HGSourceError.encrypted }
            return nil
        }
        // 多仓：里面是好几个配置地址，挨个看，用第一个有能用站点的
        if let repos = (o["urls"] ?? o["storeHouse"]) as? [[String: Any]], depth == 0 {
            var last: Error = HGSourceError.unknown
            for r in repos.prefix(6) {
                let s = HGVodAPI.str(r["url"] ?? r["sourceUrl"])
                guard let u = URL(string: s, relativeTo: url)?.absoluteURL else { continue }
                do {
                    let d = try await HGVodNet.get(u)
                    if let hit = try await read(d.data, url: d.url, title: title, depth: 1, step: step) { return hit }
                } catch is CancellationError { throw CancellationError() } catch { last = error }
            }
            throw last
        }
        guard let sites = o["sites"] as? [[String: Any]] else { return nil }
        return try await tvbox(sites, base: url, step: step)
    }

    /// TVBox 配置：0 / 1 = 苹果CMS，能直接接；3 = 安卓插件或脚本，接不了
    private static func tvbox(_ sites: [[String: Any]], base: URL, step: @escaping @MainActor (String) -> Void) async throws -> HGSourceFound {
        var seen = Set<String>()
        let usable = sites.compactMap { s -> (String, String)? in
            guard ["0", "1"].contains(HGVodAPI.str(s["type"])), let u = URL(string: HGVodAPI.str(s["api"]), relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(u.scheme?.lowercased() ?? ""), seen.insert(u.absoluteString).inserted else { return nil }
            let n = HGVodAPI.str(s["name"])
            return (n.isEmpty ? u.host() ?? "片源" : n, u.absoluteString)
        }
        guard !usable.isEmpty else { throw HGSourceError.onlyApps(sites.count) }
        let batch = Array(usable.prefix(40))
        await step("TVBox 配置里有 \(batch.count) 个站能接，正在逐个试放…")
        var found: [Int: HGVodSite] = [:], done = 0
        await withTaskGroup(of: (Int, HGVodSite?).self) { g in
            var next = 0
            func push() { if next < batch.count { let k = next, b = batch[k]; next += 1; g.addTask { (k, try? await site(b.1, name: b.0)) } } }
            for _ in 0..<6 { push() }
            for await (k, s) in g {
                done += 1
                if let s, s.problem == nil { found[k] = s }
                await step("试放 \(done)/\(batch.count)，能用 \(found.count) 个")
                push()
            }
        }
        try Task.checkCancellation()
        guard !found.isEmpty else { throw HGSourceError.noneWork(batch.count) }
        let ok = found.sorted { $0.key < $1.key }.map(\.value)
        let bad = batch.count - ok.count, apps = sites.count - usable.count
        let note = [bad > 0 ? "\(bad) 个放不出来" : nil, apps > 0 ? "\(apps) 个要靠安卓插件或脚本" : nil].compactMap { $0 }.joined(separator: "，")
        return .vod(ok, note: note.isEmpty ? "" : "另有" + note + "，没有加入")
    }

    /// 认得出片单才返回；片单在但放不出来的带上原因
    static func site(_ api: String, name: String) async throws -> HGVodSite {
        var s = HGVodSite(name: name, api: api, kinds: [])
        let home = try await HGVodAPI.home(s)
        s.kinds = home.kinds
        guard !s.kinds.isEmpty || !home.items.isEmpty else { throw HGVodError.empty }
        do { try await HGVodAPI.check(s) } catch is CancellationError { throw CancellationError() } catch { s.problem = error.localizedDescription }
        return s
    }

    /// 配置常带注释；有的把内容编成 base64 接在图片后面，用 ** 隔开
    static func config(_ t: String) -> [String: Any]? {
        func json(_ s: String) -> [String: Any]? {
            guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
            let body = s[a...b].split(separator: "\n", omittingEmptySubsequences: false)
                .filter { let l = $0.trimmingCharacters(in: .whitespaces); return !l.hasPrefix("//") && !l.hasPrefix("#") }.joined(separator: "\n")
            return try? JSONSerialization.jsonObject(with: Data(body.utf8), options: .json5Allowed) as? [String: Any]
        }
        if !t.hasPrefix("<"), let o = json(t) { return o }
        guard let r = t.range(of: "[A-Za-z0-9]{8}\\*\\*", options: .regularExpression),
              let d = Data(base64Encoded: String(t[r.upperBound...]), options: .ignoreUnknownCharacters), let s = String(data: d, encoding: .utf8) else { return nil }
        return json(s)
    }
}

// MARK: - 保存

@MainActor @Observable final class HGVodStore {
    static let shared = HGVodStore()
    private static let key = "hg.vod.sites.v1", seenKey = "hg.vod.progress.v1"
    struct Seen: Codable { var line: String; var episode: Int; var position: Double; var duration: Double; var at: Date }
    private(set) var sites: [HGVodSite] = []
    private(set) var seen: [String: Seen] = [:]

    private init() {
        let d = UserDefaults.standard
        if let x = d.data(forKey: Self.key), let s = try? JSONDecoder().decode([HGVodSite].self, from: x) {
            // 档案馆的分类是写在 App 里的，更新后跟着换
            sites = s.map { var v = $0; if v.archive != nil { v.kinds = HGArchive.kinds }; return v }
        }
        if let x = d.data(forKey: Self.seenKey), let s = try? JSONDecoder().decode([String: Seen].self, from: x) { seen = s }
    }
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(sites), forKey: Self.key) }

    func site(_ id: String) -> HGVodSite? { sites.first { $0.id == id } }
    /// 同一个接口再加一次 = 更新，编号不变，看过的进度还在
    func add(_ list: [HGVodSite]) {
        for var s in list {
            if let i = sites.firstIndex(where: { $0.api == s.api }) { s.id = sites[i].id; sites[i] = s } else { sites.append(s) }
        }
        save()
    }
    func remove(_ s: HGVodSite) {
        sites.removeAll { $0.id == s.id }
        seen = seen.filter { !$0.key.hasPrefix("vod:\(s.id):") }
        save(); saveSeen()
    }
    func mark(_ item: HGVodItem, line: String, episode: Int, position: Double, duration: Double) {
        guard position.isFinite else { return }
        seen[item.id] = Seen(line: line, episode: episode, position: position, duration: duration.isFinite ? duration : 0, at: .now)
        if seen.count > 300 { for k in seen.sorted(by: { $0.value.at < $1.value.at }).prefix(seen.count - 300).map(\.key) { seen[k] = nil } }
        saveSeen()
    }
    private func saveSeen() { UserDefaults.standard.set(try? JSONEncoder().encode(seen), forKey: Self.seenKey) }
}
