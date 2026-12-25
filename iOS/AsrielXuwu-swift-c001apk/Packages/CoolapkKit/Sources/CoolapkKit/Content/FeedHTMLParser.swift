import Foundation

public enum FeedLink: Hashable, Sendable {
    case topic(String)
    case user(String)
    case feed(String)
    case product(String)
    case app(String)
    case collection(String)
    case album(String)
    case dyh(String)
    case question(String)
    case vote(String)
    case event(String)
    case page(String)
    case web(URL)

    public static func resolve(_ raw: String) -> FeedLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("coolapk-internal://route?target="),
           let comp = URLComponents(string: trimmed),
           let target = comp.queryItems?.first(where: { $0.name == "target" })?.value,
           !target.isEmpty {
            return resolve(target)
        }

        var normalized = FeedItem.unwrapCoolapkRedirectURL(trimmed)
        let lowerNorm = normalized.lowercased()
        for schemePrefix in ["coolmarket://", "coolapk://", "c001apk://"] {
            if lowerNorm.hasPrefix(schemePrefix) {
                normalized = String(normalized.dropFirst(schemePrefix.count))
                break
            }
        }
        while normalized.hasPrefix("/") && !normalized.hasPrefix("/#/") && normalized.dropFirst().hasPrefix("/") {
            normalized.removeFirst()
        }
        if normalized.hasPrefix("/#/") {
            normalized.removeFirst()
        }
        // Strip leading coolapk host if present after scheme removal (e.g. coolmarket://www.coolapk.com/feed/123)
        for hostPrefix in ["www.coolapk.com", "m.coolapk.com", "coolapk.com", "www.coolapk1s.com", "coolapk1s.com"] {
            if normalized.lowercased().hasPrefix(hostPrefix) {
                normalized = String(normalized.dropFirst(hostPrefix.count))
                if normalized.isEmpty { normalized = "/" }
                break
            }
        }
        if !normalized.hasPrefix("/"),
           !normalized.hasPrefix("#"),
           !normalized.hasPrefix("http://"),
           !normalized.hasPrefix("https://"),
           !normalized.contains("://"),
           (normalized.contains("/") || normalized.contains("?") || normalized.hasPrefix("page?")) {
            normalized = "/" + normalized
        }
        let parsedURL = URL(string: normalized)
            ?? normalized.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:))
        if let url = parsedURL, let host = url.host?.lowercased() {
            if host.contains("coolapk.com") || host.contains("coolapk1s.com") {
                if (url.path.isEmpty || url.path == "/"), let frag = url.fragment, !frag.isEmpty {
                    normalized = "#\(frag)"
                } else {
                    normalized = url.path + (url.query.map { "?\($0)" } ?? "")
                }
            } else if url.scheme == "http" || url.scheme == "https" {
                return .web(url)
            }
        }

        // Inspect entity routes whether prefixed with `/`, `/v6/`, `/mp/`, or `#/`
        var inspectPath = normalized
        if inspectPath.hasPrefix("#/") {
            inspectPath = String(inspectPath.dropFirst(1))
        }
        if inspectPath.lowercased().hasPrefix("/v6/") {
            inspectPath = "/" + String(inspectPath.dropFirst("/v6/".count))
        }
        if inspectPath.lowercased().hasPrefix("/mp/") {
            inspectPath = "/" + String(inspectPath.dropFirst("/mp/".count))
        }

        let queryDict = parseQueryParameters(from: inspectPath)
        let pathOnly = inspectPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? inspectPath
        let lowerPath = pathOnly.lowercased()

        // Unwrap `/page?url=...` or `/page/dataList?url=...` when the inner target is a direct entity detail link
        if lowerPath == "/page" || lowerPath == "/page/datalist" || inspectPath.hasPrefix("page?"),
           let innerURL = queryDict["url"],
           !innerURL.isEmpty,
           !innerURL.uppercased().hasPrefix("V"),
           let innerResolved = resolve(innerURL) {
            if case .page = innerResolved {
                // Keep outer `/page?url=...` so title/extra query params are preserved
            } else {
                return innerResolved
            }
        }

        // 1. Topic detail links
        if let tag = extractLeadingSegment(from: pathOnly, prefix: "/t/") {
            return .topic(tag.removingPercentEncoding ?? tag)
        }
        if lowerPath == "/topic/tagdetail" || lowerPath == "/topic/newtagdetail",
           let tag = queryDict["tag"], !tag.isEmpty {
            return .topic(tag)
        }

        // 2. User space / profile links (`/u/<uid>`, `/user/<numeric_uid>`, `/user/space?uid=`, `/user/profile?uid=`, `/u?uid=`)
        // Note: In Coolapk (`TG-Twilight/c001apk` Constants.PREFIX_USER = '/u/', Constants.PREFIX_USER_LIST = '/user/'),
        // `/user/<endpoint>` paths such as `/user/dyhFollowList`, `/user/apkFollowList`, `/user/followTagList`, etc.
        // are list endpoints (not usernames!) and must route to `.page(...)`.
        let reservedUserPaths: Set<String> = [
            "user", "space", "profile", "home", "index", "login",
            "feedlist", "followlist", "fanslist", "likelist", "replylist",
            "replytomelist", "recenthistorylist", "hithistorylist",
            "dyhsubscribe", "dyhfollowlist", "apkfollowlist", "userfollowlist",
            "followtaglist", "collectionlist", "search"
        ]
        if lowerPath == "/user/space" || lowerPath == "/user/profile" || lowerPath == "/u",
           let uid = queryDict["uid"] ?? queryDict["id"],
           !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .user(uid.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let rawUser = extractLeadingSegment(from: pathOnly, prefix: "/u/") {
            let decodedUser = (rawUser.removingPercentEncoding ?? rawUser).trimmingCharacters(in: .whitespacesAndNewlines)
            if !decodedUser.isEmpty,
               !reservedUserPaths.contains(decodedUser.lowercased()),
               !decodedUser.lowercased().hasSuffix("list") {
                return .user(decodedUser)
            }
        }
        if let rawUser = extractLeadingSegment(from: pathOnly, prefix: "/user/") {
            let decodedUser = (rawUser.removingPercentEncoding ?? rawUser).trimmingCharacters(in: .whitespacesAndNewlines)
            if isNumericID(decodedUser) {
                return .user(decodedUser)
            }
        }

        // 3. Feed / Reply / Article / Picture / Answer detail links
        if ["/feed", "/feed/detail", "/feed/replydetail", "/feed/replylist", "/picture", "/dyharticle", "/answer"].contains(lowerPath) {
            let targetID = [queryDict["fid"], queryDict["feed_id"], queryDict["feedId"], queryDict["id"]]
                .compactMap { $0 }
                .first { isNumericID($0) && $0 != "0" }
            if let targetID {
                return .feed(targetID)
            }
        }
        for feedPrefix in ["/feed/", "/picture/", "/dyharticle/", "/answer/"] {
            if let fid = extractLeadingSegmentCaseInsensitive(from: pathOnly, prefix: feedPrefix), isNumericID(fid) {
                return .feed(fid)
            }
        }

        // 4. Product, App, Collection, Dyh, Event, Question, Vote links
        if lowerPath == "/product/detail", let pid = queryDict["id"], isNumericID(pid) {
            return .product(pid)
        }
        if let pid = extractLeadingSegment(from: pathOnly, prefix: "/product/"), isNumericID(pid) {
            return .product(pid)
        }
        let appQueryTarget = ["id", "apkId", "apk_id", "aid", "apkname", "apkName", "packageName", "package_name"]
            .compactMap { key in
                queryDict.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0 != "0" }
        if ["/apk", "/game", "/apk/detail", "/game/detail", "/apk/commentlist", "/apk/rating", "/feed/apkcommentlist"].contains(lowerPath),
           let aid = appQueryTarget {
            return .app(aid)
        }
        if let appID = extractLeadingSegment(from: pathOnly, prefix: "/apk/") ?? extractLeadingSegment(from: pathOnly, prefix: "/game/") {
            let lowerApp = appID.lowercased()
            if !["index", "list", "ranklist", "categorylist", "detail", "userfollowlist", "followlist", "commentlist"].contains(lowerApp),
               !lowerApp.hasSuffix("list") {
                return .app(appID)
            }
        }
        if lowerPath == "/collection/detail", let cid = queryDict["id"], isNumericID(cid) {
            return .collection(cid)
        }
        if let cid = extractLeadingSegment(from: pathOnly, prefix: "/collection/"), isNumericID(cid) {
            return .collection(cid)
        }
        if lowerPath == "/album/detail", let aid = queryDict["id"], isNumericID(aid) {
            return .album(aid)
        }
        if let aid = extractLeadingSegment(from: pathOnly, prefix: "/album/"), isNumericID(aid) {
            return .album(aid)
        }
        if lowerPath == "/dyh/detail",
           let did = queryDict["dyhId"] ?? queryDict["id"], isNumericID(did) {
            return .dyh(did)
        }
        if let did = extractLeadingSegment(from: pathOnly, prefix: "/dyh/"), isNumericID(did) {
            return .dyh(did)
        }
        if lowerPath == "/event/detail", let eid = queryDict["id"], isNumericID(eid) {
            return .event(eid)
        }
        if let eid = extractLeadingSegment(from: pathOnly, prefix: "/event/"), isNumericID(eid) {
            return .event(eid)
        }
        if let qid = extractLeadingSegment(from: pathOnly, prefix: "/question/"), isNumericID(qid) {
            return .question(qid)
        }
        if let vid = extractLeadingSegment(from: pathOnly, prefix: "/vote/"), isNumericID(vid) {
            return .vote(vid)
        }

        if let url = parsedURL {
            let scheme = (url.scheme ?? "").lowercased()
            if ["http", "https", "fleamarket", "tbopen", "taobao", "alipays"].contains(scheme) {
                return .web(url)
            }
        }
        if !normalized.isEmpty && !normalized.contains("://") {
            return .page(normalized)
        }
        return nil
    }

    private static func parseQueryParameters(from path: String) -> [String: String] {
        guard let qIndex = path.firstIndex(of: "?") else { return [:] }
        let queryString = String(path[path.index(after: qIndex)...])
        var dict: [String: String] = [:]
        for pair in queryString.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawKey = kv.first, !rawKey.isEmpty else { continue }
            let key = String(rawKey).removingPercentEncoding ?? String(rawKey)
            let rawVal = kv.count > 1 ? String(kv[1]) : ""
            let val = rawVal.removingPercentEncoding ?? rawVal
            if !val.isEmpty {
                dict[key] = val
            }
        }
        return dict
    }

    private static func extractLeadingSegmentCaseInsensitive(from path: String, prefix: String) -> String? {
        guard let range = path.range(of: prefix, options: [.anchored, .caseInsensitive]) else { return nil }
        var value = String(path[range.upperBound...])
        if let queryIndex = value.firstIndex(of: "?") { value = String(value[..<queryIndex]) }
        if let slashIndex = value.firstIndex(of: "/") { value = String(value[..<slashIndex]) }
        return value.isEmpty ? nil : value
    }

    private static func extractLeadingSegment(from path: String, prefix: String) -> String? {
        guard path.hasPrefix(prefix) else { return nil }
        var value = String(path.dropFirst(prefix.count))
        if let queryIndex = value.firstIndex(of: "?") { value = String(value[..<queryIndex]) }
        if let slashIndex = value.firstIndex(of: "/") { value = String(value[..<slashIndex]) }
        return value.isEmpty ? nil : value
    }

    public static func inferredPageTitle(from link: String) -> String? {
        var clean = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("#") { clean = String(clean.dropFirst()) }
        if !clean.hasPrefix("/") { clean = "/" + clean }
        guard let comps = URLComponents(string: "https://www.coolapk.com" + clean),
              let items = comps.queryItems else {
            return nil
        }
        for key in ["title", "pageTitle", "subTitle"] {
            if let val = items.first(where: { $0.name == key })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !val.isEmpty {
                return val.removingPercentEncoding ?? val
            }
        }
        if let innerURL = items.first(where: { $0.name == "url" })?.value,
           let nested = inferredPageTitle(from: innerURL) {
            return nested
        }
        return nil
    }

    private static func isNumericID(_ raw: String) -> Bool {
        !raw.isEmpty && raw.allSatisfy(\.isNumber)
    }

    private static func extractSegment(from path: String, prefix: String) -> String? {
        guard let range = path.range(of: prefix) else { return nil }
        var value = String(path[range.upperBound...])
        if let queryIndex = value.firstIndex(of: "?") { value = String(value[..<queryIndex]) }
        if let slashIndex = value.firstIndex(of: "/") { value = String(value[..<slashIndex]) }
        return value.isEmpty ? nil : value
    }

    public var canonicalKey: String {
        switch self {
        case let .feed(id), let .question(id), let .vote(id):
            return "feed:\(id)"
        case let .topic(tag):
            return "topic:\(TopicItem.cleanTitle(tag).lowercased())"
        case let .user(uid):
            return "user:\(uid.lowercased())"
        case let .product(id):
            return "product:\(id)"
        case let .app(id):
            return "app:\(id.lowercased())"
        case let .collection(id):
            return "collection:\(id)"
        case let .album(id):
            return "album:\(id)"
        case let .dyh(id):
            return "dyh:\(id)"
        case let .event(id):
            return "event:\(id)"
        case let .page(link):
            return "page:\(link)"
        case let .web(url):
            return "web:\(url.absoluteString)"
        }
    }

    public var isInAppCoolapkDestination: Bool {
        switch self {
        case .feed, .topic, .user, .product, .app, .collection, .album, .dyh, .question, .vote, .event:
            return true
        case .page, .web:
            return false
        }
    }

    /// Scans clipboard or shared text for a Coolapk URL or URL scheme (`https://www.coolapk.com/feed/...`, `coolmarket://...`, etc.)
    public static func extractFirstCoolapkLink(from text: String) -> (rawURL: String, link: FeedLink)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let pattern = #"(?:(?:https?://(?:www\.|m\.)?coolapk(?:1s)?\.com/[^\s"'<>\[\]()，。；！？、]+)|(?:(?:coolmarket|coolapk|c001apk)://[^\s"'<>\[\]()，。；！？、]+))"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            for match in regex.matches(in: trimmed, range: nsRange) {
                guard let range = Range(match.range, in: trimmed) else { continue }
                let candidate = String(trimmed[range])
                    .trimmingCharacters(in: CharacterSet(charactersIn: ".,;)]}>\"'"))
                if let resolved = resolve(candidate), resolved.isInAppCoolapkDestination {
                    return (candidate, resolved)
                }
            }
        }

        if !trimmed.contains(" ") && !trimmed.contains("\n"),
           (trimmed.lowercased().hasPrefix("/feed/")
            || trimmed.lowercased().hasPrefix("coolmarket://")
            || trimmed.lowercased().hasPrefix("coolapk://")
            || trimmed.lowercased().hasPrefix("c001apk://")),
           let resolved = resolve(trimmed),
           resolved.isInAppCoolapkDestination {
            return (trimmed, resolved)
        }

        return nil
    }
}

public enum RichTextToken: Hashable, Sendable {
    case text(String, bold: Bool, italic: Bool, strike: Bool, link: String?)
    case emoji(name: String)
    case newline
}

/// Platform-independent HTML parser for Coolapk dynamic/comment messages.
public enum FeedHTMLParser: Sendable {
    public static let knownParenEmojiTokens: Set<String> = [
        "(OK)", "(cos滑稽)", "(haha)", "(sofa)", "(what)", "(三道杠)", "(不高兴)", "(乖)", "(传统滑稽)", "(你懂的)",
        "(便便)", "(冷)", "(勉强)", "(受虐滑稽)", "(吃瓜)", "(吐)", "(吐舌)", "(呀咩爹)", "(呵呵)", "(呼~)",
        "(咦)", "(哈哈)", "(哼)", "(啊)", "(喝酒)", "(喷)", "(嘿嘿嘿)", "(噗)", "(困成狗)", "(墨镜滑稽)",
        "(大拇指)", "(太开心)", "(太阳)", "(委屈)", "(小乖)", "(小嘴滑稽)", "(小红脸)", "(开心)", "(弱)", "(彩虹)",
        "(微微一笑)", "(心碎)", "(怒)", "(惊哭)", "(惊讶)", "(懒得理)", "(托腮)", "(挖鼻)", "(捂嘴笑)", "(摊手)",
        "(斗鸡眼滑稽)", "(星星月亮)", "(暗中观察)", "(柯基暗中观察)", "(欢呼)", "(汗)", "(泪)", "(流汗滑稽)", "(滑稽)", "(滑稽炸)",
        "(灯泡)", "(爱心)", "(犀利)", "(狂汗)", "(玫瑰)", "(疑问)", "(真棒)", "(睡觉)", "(礼物)", "(稽滑)",
        "(突然兴奋)", "(笑尿)", "(笑眼)", "(紧张)", "(红领巾)", "(纸巾)", "(胜利)", "(花心)", "(茶杯)", "(药丸)",
        "(蛋糕)", "(蜡烛)", "(鄙视)", "(酷)", "(酸爽)", "(钱)", "(钱币)", "(阴险)", "(音乐)", "(香蕉)",
        "(黑头瞪眼)", "(黑头高兴)", "(黑线)"
    ]

    public static func tokenize(_ html: String) -> [RichTextToken] {
        var tokens: [RichTextToken] = []
        var boldDepth = 0
        var italicDepth = 0
        var strikeDepth = 0
        var linkURL: String?
        var index = html.startIndex

        func appendText(_ raw: String) {
            let decoded = decodeEntities(raw)
            guard !decoded.isEmpty else { return }
            let bold = boldDepth > 0
            let italic = italicDepth > 0
            let strike = strikeDepth > 0
            if let last = tokens.last,
               case let .text(prev, pBold, pItalic, pStrike, pLink) = last,
               pBold == bold, pItalic == italic, pStrike == strike, pLink == linkURL {
                tokens[tokens.count - 1] = .text(
                    prev + decoded,
                    bold: bold,
                    italic: italic,
                    strike: strike,
                    link: linkURL
                )
            } else {
                tokens.append(.text(
                    decoded,
                    bold: bold,
                    italic: italic,
                    strike: strike,
                    link: linkURL
                ))
            }
        }

        while index < html.endIndex {
            let ch = html[index]
            if ch == "<" {
                guard let close = html[index...].firstIndex(of: ">") else {
                    appendText(String(html[index...]))
                    break
                }
                let rawTag = String(html[html.index(after: index)..<close])
                index = html.index(after: close)
                let needsNewline = apply(
                    tag: rawTag.lowercased(),
                    original: rawTag,
                    boldDepth: &boldDepth,
                    italicDepth: &italicDepth,
                    strikeDepth: &strikeDepth,
                    linkURL: &linkURL
                )
                if needsNewline { tokens.append(.newline) }
                continue
            }

            if ch == "[" {
                if let close = html[index...].firstIndex(of: "]"),
                   html.distance(from: index, to: close) <= 20 {
                    let name = String(html[index...close])
                    if name.count >= 3 && !name.contains("\n") && !name.contains("<") {
                        tokens.append(.emoji(name: name))
                        index = html.index(after: close)
                        continue
                    }
                }
            }

            if ch == "(" {
                if let close = html[index...].firstIndex(of: ")"),
                   html.distance(from: index, to: close) <= 20 {
                    let name = String(html[index...close])
                    if knownParenEmojiTokens.contains(name) {
                        tokens.append(.emoji(name: name))
                        index = html.index(after: close)
                        continue
                    }
                }
            }

            var end = html.index(after: index)
            while end < html.endIndex, html[end] != "<", html[end] != "[", html[end] != "(" {
                end = html.index(after: end)
            }
            appendText(String(html[index..<end]))
            index = end
        }
        return tokens
    }

    public static func plainText(_ html: String) -> String {
        var output = ""
        for token in tokenize(html) {
            switch token {
            case let .text(str, _, _, _, _): output += str
            case let .emoji(name): output += name
            case .newline: output += "\n"
            }
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isCoinOnlyReply(message: String, pics: [String]) -> Bool {
        guard pics.allSatisfy({ $0.isEmpty }) else { return false }
        let tokens = tokenize(message)
        var hasCoinEmoji = false
        for token in tokens {
            switch token {
            case .newline:
                continue
            case let .emoji(name):
                if name.contains("酷币") || name == "[新币1分]" {
                    hasCoinEmoji = true
                } else {
                    return false
                }
            case let .text(str, _, _, _, _):
                if !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
            }
        }
        return hasCoinEmoji
    }

    private static func apply(
        tag: String,
        original: String,
        boldDepth: inout Int,
        italicDepth: inout Int,
        strikeDepth: inout Int,
        linkURL: inout String?
    ) -> Bool {
        let name = tag.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? tag
        switch name {
        case "b", "strong":
            boldDepth += 1
        case "/b", "/strong":
            boldDepth = max(0, boldDepth - 1)
        case "i", "em":
            italicDepth += 1
        case "/i", "/em":
            italicDepth = max(0, italicDepth - 1)
        case "s", "del", "strike":
            strikeDepth += 1
        case "/s", "/del", "/strike":
            strikeDepth = max(0, strikeDepth - 1)
        case "a":
            linkURL = extractHref(from: original)
        case "/a":
            linkURL = nil
        case "br", "br/", "/p", "/div", "/li", "/blockquote":
            return true
        default:
            break
        }
        return false
    }

    private static func extractHref(from tag: String) -> String? {
        for quote in ["\"", "'"] {
            if let range = tag.range(of: "href=\(quote)", options: .caseInsensitive) {
                let tail = tag[range.upperBound...]
                if let end = tail.firstIndex(of: Character(quote)) {
                    return decodeEntities(String(tail[..<end]))
                }
            }
        }
        return nil
    }

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let out = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
        return out
    }
}
