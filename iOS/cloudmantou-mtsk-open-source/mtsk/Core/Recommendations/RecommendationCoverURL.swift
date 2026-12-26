import Foundation

/// 封面地址升级：书源搜索列表里的封面常常是缩略图（`_s` / `_thumb` / `150x200` / `w=120` 等），
/// 推荐页轮播、沉浸背景与刮削补全后的封面需要超清大图，这里把常见缩略图规则改回大图 / 原图。
/// 只做无损的 URL 规则改写，改不动时原样返回，不会拼出无效地址。
enum RecommendationCoverURL {
    static func upscale(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var url = trimmed

        // 1) 查询参数里的宽高改大（w / width / h / height / size 等）。
        if var components = URLComponents(string: url), let items = components.queryItems, !items.isEmpty {
            var changed = false
            components.queryItems = items.map { item in
                let name = item.name.lowercased()
                let sizeKeys: Set<String> = ["w", "width", "h", "height", "size", "sz", "imgsize", "thumb", "thumbnail"]
                guard sizeKeys.contains(name), let value = item.value, let number = Int(value), number < 800 else {
                    return item
                }
                changed = true
                let big = (name == "h" || name == "height") ? 1200 : 800
                return URLQueryItem(name: item.name, value: String(big))
            }
            if changed, let rebuilt = components.url?.absoluteString {
                url = rebuilt
            }
        }

        // 2) 路径里的缩略图标记。
        let rules: [(String, String)] = [
            ("_thumbnail.", "."), ("_thumb.", "."), ("_small.", "."), ("-thumbnail.", "."), ("-thumb.", "."), ("-small.", "."),
            ("_s.", "."), ("_m.", "."),
            ("/thumbnail/", "/"), ("/thumb/", "/"), ("/small/", "/")
        ]
        for (old, new) in rules where url.contains(old) {
            url = url.replacingOccurrences(of: old, with: new)
        }

        // 3) 文件名末尾的 150x200 / 120_160 之类尺寸段。
        if let regex = try? NSRegularExpression(pattern: "[-_]\\d{2,3}x\\d{2,3}(?=\\.[A-Za-z]{2,5}(\\?|$))") {
            let range = NSRange(url.startIndex..., in: url)
            url = regex.stringByReplacingMatches(in: url, range: range, withTemplate: "")
        }
        return url
    }
}
