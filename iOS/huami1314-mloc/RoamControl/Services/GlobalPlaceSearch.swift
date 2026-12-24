import CoreLocation
import Foundation

/// 通过中转 Worker 调用全球地理编码（OpenStreetMap Nominatim），用于搜索境外地点，也用于境外坐标反查地名。
///
/// 中国大陆的 iPhone，系统 MapKit 的数据源是高德，搜不到境外 POI。这里作为「全球」
/// 模式的补充：app → 你的 Worker → Nominatim。Worker 端负责缓存与限速（见
/// `worker/src/index.js` 的 `/api/search`），避免每个用户直连 Nominatim 撞到它的限流。
enum GlobalPlaceSearch {
    /// 用户在设置里保存的自定义搜索接口地址（UserDefaults key）。
    static let storageKey = "globalSearchEndpoint"

    /// 内置的默认搜索接口。用户没在设置里填自定义地址时用它。
    static let defaultEndpoint = "https://wloc-pages.pages.dev/api/search"

    /// 实际使用的接口：用户在设置里填了就用用户的，否则用内置默认。
    /// 这样内置服务一旦撞到频率上限，用户可以自己部署 Worker 后切过去。
    static var endpoint: String {
        let custom = UserDefaults.standard.string(forKey: storageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? defaultEndpoint : custom
    }

    /// 一个境外搜索结果。坐标是 Nominatim 返回的 WGS-84，未做任何偏移。
    struct Place: Sendable {
        let name: String
        let detail: String
        let coordinate: CLLocationCoordinate2D
    }

    /// `endpoint` 还没替换成真实地址。
    struct ServiceNotConfigured: Error {}

    static func search(_ query: String) async throws -> [Place] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        guard endpoint.hasPrefix("http") else {
            throw ServiceNotConfigured()
        }

        guard var components = URLComponents(string: endpoint) else { return [] }
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }

        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        return decoded.results.compactMap { item in
            guard let lat = item.lat, let lon = item.lon else { return nil }
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return Place(
                name: name.isEmpty ? trimmed : name,
                detail: item.detail,
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)
            )
        }
    }

    /// 反查接口：与搜索用同一个 Worker，只把末段 `/search` 换成 `/reverse`。
    /// 设置里存的一直是搜索地址，这里换一下，不再让用户多填一个地址（与 Scripting 版一致）。
    static var reverseEndpoint: String {
        var base = endpoint
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/search") {
            base.removeLast("/search".count)
        }
        return base + "/reverse"
    }

    /// 境外坐标反查地名。`latitude` / `longitude` 须为 WGS-84。
    /// 查不到返回 nil，调用方退回显示坐标。
    static func reversePlace(latitude: Double, longitude: Double) async throws -> (name: String, detail: String)? {
        guard reverseEndpoint.hasPrefix("http") else {
            throw ServiceNotConfigured()
        }
        guard var components = URLComponents(string: reverseEndpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lon", value: String(longitude)),
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }

        let decoded = try JSONDecoder().decode(ReverseBody.self, from: data)
        let detail = (decoded.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // name 为空时取整串地址的第一段，与 Scripting 版一致。
        let firstPart = detail.split(separator: ",").first.map {
            $0.trimmingCharacters(in: .whitespaces)
        } ?? ""
        let name = (decoded.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = name.isEmpty ? firstPart : name
        guard !resolved.isEmpty else { return nil }
        return (resolved, detail)
    }

    private struct ReverseBody: Decodable {
        let name: String?
        let detail: String?
    }

    private struct ResponseBody: Decodable {
        let results: [Item]
    }

    private struct Item: Decodable {
        let name: String
        let detail: String
        let lat: Double?
        let lon: Double?
    }
}
