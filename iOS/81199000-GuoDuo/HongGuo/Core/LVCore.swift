import Foundation
import UIKit

/// 绿果 lvguo-core（Rust 单文件核心）：红果的全集列表、取流、CENC 解密都交给它。
/// 核心内置本地媒体服务（127.0.0.1），`play` 返回的 mediaUrl 已经是解密好的 MP4，支持 Range。
/// lvguo_call 是阻塞调用，统一放到后台队列；核心出错时由调用方退回旧 JS 核心。
final class LVCore: @unchecked Sendable {
    static let shared = LVCore()

    private let queue = DispatchQueue(label: "lv.core", qos: .userInitiated, attributes: .concurrent)
    private let initLock = NSLock()
    private var ready = false
    private(set) var version = ""
    private(set) var mediaBase = ""

    private init() {
        // App 挂起后 iOS 可能回收核心本地媒体服务的监听 socket，回前台体检一次，失效就在原端口重新监听
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.reviveIfNeeded() }
        }
    }

    /// 下载 / 播放前调用：本地媒体服务不通就原端口重新监听（回前台通知可能晚于第一批请求）
    func ensureMediaAlive() { reviveIfNeeded() }

    private func reviveIfNeeded() {
        initLock.lock(); let on = ready; initLock.unlock()
        guard on, !mediaServerAlive() else { return }
        lvguo_media_revive()
        HGTrace.log("lvcore 本地媒体服务失效，已原端口重新监听：\(mediaServerAlive() ? "恢复" : "仍不通")")
    }

    /// 本地媒体服务还能连上就算活着（任意 HTTP 回应都行）
    private func mediaServerAlive() -> Bool {
        guard let url = URL(string: mediaBase + "/__ping") else { return false }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.5)
        req.httpMethod = "HEAD"
        let sem = DispatchSemaphore(value: 0)
        var alive = false
        URLSession.shared.dataTask(with: req) { _, resp, _ in alive = resp is HTTPURLResponse; sem.signal() }.resume()
        if sem.wait(timeout: .now() + 2) == .timedOut { return false }
        return alive
    }


    private func ensureInit() throws {
        initLock.lock(); defer { initLock.unlock() }
        if ready { return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lvguo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 核心只随安装包更新，不从上游作者的服务器拉热更新
        let cfg: [String: Any] = ["dataDir": dir.path, "hostKind": "ios", "updateMode": "disabled"]
        let r = try Self.parse(Self.take(lvguo_init(Self.json(cfg))))
        let data = r as? [String: Any] ?? [:]
        version = data["version"] as? String ?? ""
        mediaBase = data["mediaBaseUrl"] as? String ?? ""
        ready = true
        HGTrace.log("lvcore 就绪 \(version)")
    }

    func call(_ action: String, _ params: [String: Any] = [:]) async throws -> Any {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    try self.ensureInit()
                    let raw = Self.take(lvguo_call(action, Self.json(params)))
                    cont.resume(returning: try Self.parse(raw))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    // MARK: - 业务

    /// 全集列表（官网只给前 3 集时，核心走 App 详情拿全集）
    func detail(_ sid: String) async throws -> HGDetail {
        let r = try await call("detail", ["id": sid]) as? [String: Any]
        guard let d = r?["detail"] as? [String: Any] else { throw HGError.message("剧集详情无效") }
        let eps = (d["episodes"] as? [[String: Any]] ?? []).enumerated().compactMap { i, e -> HGEpisode? in
            guard let vid = Self.str(e["vid"]), !vid.isEmpty else { return nil }
            return HGEpisode(vid: vid, number: (e["index"] as? Int) ?? i + 1, locked: nil)
        }
        guard !eps.isEmpty else { throw HGError.message("分集列表为空") }
        return HGDetail(series_id: Self.str(d["id"]) ?? sid, series_title: Self.str(d["title"]) ?? "未命名短剧",
                        cover: Self.str(d["cover"]), description: Self.str(d["intro"]), episodes: eps)
    }

    /// 同一系列的各季（不是多季剧回空）：number 季号、episodes 集数（0 = 还没上线）、current 是不是传入的这一季
    func seasons(_ sid: String) async throws -> [HGSeason] {
        let r = try await call("seasons", ["id": sid]) as? [String: Any]
        let items = r?["items"] as? [[String: Any]] ?? []
        return items.compactMap { x -> HGSeason? in
            guard let id = Self.str(x["id"]), !id.isEmpty, let n = x["number"] as? Int, n > 0 else { return nil }
            return HGSeason(season: n, series_id: id, series_title: Self.str(x["title"]) ?? "",
                            cover: Self.str(x["cover"]), episode_count: x["episodes"] as? Int)
        }
    }

    /// 取流：每档清晰度一个本地解密流地址（核心按 Range 边下边解）
    func source(_ vid: String) async throws -> HGSource {
        let r = try await call("play", ["vid": vid, "q": "1080p"]) as? [String: Any]
        guard let r, let media = r["mediaUrl"] as? String, var comps = URLComponents(string: media) else {
            throw HGError.message("取流失败")
        }
        let all = r["gears"] as? [[String: Any]] ?? []
        // 核心本地媒体服务不放 ByteVC 系列编码（选档时直接跳过，每一档都回 HTTP 502）。
        // 只剩这类档位时报错，让上层退回 JS 核心再找官网兜底的 H.264 片源
        let gears = all.filter { !Self.isByteVC($0["codec"] as? String ?? "") }
        if !all.isEmpty, gears.isEmpty {
            throw HGError.js("本集只有 ByteVC2 编码，绿果核心无可播档位", code: "UNSUPPORTED_CODEC")
        }
        var variants: [HGVariant] = gears.compactMap { g in
            guard let def = g["definition"] as? String else { return nil }
            comps.queryItems = [URLQueryItem(name: "q", value: def)]
            guard let url = comps.url?.absoluteString else { return nil }
            let codec = (g["codec"] as? String ?? "h265").lowercased()
            return HGVariant(url: url, contentKey: nil, codec: codec == "h265" ? "hevc" : codec, quality: def,
                             userAgent: "", referer: "", width: g["width"] as? Int, height: g["height"] as? Int, bitrate: nil)
        }
        if variants.isEmpty {
            variants = [HGVariant(url: media, contentKey: nil, codec: "hevc", quality: r["definition"] as? String ?? "",
                                  userAgent: "", referer: "", width: r["width"] as? Int, height: r["height"] as? Int, bitrate: nil)]
        }
        return HGSource(vid: vid, variants: variants, width: r["width"] as? Int, height: r["height"] as? Int)
    }

    /// 发弹幕：请求体、请求头、签名都用核心自己那一套。登录态由调用方带进来，核心只拿它发给红果。
    /// device 是登录时那台设备的身份，带了就用它发，跟登录态对得上；没有就用核心自己的设备。
    /// 返回提交那一刻的可见状态（1 所有人可见 / 2 暂时仅自己可见，过后会转公开），没回就是 nil
    func sendDanmaku(series: String, vid: String, text: String, offsetMs: Int, cookie: String,
                     device: (id: String, iid: String, cdid: String)?, addOneParent: String? = nil) async throws -> (id: String, status: Int?) {
        var params: [String: Any] = ["id": series, "vid": vid, "text": text, "offsetMs": offsetMs, "cookie": cookie]
        if let device { params["deviceId"] = device.id; params["installId"] = device.iid; params["cdid"] = device.cdid }
        if let addOneParent { params["addOneParent"] = addOneParent }
        let r = try await call("danmaku.send", params) as? [String: Any]
        let id = Self.str((r?["item"] as? [String: Any])?["id"]) ?? ""
        let status = (r?["status"] as? Int).flatMap { $0 < 0 ? nil : $0 }
        HGTrace.log("lvcore danmaku.send id=\(id) status=\(status.map { String($0) } ?? "-") 登录设备=\(device != nil)")
        return (id, status)
    }

    /// 弹幕菜单上的操作，登录态和设备跟发弹幕同一套
    func danmakuAct(_ base: [String: Any], cookie: String, device: (id: String, iid: String, cdid: String)?) async throws {
        var params = base
        params["cookie"] = cookie
        if let device { params["deviceId"] = device.id; params["installId"] = device.iid; params["cdid"] = device.cdid }
        let r = try await call("danmaku.act", params) as? [String: Any]
        HGTrace.log("lvcore danmaku.act \(base["kind"] ?? "-") on=\(base["on"] ?? "-") code=\(r?["code"] ?? "-")")
    }

    // MARK: - C 桥

    private static func json(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String {
        guard let p else { return "" }
        defer { lvguo_free(p) }
        return String(cString: p)
    }

    private static func parse(_ raw: String) throws -> Any {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            throw HGError.message("核心返回无效数据")
        }
        if obj["ok"] as? Bool == true { return obj["data"] ?? NSNull() }
        throw HGError.js(obj["error"] as? String ?? "核心错误", code: obj["code"] as? String ?? "LVCORE")
    }

    /// 与核心选档规则一致：编码名含 bytevc / bvc / vvc 的档位本地媒体服务不放
    private static func isByteVC(_ codec: String) -> Bool {
        let c = codec.lowercased()
        return c.contains("bytevc") || c.contains("bvc") || c.contains("vvc")
    }

    private static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}
