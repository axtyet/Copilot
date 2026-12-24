//
//  ScopedCookieJar.swift
//  mtsk
//
//  Cookie 按书源分区（PR2a）的配套类型：属主绑定的 Cookie 罐、Cookie 地址解析、
//  属主 API 的就绪闸门。CookieManager 本体见 CookieManager.swift。
//

import Foundation

// MARK: - Address resolution

/// `cookie.getCookie(x)` 等 JS 接口的第一个参数，经 `CookieManager.resolveCookieAddress` 解析后的去向。
enum CookieAddress: Equatable, Sendable {
    /// 站点 Cookie：按 URL 的域名 / 路径 / Secure / 过期规则匹配。
    case network(URL)
    /// 本书源自己的不透明命名空间（bookSourceUrl 不是网址，例如「光遇聚合」）。
    case opaque(String)
    /// 既不是站点也不是本源命名空间。
    case rejected
}

extension CookieManager {
    /// 解析 JS 传来的 Cookie 地址，只在属主分区内生效：
    /// 1. 带主机的 URL 原样当站点；
    /// 2. 等于本源 key 的是本源命名空间（优先于下一条，源自己的 key 是个域名时不被改写）；
    /// 3. 不带 scheme 的 DNS 域名（`fanqienovel.com`、`api.example:8443/v1`）补成
    ///    `https://host/`，host-only，与同一批源同时在用的 `https://fanqienovel.com/` 一致；
    /// 4. 其余（中文名、`localhost`、裸 IP）拒绝，行为与规范化之前相同。
    ///
    /// Android 对不以 http(s):// 开头的字符串原样当桶键（`NetworkUtils.getSubDomain`），
    /// 因此 `cookie.removeCookie("fanqienovel.com")` 能清掉站点 Cookie；iOS 以前把它当
    /// 命名空间并拒绝。
    static func resolveCookieAddress(_ raw: String, owner: CookieOwner) -> CookieAddress {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejected }
        if let url = URL(string: trimmed), url.host != nil { return .network(url) }
        let key = owner.partitionKey
        if !key.isEmpty, trimmed == key { return .opaque(key) }
        if let url = bareHostURL(from: trimmed) { return .network(url) }
        return .rejected
    }

    /// 有点号、末段为字母的 DNS 名，可带端口和路径。裸 IP、`localhost` 不算。
    private static let bareHostPattern = try? NSRegularExpression(
        pattern: "^((?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,63})(:[0-9]{1,5})?([/?#].*)?$"
    )

    private static func bareHostURL(from text: String) -> URL? {
        guard let pattern = bareHostPattern else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: whole),
              let hostRange = Range(match.range(at: 1), in: text) else { return nil }
        let host = text[hostRange].lowercased()
        let port = Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? ""
        var rest = Range(match.range(at: 3), in: text).map { String(text[$0]) } ?? ""
        if rest.isEmpty || rest.hasPrefix("?") || rest.hasPrefix("#") { rest = "/" + rest }
        guard let url = URL(string: "https://\(host)\(port)\(rest)"), url.host != nil else { return nil }
        return url
    }
}

// MARK: - Scoped jar

/// 绑定属主的 Cookie 罐：方法名沿用 CookieManager 的旧接口，调用点只需把
/// `cookieManager.` 换成 `cookieManager.jar(forSourceKey:)`。
///
/// 两种模式由 `CookieManager.isolatesByOwner` 决定：
/// - 关着：转发给无 `owner:` 的旧接口，即合并视图、写入落 unscoped、删除波及所有分区，
///   与换成 jar 之前逐条一致；`owner` 被忽略，不带 scheme 的主机名也保持旧含义。
/// - 开着：走 `owner:` 接口，只读写本属主的分区，不带 scheme 的主机名按
///   `CookieManager.resolveCookieAddress` 规范化。
struct ScopedCookieJar: Sendable {
    let manager: CookieManager
    let owner: CookieOwner

    private var isolated: Bool { manager.isolatesByOwner }

    func getCookie(for urlString: String) -> String {
        isolated ? manager.getCookie(for: urlString, owner: owner) : manager.getCookie(for: urlString)
    }

    func getCookies(for urlString: String) -> [[String: String]] {
        isolated ? manager.getCookies(for: urlString, owner: owner) : manager.getCookies(for: urlString)
    }

    @discardableResult
    func setCookie(for urlString: String, cookieString: String) -> Bool {
        isolated
            ? manager.setCookie(for: urlString, cookieString: cookieString, owner: owner)
            : manager.setCookie(for: urlString, cookieString: cookieString)
    }

    /// 一批一次写入、只落盘一次（见 `CookieManager.setCookies`）。
    @discardableResult
    func setCookies(_ entries: [(urlString: String, cookieString: String)]) -> Bool {
        isolated
            ? manager.setCookies(entries, owner: owner)
            : manager.setCookies(entries)
    }

    @discardableResult
    func replaceCookie(for urlString: String, cookieString: String) -> Bool {
        isolated
            ? manager.replaceCookie(for: urlString, cookieString: cookieString, owner: owner)
            : manager.replaceCookie(for: urlString, cookieString: cookieString)
    }

    @discardableResult
    func removeCookie(for urlString: String) -> Bool {
        isolated ? manager.removeCookie(for: urlString, owner: owner) : manager.removeCookie(for: urlString)
    }

    /// 清空本属主的分区（及其不透明命名空间）。旧接口没有「只清一个书源」的对应物，
    /// 所以关着时同样只动本属主的分区；调用点还没有人用它。
    @discardableResult
    func removeAllCookies() -> Bool {
        manager.removeAllCookies(owner: owner)
    }

    func httpCookies(for url: URL) -> [HTTPCookie] {
        isolated ? manager.httpCookies(for: url, owner: owner) : manager.httpCookies(for: url)
    }

    func storeCookies(_ cookies: [HTTPCookie], for url: URL) {
        if isolated {
            manager.storeCookies(cookies, for: url, owner: owner)
        } else {
            manager.storeCookies(cookies, for: url)
        }
    }

    func applyCookies(to request: inout URLRequest, for url: URL) {
        if isolated {
            manager.applyCookies(to: &request, for: url, owner: owner)
        } else {
            manager.applyCookies(to: &request, for: url)
        }
    }

    func extractAndStoreCookies(from response: URLResponse, for url: URL) {
        if isolated {
            manager.extractAndStoreCookies(from: response, for: url, owner: owner)
        } else {
            manager.extractAndStoreCookies(from: response, for: url)
        }
    }
}

extension CookieManager {
    func jar(for owner: CookieOwner) -> ScopedCookieJar {
        ScopedCookieJar(manager: self, owner: owner)
    }

    /// 空白或 nil 的 key 落到 unscoped 分区。
    func jar(forSourceKey sourceKey: String?) -> ScopedCookieJar {
        jar(for: CookieOwner(sourceKey: sourceKey))
    }
}

// MARK: - Readiness gate

/// 一次进行中的归属（迁移）。调用方在迁移任务开始前同步 `beginPendingOwnerAttribution()`，
/// 完成后（成功或失败都要）调用 `finish()`；重复调用无副作用。不会在析构时自动结束，
/// 忘了 `finish()` 的代价是属主 API 各等一次超时。
final class OwnerAttributionPending: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let onFinish: () -> Void

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    func finish() {
        lock.lock()
        let first = !finished
        finished = true
        lock.unlock()
        if first { onFinish() }
    }
}

/// 属主 API 的就绪闸门。JS 桥是同步调用、不能 await，所以用条件变量等迁移完成：
/// - 没有进行中的归属 → 立即放行；
/// - 有 → 最多等 `waitLimit`，超时后放行并在这一轮归属结束前不再等（避免每次调用都卡一个超时）。
///   放行后属主 API 只看自己的分区，不会退回合并视图（fail-closed）。
/// 旧接口（无 `owner:`）不过闸门。
final class OwnerAttributionGate: @unchecked Sendable {
    let waitLimit: TimeInterval
    private let condition = NSCondition()
    private var pending = 0
    private var expired = false

    init(waitLimit: TimeInterval) {
        self.waitLimit = waitLimit
    }

    func begin() -> OwnerAttributionPending {
        condition.lock()
        if pending == 0 { expired = false }
        pending += 1
        condition.unlock()
        return OwnerAttributionPending { [weak self] in self?.finishOne() }
    }

    func waitUntilReady() {
        condition.lock()
        defer { condition.unlock() }
        guard pending > 0, !expired else { return }
        let deadline = Date().addingTimeInterval(waitLimit)
        while pending > 0 && !expired {
            if !condition.wait(until: deadline) {
                expired = true
                condition.broadcast()
                return
            }
        }
    }

    private func finishOne() {
        condition.lock()
        pending = max(pending - 1, 0)
        if pending == 0 { expired = false }
        condition.broadcast()
        condition.unlock()
    }
}
