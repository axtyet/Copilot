import Foundation

/// 用户自己添加的直播源（m3u / m3u8 链接）。果多不自带任何源，列表只存在这台设备上。
struct HGLiveSource: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var url: String
}

struct HGLiveChannel: Identifiable, Hashable {
    let id: Int
    let name: String
    let group: String
    let logo: URL?
    let url: URL
    let userAgent: String?
}

struct HGLivePlaylist {
    var channels: [HGLiveChannel] = []
    /// rtmp / rtsp / udp 之类系统播放器放不了的，跳过并告诉用户有几条
    var skipped = 0
    var groups: [String] = []
}

enum HGLiveError: LocalizedError {
    case badURL, notPlaylist, empty(Int), http(Int), needHTTPS
    var errorDescription: String? {
        switch self {
        case .badURL: "链接不对，要以 http:// 或 https:// 开头"
        case .notPlaylist: "这个链接不是 m3u 直播源"
        case .empty(let n): n > 0 ? "这个源里的 \(n) 个台都是不支持的格式" : "这个源里没有频道"
        case .http(let c): "直播源打不开（\(c)）"
        case .needHTTPS: "公网的直播源列表要用 https 链接"
        }
    }
}

enum HGM3U {
    static func parse(_ text: String, base: URL, title: String) throws -> HGLivePlaylist {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard body.hasPrefix("#EXTM3U") || body.contains("#EXTINF") else { throw HGLiveError.notPlaylist }
        // 贴进来的本身就是一路 HLS 流：当成只有一个台的源
        if body.contains("#EXT-X-STREAM-INF") || body.contains("#EXT-X-TARGETDURATION") {
            return HGLivePlaylist(channels: [HGLiveChannel(id: 0, name: title, group: "", logo: nil, url: base, userAgent: nil)])
        }
        var out = HGLivePlaylist(), seen = Set<String>()
        var name: String?, group = "", logo: URL?, agent: String?
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF") {
                name = displayName(line)
                group = attribute("group-title", line) ?? ""
                logo = attribute("tvg-logo", line).flatMap(URL.init(string:))
                agent = attribute("http-user-agent", line)
            } else if line.hasPrefix("#EXTGRP:") {
                if group.isEmpty { group = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
            } else if line.hasPrefix("#EXTVLCOPT:http-user-agent=") {
                agent = String(line.dropFirst("#EXTVLCOPT:http-user-agent=".count))
            } else if !line.hasPrefix("#"), let n = name {
                defer { name = nil; group = ""; logo = nil; agent = nil }
                let address = line.split(separator: "|", maxSplits: 1).first.map(String.init) ?? line
                guard let u = URL(string: address, relativeTo: base)?.absoluteURL, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { out.skipped += 1; continue }
                // 多分组写法 "A;B"：取第一个
                let g = group.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                out.channels.append(HGLiveChannel(id: out.channels.count, name: n.isEmpty ? "未命名" : n, group: g, logo: logo, url: u, userAgent: agent))
                if !g.isEmpty, seen.insert(g).inserted { out.groups.append(g) }
            }
        }
        guard !out.channels.isEmpty else { throw HGLiveError.empty(out.skipped) }
        return out
    }

    /// 台名在第一个引号外的逗号后面（属性值里也可能有逗号）
    private static func displayName(_ line: String) -> String {
        var quoted = false
        for i in line.indices {
            if line[i] == "\"" { quoted.toggle() }
            else if line[i] == ",", !quoted { return line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) }
        }
        return line.lastIndex(of: ",").map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? ""
    }

    private static func attribute(_ key: String, _ line: String) -> String? {
        guard let a = line.range(of: key + "=\"", options: .caseInsensitive), let b = line[a.upperBound...].firstIndex(of: "\"") else { return nil }
        let v = line[a.upperBound..<b].trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? nil : v
    }
}

@MainActor @Observable final class HGLiveStore {
    static let shared = HGLiveStore()
    private static let key = "hg.live.sources.v1"
    private(set) var sources: [HGLiveSource] = []
    /// 这次打开 App 里试过放不出来的台（按地址记），列表里标灰
    var dead: Set<URL> = []
    @ObservationIgnored private var cache: [String: HGLivePlaylist] = [:]

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let s = try? JSONDecoder().decode([HGLiveSource].self, from: d) { sources = s }
    }
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(sources), forKey: Self.key) }

    /// 先真的拉一遍、认得出频道才存
    func add(name: String, url: String) async throws -> HGLivePlaylist {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: address), let host = u.host(), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { throw HGLiveError.badURL }
        let file = u.deletingPathExtension().lastPathComponent
        let title = name.trimmingCharacters(in: .whitespaces).isEmpty ? (file.isEmpty || file == "/" ? host : file) : name.trimmingCharacters(in: .whitespaces)
        let source = HGLiveSource(name: title, url: address)
        let list = try await Self.fetch(source)
        sources.removeAll { $0.url == address }
        sources.append(source); cache[source.id] = list; save()
        return list
    }

    func remove(_ s: HGLiveSource) { sources.removeAll { $0.id == s.id }; cache[s.id] = nil; save() }

    func playlist(_ s: HGLiveSource, refresh: Bool = false) async throws -> HGLivePlaylist {
        if !refresh, let hit = cache[s.id] { return hit }
        let list = try await Self.fetch(s)
        cache[s.id] = list
        return list
    }

    private nonisolated static func fetch(_ s: HGLiveSource) async throws -> HGLivePlaylist {
        guard let u = URL(string: s.url) else { throw HGLiveError.badURL }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        r.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            if let c = (resp as? HTTPURLResponse)?.statusCode, !(200..<300).contains(c) { throw HGLiveError.http(c) }
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb) else { throw HGLiveError.notPlaylist }
            return try HGM3U.parse(text, base: resp.url ?? u, title: s.name)
        } catch let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection { throw HGLiveError.needHTTPS }
    }
}
