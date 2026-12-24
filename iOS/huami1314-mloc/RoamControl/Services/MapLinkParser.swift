import Foundation

/// 坐标所属的大地基准。决定下发前要不要做换算。
enum CoordinateDatum: String {
    /// 火星坐标。国内地图（苹果、高德）与应用内地图点选都是这个。
    case gcj02
    /// 真实坐标。GPS 设备、境外地图、手动输入的 GPS 读数是这个。
    case wgs84

    init?(parameter: String?) {
        guard let raw = parameter?.lowercased().replacingOccurrences(of: "-", with: "") else {
            return nil
        }
        switch raw {
        case "gcj02", "gcj", "amap", "apple", "mars":
            self = .gcj02
        case "wgs84", "wgs", "gps", "real":
            self = .wgs84
        default:
            return nil
        }
    }
}

/// 从地图分享链接或含链接的整段文本里提取坐标。
///
/// 只处理坐标系明确的来源：苹果地图与高德均为 GCJ-02。谷歌与百度的坐标系
/// 取决于域名（国际版 WGS-84、中国版 GCJ-02、百度另有 BD-09），判错会带来
/// 数百米偏差，因此不在此处猜测。
enum MapLinkParser {
    struct Result {
        let latitude: Double
        let longitude: Double
        let name: String?
        let datum: CoordinateDatum
    }

    /// 短链跳转的最大跟随次数。
    private static let maximumRedirectHops = 4
    private static let requestTimeout: TimeInterval = 8

    private static let urlPattern = try! NSRegularExpression(
        pattern: "https?://[^\\s'\"<>]+",
        options: [.caseInsensitive]
    )
    /// 苹果地图：coordinate= / ll= / sll=纬度,经度
    private static let applePattern = try! NSRegularExpression(
        pattern: "(?:coordinate|ll|sll)=(-?\\d{1,3}\\.\\d+)(?:,|%2C)(-?\\d{1,3}\\.\\d+)",
        options: [.caseInsensitive]
    )
    private static let appleNamePattern = try! NSRegularExpression(
        pattern: "[?&]name=([^&]+)",
        options: [.caseInsensitive]
    )
    /// 高德：?p=POIID,纬度,经度,名称,城市
    private static let amapPattern = try! NSRegularExpression(
        pattern: "[?&]p=[^,&%]*(?:,|%2C)(-?\\d{1,3}\\.\\d+)(?:,|%2C)(-?\\d{1,3}\\.\\d+)"
            + "(?:(?:,|%2C)((?:(?!,|%2C|&).)+))?",
        options: [.caseInsensitive]
    )
    /// 纯文本的「纬度,经度」。要求至少四位小数，避免把版本号之类误判成坐标。
    private static let plainPattern = try! NSRegularExpression(
        pattern: "(-?\\d{1,3}\\.\\d{4,})\\s*(?:,|%2C)\\s*(-?\\d{1,3}\\.\\d{4,})",
        options: []
    )

    /// 先就地解析；含链接但解析不出时，跟随跳转后再试。
    ///
    /// 高德短链（surl.amap.com）必须跟随一次跳转，坐标就在 Location 头的 p= 参数里。
    static func parse(_ text: String) async -> Result? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let extractedURL = firstMatch(of: urlPattern, in: trimmed).flatMap { range in
            String(trimmed[range])
        }
        let candidate = extractedURL ?? trimmed

        if let hit = extractCoordinate(from: candidate) {
            return hit
        }
        guard let start = extractedURL, var current = URL(string: start) else { return nil }

        for _ in 0..<maximumRedirectHops {
            guard let location = await redirectTarget(of: current) else {
                return nil
            }
            if let hit = extractCoordinate(from: location) {
                return hit
            }
            guard let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                return nil
            }
            if let hit = extractCoordinate(from: next.absoluteString) {
                return hit
            }
            current = next
        }
        return nil
    }

    /// 只解析文本，不发起网络请求。
    static func extractCoordinate(from text: String) -> Result? {
        if let groups = captureGroups(of: applePattern, in: text, count: 2),
           let latitude = Double(groups[0]),
           let longitude = Double(groups[1]) {
            let name = captureGroups(of: appleNamePattern, in: text, count: 1)?
                .first
                .flatMap { $0.removingPercentEncoding ?? $0 }
            return validated(latitude, longitude, name: name, datum: .gcj02)
        }

        if let groups = captureGroups(of: amapPattern, in: text, count: 3),
           let latitude = Double(groups[0]),
           let longitude = Double(groups[1]) {
            let raw = groups.count > 2 ? groups[2] : ""
            let name = raw.isEmpty ? nil : (raw.removingPercentEncoding ?? raw)
            return validated(latitude, longitude, name: name, datum: .gcj02)
        }

        if let groups = captureGroups(of: plainPattern, in: text, count: 2),
           let latitude = Double(groups[0]),
           let longitude = Double(groups[1]) {
            // 裸坐标来源不明，按国内地图的惯例当作 GCJ-02。
            return validated(latitude, longitude, name: nil, datum: .gcj02)
        }
        return nil
    }

    // MARK: - 私有

    private static func validated(
        _ latitude: Double,
        _ longitude: Double,
        name: String?,
        datum: CoordinateDatum
    ) -> Result? {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            return nil
        }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(
            latitude: latitude,
            longitude: longitude,
            name: (trimmedName?.isEmpty == false) ? trimmedName : nil,
            datum: datum
        )
    }

    /// 只取一跳的 Location 头，不让系统自动跟随，这样才能读到中间地址里的坐标。
    private static func redirectTarget(of url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = requestTimeout
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        let session = URLSession(
            configuration: configuration,
            delegate: NoRedirectDelegate(),
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if let location = http.value(forHTTPHeaderField: "Location") {
                return location
            }
            // 没有跳转了，从最终地址与响应体里再找一次。
            if let hit = extractCoordinate(from: http.url?.absoluteString ?? "") {
                return "\(hit.latitude),\(hit.longitude)"
            }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private static func firstMatch(
        of pattern: NSRegularExpression,
        in text: String
    ) -> Range<String.Index>? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        return Range(match.range, in: text)
    }

    private static func captureGroups(
        of pattern: NSRegularExpression,
        in text: String,
        count: Int
    ) -> [String]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, options: [], range: range) else {
            return nil
        }

        var groups: [String] = []
        for index in 1...count {
            guard
                index < match.numberOfRanges,
                let groupRange = Range(match.range(at: index), in: text)
            else {
                groups.append("")
                continue
            }
            groups.append(String(text[groupRange]))
        }
        return groups
    }
}

/// 阻止 URLSession 自动跟随跳转，以便逐跳读取 Location 头。
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
