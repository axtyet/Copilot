import SwiftUI

/// 评论 / 个人简介里的 @用户：接口 text_extra / signature_extra 给出的位置和用户标识。
struct DYMention: Decodable, Equatable, Hashable {
    let start: Int
    let end: Int
    var sec: String? = nil
    var uid: String? = nil
}

enum DYMentionLink {
    struct Hit: Equatable {
        let range: Range<String.Index>
        let mention: DYMention
    }

    /// 接口的下标口径不统一（UTF-16 / 字符），逐个口径试，落点必须是「@」才算数，对不上的丢掉。
    static func hits(in text: String, mentions: [DYMention]?) -> [Hit] {
        guard let mentions, !mentions.isEmpty, !text.isEmpty else { return [] }
        var out: [Hit] = []
        for m in mentions where m.start >= 0 && m.end > m.start {
            guard (m.sec ?? "").isEmpty == false,
                  var r = range(in: text, start: m.start, end: m.end) else { continue }
            while r.upperBound > r.lowerBound, text[text.index(before: r.upperBound)].isWhitespace {
                r = r.lowerBound..<text.index(before: r.upperBound)
            }
            guard text.distance(from: r.lowerBound, to: r.upperBound) > 1,
                  !out.contains(where: { $0.range.overlaps(r) }) else { continue }
            out.append(Hit(range: r, mention: m))
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func isAt(_ text: String, _ r: Range<String.Index>) -> Bool {
        guard let c = text[r].first else { return false }
        return c == "@" || c == "＠"
    }

    private static func range(in text: String, start: Int, end: Int) -> Range<String.Index>? {
        let u16 = text.utf16
        if end <= u16.count,
           let lo = u16.index(u16.startIndex, offsetBy: start, limitedBy: u16.endIndex),
           let hi = u16.index(u16.startIndex, offsetBy: end, limitedBy: u16.endIndex),
           lo.samePosition(in: text) != nil, hi.samePosition(in: text) != nil,
           isAt(text, lo..<hi) { return lo..<hi }
        let chars = text.count
        if end <= chars {
            let lo = text.index(text.startIndex, offsetBy: start), hi = text.index(text.startIndex, offsetBy: end)
            if isAt(text, lo..<hi) { return lo..<hi }
        }
        let scalars = text.unicodeScalars
        if end <= scalars.count {
            let lo = scalars.index(scalars.startIndex, offsetBy: start), hi = scalars.index(scalars.startIndex, offsetBy: end)
            if isAt(text, lo..<hi) { return lo..<hi }
        }
        return nil
    }

    // MARK: 链接编码（SwiftUI Text 的 link 只认 URL）

    static func url(for hit: Hit, in text: String) -> URL? {
        var c = URLComponents()
        c.scheme = "douduo"
        c.host = "mention"
        let name = String(text[hit.range].dropFirst())
        c.queryItems = [URLQueryItem(name: "sec", value: hit.mention.sec ?? ""),
                        URLQueryItem(name: "uid", value: hit.mention.uid ?? ""),
                        URLQueryItem(name: "name", value: name)]
        return c.url
    }

    static func attributed(_ text: String, hits: [Hit]) -> AttributedString {
        var out = AttributedString(text)
        for h in hits {
            guard let r = Range(NSRange(h.range, in: text), in: out) else { continue }
            out[r].link = url(for: h, in: text)
            out[r].font = .footnote.weight(.semibold)
        }
        return out
    }

    static func parse(_ url: URL) -> (name: String, sec: String?, uid: String?)? {
        guard url.scheme == "douduo", url.host == "mention",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func v(_ k: String) -> String? { items.first(where: { $0.name == k })?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard v("sec") != nil else { return nil }
        return (v("name") ?? "", v("sec"), v("uid"))
    }
}
