import CryptoKit
import Foundation

/// 记住「详情展示地址 → 带请求选项的详情请求地址」。
///
/// 聚合源（书山聚合、大灰狼聚合等）的搜索规则把详情地址写成 Legado 的 data 桥：
/// `data:detailsUrl;base64,<payload>,{"type":"susan"}`。选项里的 `type` 让响应按字节返回十六进制串，
/// 详情 `init` 脚本再 `JSON.parse(java.hexDecodeToString(result))`。
///
/// 展示与落库用的地址会去掉选项（bookID 是 `sourceID::detailUrl`）。只剩去掉选项的地址再次请求时
/// `binaryResponseMode` 失效，`hexDecodeToString` 拿到非十六进制文本返回空串，脚本抛
/// `SyntaxError: JSON Parse error: Unexpected EOF`。这里按「书源 + 展示地址」持久化完整请求地址，
/// 从书架、阅读历史等入口再次进入详情或重拉详情时补回。
///
/// 读写都留在 MainActor：与 `BookRuntimeKindStore` 一样，UserDefaults 的同步写入会通知
/// SwiftUI 的 AppStorage 观察者，后台线程持锁写会与主线程互锁。
@MainActor
final class DetailRequestURLStore {
    static let shared = DetailRequestURLStore()

    private let defaults: UserDefaults
    private let storageKey = "mtsk.detailRequestURL.v1"
    private let orderKey = "mtsk.detailRequestURL.v1.order"
    private let limit = 300

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 去掉尾部 `,{...}` 请求选项后的展示地址。
    nonisolated static func displayURL(from rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return LegadoURLOptionSplitter.splitRawURLOptions(trimmed).url
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 只记录带请求选项的地址；没有选项的地址重新请求时行为不变，无需持久化。
    func record(sourceID: String, detailURL: String?, requestURL: String?) {
        let source = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty,
              let key = Self.key(sourceID: source, detailURL: detailURL),
              let request = requestURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !request.isEmpty else { return }
        let (_, options) = LegadoURLOptionSplitter.splitRawURLOptions(request)
        guard options != nil else { return }

        var map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        // 重复搜索结果 / 同一本书再次打开详情时不重写 UserDefaults。
        if map[key] == request { return }
        var order = defaults.stringArray(forKey: orderKey) ?? []
        map[key] = request
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > limit {
            map.removeValue(forKey: order.removeFirst())
        }
        defaults.set(map, forKey: storageKey)
        defaults.set(order, forKey: orderKey)
    }

    /// 取回带请求选项的完整详情请求地址；没有记录时返回 nil。
    func requestURL(sourceID: String, detailURL: String?) -> String? {
        let source = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty,
              let key = Self.key(sourceID: source, detailURL: detailURL) else { return nil }
        let map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        return map[key]
    }

    private nonisolated static func key(sourceID: String, detailURL: String?) -> String? {
        let source = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = displayURL(from: detailURL ?? "")
        guard !source.isEmpty, !link.isEmpty else { return nil }
        // 展示地址可能是几百字节的 data URL：哈希成固定长度键，避免 UserDefaults 里键无限膨胀。
        let digest = SHA256.hash(data: Data(link.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return source + "\u{1f}" + hex
    }
}
