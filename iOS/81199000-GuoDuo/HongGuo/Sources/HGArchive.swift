import Foundation

/// 互联网档案馆（archive.org）的影片合集：只列上传者标了公版的，按题材分类，点播 MP4
enum HGArchive {
    private static let chinese = "zh"
    static let kinds: [HGVodSite.Kind] = [
        (chinese, "国产老片"), ("sci-fi", "科幻片"), ("action", "动作片"), ("comedy", "喜剧片"), ("horror", "恐怖片"), ("western", "西部片"),
        ("film noir", "黑色电影"), ("mystery", "悬疑片"), ("drama", "剧情片"), ("war", "战争片"), ("adventure", "冒险片")
    ].map { HGVodSite.Kind(id: $0.0, name: $0.1) }
    private static let size = 40

    /// https://archive.org/details/合集名
    static func collection(_ api: String) -> String? {
        guard let u = URL(string: api), let h = u.host()?.lowercased(), h == "archive.org" || h == "www.archive.org" else { return nil }
        let p = u.path.split(separator: "/")
        guard p.count == 2, p[0] == "details", p[1].range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return nil }
        return String(p[1])
    }

    static func list(_ collection: String, site: String, kind: String?, page: Int, search: String) async throws -> HGVodPage {
        var q = "collection:\(collection) AND mediatype:movies"
        if kind == chinese {
            // 1949 年以前的老片多数没填授权栏，按年份收；之后的只收标了公版的。去掉两部带中文标签的美国片
            q += " AND language:(chi OR zho OR cmn OR Chinese OR Mandarin) AND (year:[1900 TO 1949] OR (licenseurl:*publicdomain* AND year:[1950 TO 1975]))"
            q += " AND NOT identifier:(\"mr-wu_1927\" OR \"son-of-the-gods_1930\")"
        } else { q += " AND licenseurl:*publicdomain*" }
        if let kind, !kind.isEmpty, kind != chinese { q += " AND subject:\"\(kind)\"" }
        if !search.isEmpty {
            let words = search.split { !$0.isLetter && !$0.isNumber }.map { "\"\($0)\"" }
            guard !words.isEmpty else { return HGVodPage() }
            q += " AND title:(\(words.joined(separator: " AND ")))"
        }
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [("q", q), ("rows", "\(size)"), ("page", "\(page)"), ("output", "json"), ("sort[]", "downloads desc"),
                        ("fl[]", "identifier"), ("fl[]", "title"), ("fl[]", "year")].map { URLQueryItem(name: $0.0, value: $0.1) }
        let r = try await HGVodNet.get(c.url!, timeout: 25)
        guard let o = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any], let resp = o["response"] as? [String: Any],
              let docs = resp["docs"] as? [[String: Any]] else { throw HGVodError.notVod }
        var out = HGVodPage()
        out.kinds = kinds; out.page = page
        out.pages = max(1, ((resp["numFound"] as? Int ?? 0) + size - 1) / size)
        out.items = docs.compactMap { d in
            let id = HGVodAPI.str(d["identifier"]), title = name(text(d["title"]))
            guard !id.isEmpty, !title.isEmpty else { return nil }
            var i = HGVodItem(site: site, vod: id, title: title)
            i.cover = URL(string: "https://archive.org/services/img/\(id)")
            i.year = HGVodAPI.str(d["year"])
            return i
        }
        return out
    }

    static func detail(_ item: HGVodItem) async throws -> HGVodItem {
        guard let u = URL(string: "https://archive.org/metadata/\(item.vod)") else { throw HGVodError.address }
        let r = try await HGVodNet.get(u, timeout: 25)
        guard let o = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any], let files = o["files"] as? [[String: Any]] else { throw HGVodError.notVod }
        // 同一部片常有几种清晰度：每种当一条线路，清楚的在前
        var groups: [String: [HGVodEpisode]] = [:]
        for f in files.sorted(by: { HGVodAPI.str($0["name"]).localizedStandardCompare(HGVodAPI.str($1["name"])) == .orderedAscending }) {
            let name = HGVodAPI.str(f["name"]), low = name.lowercased()
            guard low.hasSuffix(".mp4") || low.hasSuffix(".m4v"), HGVodAPI.str(f["private"]) != "true" else { continue }
            let url = URL(string: "https://archive.org/download")!.appending(path: item.vod).appending(path: name)
            let format = HGVodAPI.str(f["format"])
            let line = format.hasPrefix("512Kb") ? "流畅" : format.lowercased().hasPrefix("h.264") ? "清晰" : "原始文件"
            groups[line, default: []].append(HGVodEpisode(name: ((name as NSString).lastPathComponent as NSString).deletingPathExtension, url: url))
        }
        var out = item
        out.lines = ["清晰", "原始文件", "流畅"].compactMap { n in groups[n].map { HGVodLine(name: n, episodes: $0) } }
        guard !out.lines.isEmpty else { throw HGVodError.noFile }
        out.blurb = HGVodAPI.plain(text((o["metadata"] as? [String: Any])?["description"]))
        return out
    }

    /// 「Street Angel (馬路天使)」这种中英混写的，只显示中文名
    private static func name(_ s: String) -> String {
        s.range(of: "\\p{Han}{2,}", options: .regularExpression).map { String(s[$0]) } ?? s
    }
    private static func text(_ v: Any?) -> String { (v as? [Any]).map { $0.map(HGVodAPI.str).joined(separator: "\n") } ?? HGVodAPI.str(v) }
}
