import AVFoundation
import AVKit
import CryptoKit
import Foundation
import SwiftUI
import UIKit

// MARK: - Video Stream Resolver (Coolapk / Bilibili / Weibo)

public enum VideoStreamResolver {
    public struct ResolvedStream: Sendable {
        public let streamURL: URL
        public let headers: [String: String]
        public let title: String?
    }

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    public static func resolve(url: URL) async throws -> ResolvedStream {
        var currentURL = url
        var lower = currentURL.absoluteString.lowercased()

        // 0. Expand common short links first (t.cn, b23.tv, bili2233.cn, acg.tv)
        if lower.contains("t.cn/")
            || lower.contains("b23.tv/")
            || lower.contains("bili2233.cn/")
            || lower.contains("acg.tv/") {
            if let expanded = await expandShortLink(url: currentURL) {
                currentURL = expanded
                lower = currentURL.absoluteString.lowercased()
            }
        }

        // 1. Bilibili (video / bangumi / festival / player / medialist / short links)
        if lower.contains("bilibili.com")
            || lower.contains("b23.tv")
            || lower.contains("bili2233.cn")
            || lower.contains("acg.tv")
            || lower.hasPrefix("bilibili://") {
            return try await resolveBilibili(url: currentURL)
        }

        // 2. Weibo (weibo.com / weibo.cn / video.weibo.com / h5.video.weibo.com / miaopai.com)
        if lower.contains("weibo.com")
            || lower.contains("weibo.cn")
            || lower.contains("miaopai.com") {
            return try await resolveWeibo(url: currentURL)
        }
        if lower.contains("weibocdn.com") {
            return ResolvedStream(
                streamURL: currentURL,
                headers: ["Referer": "https://weibo.com/", "User-Agent": desktopUA],
                title: nil
            )
        }

        // 3. Coolapk or direct stream: resolve redirects cleanly without injecting mismatched Referer
        let finalURL = await resolveRedirectsIfNeeded(url: currentURL)
        return ResolvedStream(streamURL: finalURL, headers: [:], title: nil)
    }

    private static func expandShortLink(url: URL) async -> URL? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
            return nil
        }
        if let final = resp.url, final.absoluteString != url.absoluteString {
            return final
        }
        if let html = String(data: data, encoding: .utf8) {
            if let range = html.range(of: "https?://[^\"'\\s<>]+(?:bilibili\\.com|weibo\\.com|weibo\\.cn|weibocdn\\.com)[^\"'\\s<>]*", options: .regularExpression),
               let extracted = URL(string: String(html[range])) {
                return extracted
            }
        }
        return resp.url
    }

    private static func resolveRedirectsIfNeeded(url: URL) async -> URL {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 10
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let final = resp.url {
            return final
        }
        return url
    }

    // MARK: - Bilibili Auth & WBI Signing

    private actor BilibiliAuthStore {
        static let shared = BilibiliAuthStore()

        private static let mixinKeyEncTab: [Int] = [
            46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
            27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
            37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
            22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
        ]

        private var buvid3: String?
        private var buvid4: String?
        private var mixinKey: String?
        private var wbiFetchedAt: Date?

        func cookieHeader() async -> String {
            if buvid3 == nil {
                await fetchBuvid()
            }
            let b3 = buvid3 ?? "\(UUID().uuidString)infoc"
            if let b4 = buvid4, !b4.isEmpty {
                return "buvid3=\(b3); buvid4=\(b4)"
            }
            return "buvid3=\(b3)"
        }

        private func fetchBuvid() async {
            guard let url = URL(string: "https://api.bilibili.com/x/frontend/finger/spi") else { return }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any] {
                if let b3 = dataObj["b_3"] as? String, !b3.isEmpty {
                    buvid3 = b3
                }
                if let b4 = dataObj["b_4"] as? String, !b4.isEmpty {
                    buvid4 = b4
                }
            }
            if buvid3 == nil {
                buvid3 = "\(UUID().uuidString)infoc"
            }
        }

        func signWBI(params: [String: String]) async -> String? {
            if mixinKey == nil || wbiFetchedAt.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
                await fetchWBIKeys()
            }
            guard let mixinKey, !mixinKey.isEmpty else { return nil }

            var allParams = params
            allParams["wts"] = String(Int(Date().timeIntervalSince1970))

            let sortedKeys = allParams.keys.sorted()
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-_.~")

            let encodedPairs: [String] = sortedKeys.map { key in
                let rawValue = (allParams[key] ?? "").filter { !"!'()*".contains($0) }
                let encKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let encVal = rawValue.addingPercentEncoding(withAllowedCharacters: allowed) ?? rawValue
                return "\(encKey)=\(encVal)"
            }
            let query = encodedPairs.joined(separator: "&")
            let digest = Insecure.MD5.hash(data: Data((query + mixinKey).utf8))
            let wRid = digest.map { String(format: "%02x", $0) }.joined()
            return "\(query)&w_rid=\(wRid)"
        }

        private func fetchWBIKeys() async {
            guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else { return }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            let cookie = await cookieHeader()
            req.setValue(cookie, forHTTPHeaderField: "Cookie")

            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataObj = json["data"] as? [String: Any],
                  let wbiImg = dataObj["wbi_img"] as? [String: Any],
                  let imgURL = wbiImg["img_url"] as? String,
                  let subURL = wbiImg["sub_url"] as? String else {
                return
            }

            let imgKey = imgURL.split(separator: "/").last?.split(separator: ".").first.map(String.init) ?? ""
            let subKey = subURL.split(separator: "/").last?.split(separator: ".").first.map(String.init) ?? ""
            let combined = Array((imgKey + subKey))
            guard combined.count >= 64 else { return }

            let mixed = String(Self.mixinKeyEncTab.prefix(32).map { combined[$0] })
            self.mixinKey = mixed
            self.wbiFetchedAt = Date()
        }
    }

    // MARK: - Bilibili Video / Bangumi Resolver

    private static func resolveBilibili(url: URL) async throws -> ResolvedStream {
        var targetURL = url
        var raw = targetURL.absoluteString
        let cookie = await BilibiliAuthStore.shared.cookieHeader()

        // If still a short or /s/ link without BV/av/ep/ss, fetch page to follow meta/JS redirect
        if !containsBiliID(raw) {
            var req = URLRequest(url: targetURL)
            req.timeoutInterval = 12
            req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let (data, resp) = try? await URLSession.shared.data(for: req) {
                if let redirected = resp.url {
                    targetURL = redirected
                    raw = redirected.absoluteString
                }
                if !containsBiliID(raw), let html = String(data: data, encoding: .utf8) {
                    if let range = html.range(of: "BV[0-9A-Za-z]{10}", options: .regularExpression) {
                        raw = "https://www.bilibili.com/video/\(html[range])"
                        targetURL = URL(string: raw) ?? targetURL
                    } else if let range = html.range(of: "ep[0-9]+", options: .regularExpression) {
                        raw = "https://www.bilibili.com/bangumi/play/\(html[range])"
                        targetURL = URL(string: raw) ?? targetURL
                    }
                }
            }
        }

        // Check Bangumi / PGC first (ep123 / ss123)
        if raw.lowercased().contains("/bangumi/play/")
            || raw.range(of: "(?:^|[/?&])(ep_id=|season_id=|/ep[0-9]+|/ss[0-9]+)", options: .regularExpression) != nil {
            if let pgc = try? await resolveBilibiliBangumi(url: targetURL, cookie: cookie) {
                return pgc
            }
        }

        // Extract bvid / aid and optional page (?p=N)
        let components = URLComponents(url: targetURL, resolvingAgainstBaseURL: false)
        var bvid: String?
        var aid: String?
        var pageNum = 1

        if let items = components?.queryItems {
            if let bv = items.first(where: { $0.name.lowercased() == "bvid" })?.value, !bv.isEmpty {
                bvid = bv
            }
            if let av = items.first(where: { $0.name.lowercased() == "aid" })?.value, !av.isEmpty {
                aid = av
            }
            if let pStr = items.first(where: { $0.name.lowercased() == "p" })?.value,
               let pVal = Int(pStr), pVal >= 1 {
                pageNum = pVal
            }
        }

        if bvid == nil, let bvRange = raw.range(of: "BV[0-9A-Za-z]{10}", options: .regularExpression) {
            bvid = String(raw[bvRange])
        }
        if aid == nil, let avRange = raw.range(of: "(?i)av([0-9]+)", options: .regularExpression) {
            aid = String(raw[avRange].dropFirst(2))
        }

        guard bvid != nil || aid != nil else {
            throw URLError(.badURL)
        }

        let idKey = bvid != nil ? "bvid" : "aid"
        let idVal = bvid ?? aid ?? ""
        let viewQuery = "\(idKey)=\(idVal)"

        // Fetch video metadata + cid
        var cid: Int?
        var title: String?
        if let viewURL = URL(string: "https://api.bilibili.com/x/web-interface/view?\(viewQuery)") {
            var viewReq = URLRequest(url: viewURL)
            viewReq.timeoutInterval = 12
            viewReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            viewReq.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            viewReq.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let (viewData, _) = try? await URLSession.shared.data(for: viewReq),
               let viewJSON = try? JSONSerialization.jsonObject(with: viewData) as? [String: Any],
               let dataObj = viewJSON["data"] as? [String: Any] {
                title = dataObj["title"] as? String
                if bvid == nil, let resolvedBV = dataObj["bvid"] as? String, !resolvedBV.isEmpty {
                    bvid = resolvedBV
                }
                if let pages = dataObj["pages"] as? [[String: Any]], !pages.isEmpty {
                    if let matchedPage = pages.first(where: { ($0["page"] as? Int) == pageNum }),
                       let pageCID = matchedPage["cid"] as? Int {
                        cid = pageCID
                    } else if pageNum - 1 < pages.count, let pageCID = pages[pageNum - 1]["cid"] as? Int {
                        cid = pageCID
                    }
                }
                if cid == nil {
                    cid = dataObj["cid"] as? Int
                }
            }
        }

        // Fallback: pagelist endpoint for cid
        if cid == nil, let pagelistURL = URL(string: "https://api.bilibili.com/x/player/pagelist?\(viewQuery)") {
            var pReq = URLRequest(url: pagelistURL)
            pReq.timeoutInterval = 10
            pReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            pReq.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            pReq.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let (pData, _) = try? await URLSession.shared.data(for: pReq),
               let pJSON = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
               let pages = pJSON["data"] as? [[String: Any]], !pages.isEmpty {
                let idx = min(max(0, pageNum - 1), pages.count - 1)
                cid = pages[idx]["cid"] as? Int
            }
        }

        guard let cid else {
            throw URLError(.cannotParseResponse)
        }

        let refererPage = bvid.map { "https://www.bilibili.com/video/\($0)/" } ?? "https://www.bilibili.com/"
        let playerHeaders = [
            "Referer": refererPage,
            "Origin": "https://www.bilibili.com",
            "User-Agent": desktopUA
        ]

        // Strategy 1: WBI-signed playurl (html5 MP4, high_quality=1, try_look=1)
        var wbiBaseParams: [String: String] = [
            "cid": String(cid),
            "qn": "80",
            "fnver": "0",
            "fnval": "1",
            "fourk": "1",
            "platform": "html5",
            "high_quality": "1",
            "try_look": "1"
        ]
        if let bvid { wbiBaseParams["bvid"] = bvid } else if let aid { wbiBaseParams["avid"] = aid }

        if let signedQuery = await BilibiliAuthStore.shared.signWBI(params: wbiBaseParams),
           let playURL = URL(string: "https://api.bilibili.com/x/player/wbi/playurl?\(signedQuery)"),
           let stream = await fetchBilibiliDurl(url: playURL, cookie: cookie, referer: refererPage) {
            return ResolvedStream(streamURL: stream, headers: playerHeaders, title: title)
        }

        // Strategy 2: WBI-signed playurl (pc MP4 fallback for videos restricted on html5)
        var pcParams = wbiBaseParams
        pcParams["platform"] = "pc"
        pcParams.removeValue(forKey: "high_quality")
        if let signedQuery = await BilibiliAuthStore.shared.signWBI(params: pcParams),
           let playURL = URL(string: "https://api.bilibili.com/x/player/wbi/playurl?\(signedQuery)"),
           let stream = await fetchBilibiliDurl(url: playURL, cookie: cookie, referer: refererPage) {
            return ResolvedStream(streamURL: stream, headers: playerHeaders, title: title)
        }

        // Strategy 3: Legacy /x/player/playurl (html5 + pc)
        let legacyCandidates = [
            "https://api.bilibili.com/x/player/playurl?\(viewQuery)&cid=\(cid)&qn=80&fnval=1&platform=html5&high_quality=1&try_look=1",
            "https://api.bilibili.com/x/player/playurl?\(viewQuery)&cid=\(cid)&qn=64&fnval=1&try_look=1"
        ]
        for candidate in legacyCandidates {
            if let playURL = URL(string: candidate),
               let stream = await fetchBilibiliDurl(url: playURL, cookie: cookie, referer: refererPage) {
                return ResolvedStream(streamURL: stream, headers: playerHeaders, title: title)
            }
        }

        // Strategy 4: Extract embedded window.__playinfo__ from video HTML page
        if let bvid,
           let htmlURL = URL(string: "https://www.bilibili.com/video/\(bvid)/?p=\(pageNum)") {
            var hReq = URLRequest(url: htmlURL)
            hReq.timeoutInterval = 12
            hReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            hReq.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            hReq.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let (hData, _) = try? await URLSession.shared.data(for: hReq),
               let html = String(data: hData, encoding: .utf8),
               let stream = extractPlayinfoDurlFromHTML(html) {
                return ResolvedStream(streamURL: stream, headers: playerHeaders, title: title)
            }
        }

        throw URLError(.cannotParseResponse)
    }

    private static func resolveBilibiliBangumi(url: URL, cookie: String) async throws -> ResolvedStream {
        let raw = url.absoluteString
        var epID: String?
        var seasonID: String?

        if let range = raw.range(of: "ep([0-9]+)", options: .regularExpression) {
            epID = String(raw[range].dropFirst(2))
        } else if let range = raw.range(of: "ss([0-9]+)", options: .regularExpression) {
            seasonID = String(raw[range].dropFirst(2))
        } else if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            epID = items.first(where: { $0.name == "ep_id" })?.value
            seasonID = items.first(where: { $0.name == "season_id" })?.value
        }

        let seasonQuery: String
        if let epID {
            seasonQuery = "ep_id=\(epID)"
        } else if let seasonID {
            seasonQuery = "season_id=\(seasonID)"
        } else {
            throw URLError(.badURL)
        }

        guard let seasonURL = URL(string: "https://api.bilibili.com/pgc/view/web/season?\(seasonQuery)") else {
            throw URLError(.badURL)
        }
        var sReq = URLRequest(url: seasonURL)
        sReq.timeoutInterval = 12
        sReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        sReq.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        sReq.setValue(cookie, forHTTPHeaderField: "Cookie")

        let (sData, _) = try await URLSession.shared.data(for: sReq)
        guard let sJSON = try JSONSerialization.jsonObject(with: sData) as? [String: Any],
              let result = sJSON["result"] as? [String: Any],
              let episodes = result["episodes"] as? [[String: Any]], !episodes.isEmpty else {
            throw URLError(.cannotParseResponse)
        }

        let targetEp: [String: Any]
        if let epID, let epInt = Int(epID),
           let matched = episodes.first(where: { ($0["id"] as? Int) == epInt || ($0["ep_id"] as? Int) == epInt }) {
            targetEp = matched
        } else {
            targetEp = episodes[0]
        }

        guard let cid = targetEp["cid"] as? Int else {
            throw URLError(.cannotParseResponse)
        }
        let resolvedEpID = (targetEp["id"] as? Int) ?? (targetEp["ep_id"] as? Int) ?? Int(epID ?? "") ?? 0
        let title = (targetEp["share_copy"] as? String)
            ?? (targetEp["long_title"] as? String)
            ?? (result["season_title"] as? String)

        let pgcHeaders = [
            "Referer": "https://www.bilibili.com/",
            "Origin": "https://www.bilibili.com",
            "User-Agent": desktopUA
        ]
        let pgcPlayURLs = [
            "https://api.bilibili.com/pgc/player/web/playurl?cid=\(cid)&ep_id=\(resolvedEpID)&qn=80&fnval=1&fourk=1",
            "https://api.bilibili.com/pgc/player/web/playurl?cid=\(cid)&ep_id=\(resolvedEpID)&qn=64&fnval=1&platform=html5"
        ]
        for candidate in pgcPlayURLs {
            if let playURL = URL(string: candidate),
               let stream = await fetchBilibiliDurl(url: playURL, cookie: cookie, referer: "https://www.bilibili.com/") {
                return ResolvedStream(streamURL: stream, headers: pgcHeaders, title: title)
            }
        }
        throw URLError(.cannotParseResponse)
    }

    private static func fetchBilibiliDurl(url: URL, cookie: String, referer: String) async -> URL? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let payload = (json["data"] as? [String: Any]) ?? (json["result"] as? [String: Any])
        guard let payload,
              let durl = payload["durl"] as? [[String: Any]],
              let first = durl.first else {
            return nil
        }
        if var urlStr = first["url"] as? String, !urlStr.isEmpty {
            if urlStr.hasPrefix("http://") {
                urlStr = "https://" + urlStr.dropFirst("http://".count)
            }
            if let parsed = URL(string: urlStr) {
                return parsed
            }
        }
        if let backups = first["backup_url"] as? [String],
           var backup = backups.first(where: { !$0.isEmpty }) {
            if backup.hasPrefix("http://") {
                backup = "https://" + backup.dropFirst("http://".count)
            }
            return URL(string: backup)
        }
        return nil
    }

    private static func extractPlayinfoDurlFromHTML(_ html: String) -> URL? {
        guard let marker = html.range(of: "window.__playinfo__=") else { return nil }
        let after = html[marker.upperBound...]
        guard let scriptEnd = after.range(of: "</script>") else { return nil }
        let jsonStr = String(after[..<scriptEnd.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonStr.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = json["data"] as? [String: Any],
              let durl = dataObj["durl"] as? [[String: Any]],
              var firstURL = durl.first?["url"] as? String, !firstURL.isEmpty else {
            return nil
        }
        if firstURL.hasPrefix("http://") {
            firstURL = "https://" + firstURL.dropFirst("http://".count)
        }
        return URL(string: firstURL)
    }

    private static func containsBiliID(_ raw: String) -> Bool {
        raw.range(of: "BV[0-9A-Za-z]{10}|(?i)av[0-9]+|ep[0-9]+|ss[0-9]+", options: .regularExpression) != nil
    }

    // MARK: - Weibo Visitor Cookie & Multi-Endpoint Resolver

    private actor WeiboVisitorStore {
        static let shared = WeiboVisitorStore()

        private var subCookie: String?
        private var subpCookie: String?
        private var fetchedAt: Date?

        func cookieHeader() async -> String? {
            if let sub = subCookie,
               let fetchedAt,
               Date().timeIntervalSince(fetchedAt) < 7200 {
                if let subp = subpCookie, !subp.isEmpty {
                    return "SUB=\(sub); SUBP=\(subp)"
                }
                return "SUB=\(sub)"
            }
            await refreshVisitorCookies()
            guard let sub = subCookie else { return nil }
            if let subp = subpCookie, !subp.isEmpty {
                return "SUB=\(sub); SUBP=\(subp)"
            }
            return "SUB=\(sub)"
        }

        private func refreshVisitorCookies() async {
            guard let genURL = URL(string: "https://passport.weibo.com/visitor/genvisitor") else { return }
            var genReq = URLRequest(url: genURL)
            genReq.httpMethod = "POST"
            genReq.timeoutInterval = 10
            genReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            genReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let fp = "{\"os\":\"1\",\"browser\":\"Chrome\",\"fonts\":\"undefined\",\"screenInfo\":\"1920*1080*24\",\"plugins\":\"\"}"
            let encodedFP = fp.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fp
            genReq.httpBody = "cb=gen_callback&fp=\(encodedFP)".data(using: .utf8)

            guard let (genData, _) = try? await URLSession.shared.data(for: genReq),
                  let genText = String(data: genData, encoding: .utf8),
                  let tid = extractVisitorTID(from: genText) else {
                return
            }

            var comp = URLComponents(string: "https://passport.weibo.com/visitor/visitor")
            comp?.queryItems = [
                URLQueryItem(name: "a", value: "incarnate"),
                URLQueryItem(name: "t", value: tid),
                URLQueryItem(name: "w", value: "2"),
                URLQueryItem(name: "c", value: "100"),
                URLQueryItem(name: "cb", value: "cross_domain"),
                URLQueryItem(name: "from", value: "weibo")
            ]
            guard let incURL = comp?.url else { return }
            var incReq = URLRequest(url: incURL)
            incReq.timeoutInterval = 10
            incReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")

            guard let (incData, incResp) = try? await URLSession.shared.data(for: incReq) else { return }
            if let httpResp = incResp as? HTTPURLResponse,
               let headerFields = httpResp.allHeaderFields as? [String: String] {
                let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: incURL)
                for cookie in cookies {
                    if cookie.name == "SUB" { subCookie = cookie.value }
                    if cookie.name == "SUBP" { subpCookie = cookie.value }
                }
            }
            if subCookie == nil, let incText = String(data: incData, encoding: .utf8) {
                if let parsed = extractJSONPData(from: incText) {
                    subCookie = parsed["sub"] as? String
                    subpCookie = parsed["subp"] as? String
                }
            }
            if subCookie != nil {
                fetchedAt = Date()
            }
        }

        private func extractVisitorTID(from text: String) -> String? {
            guard let data = extractJSONPData(from: text) else { return nil }
            return data["tid"] as? String
        }

        private func extractJSONPData(from text: String) -> [String: Any]? {
            guard let open = text.firstIndex(of: "("),
                  let close = text.lastIndex(of: ")"),
                  open < close else {
                return nil
            }
            let jsonStr = String(text[text.index(after: open)..<close])
            guard let jsonData = jsonStr.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let dataObj = root["data"] as? [String: Any] else {
                return nil
            }
            return dataObj
        }
    }

    private static func resolveWeibo(url: URL) async throws -> ResolvedStream {
        let raw = url.absoluteString
        let visitorCookie = await WeiboVisitorStore.shared.cookieHeader()
        let weiboHeaders: [String: String] = [
            "Referer": "https://weibo.com/",
            "User-Agent": desktopUA
        ]

        var oid: String?
        if let range = raw.range(of: "1034:[0-9]+", options: .regularExpression) {
            oid = String(raw[range])
        } else if let comp = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let items = comp.queryItems {
            oid = items.first(where: { $0.name == "fid" || $0.name == "object_id" })?.value
        }

        // 1. Try weibo.com/ajax/statuses/show?id=<mid_or_bid> (works for both alphanumeric bid and numeric mid)
        if oid == nil, let postID = extractWeiboPostID(from: url) {
            if let ajaxURL = URL(string: "https://weibo.com/ajax/statuses/show?id=\(postID)") {
                var req = URLRequest(url: ajaxURL)
                req.timeoutInterval = 12
                req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
                req.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
                req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
                if let visitorCookie {
                    req.setValue(visitorCookie, forHTTPHeaderField: "Cookie")
                }
                if let (data, _) = try? await URLSession.shared.data(for: req),
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let resolved = extractWeiboAjaxStream(from: root, headers: weiboHeaders) {
                        return resolved
                    }
                    if let extractedOid = extractWeiboOid(from: root) {
                        oid = extractedOid
                    }
                }
            }
        }

        // 2. Fallback: m.weibo.cn/statuses/show?id=<mid_or_bid>
        if oid == nil, let postID = extractWeiboPostID(from: url),
           let statusAPI = URL(string: "https://m.weibo.cn/statuses/show?id=\(postID)") {
            var sReq = URLRequest(url: statusAPI)
            sReq.timeoutInterval = 10
            sReq.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
            sReq.setValue("https://m.weibo.cn/", forHTTPHeaderField: "Referer")
            if let visitorCookie {
                sReq.setValue(visitorCookie, forHTTPHeaderField: "Cookie")
            }
            if let (sData, _) = try? await URLSession.shared.data(for: sReq),
               let sObj = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
               let dataObj = sObj["data"] as? [String: Any] {
                if let resolved = extractWeiboPageInfoStream(from: dataObj, headers: weiboHeaders) {
                    return resolved
                }
                if let extractedOid = extractWeiboOid(from: dataObj) {
                    oid = extractedOid
                }
            }
        }

        // 3. Fallback: fetch target page HTML / redirect to locate 1034:<id>
        if oid == nil {
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
            if let visitorCookie {
                req.setValue(visitorCookie, forHTTPHeaderField: "Cookie")
            }
            if let (data, resp) = try? await URLSession.shared.data(for: req) {
                if let final = resp.url?.absoluteString,
                   let range = final.range(of: "1034:[0-9]+", options: .regularExpression) {
                    oid = String(final[range])
                } else if let html = String(data: data, encoding: .utf8),
                          let range = html.range(of: "1034:[0-9]+", options: .regularExpression) {
                    oid = String(html[range])
                }
            }
        }

        guard let oid, !oid.isEmpty else {
            throw URLError(.cannotParseResponse)
        }

        // 4. Query h5.video.weibo.com/api/component?page=/show/<oid>
        if let resolved = await fetchWeiboComponentPlayinfo(
            endpoint: "https://h5.video.weibo.com/api/component?page=/show/\(oid)",
            referer: "https://h5.video.weibo.com/show/\(oid)",
            oid: oid,
            cookie: visitorCookie,
            playerHeaders: weiboHeaders
        ) {
            return resolved
        }

        // 5. Fallback: weibo.com/tv/api/component?page=/tv/show/<oid>
        if let resolved = await fetchWeiboComponentPlayinfo(
            endpoint: "https://weibo.com/tv/api/component?page=/tv/show/\(oid)",
            referer: "https://weibo.com/tv/show/\(oid)",
            oid: oid,
            cookie: visitorCookie,
            playerHeaders: weiboHeaders
        ) {
            return resolved
        }

        throw URLError(.cannotParseResponse)
    }

    private static func extractWeiboPostID(from url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard let last = parts.last, !last.isEmpty else { return nil }
        let ignored = ["show", "video", "tv", "play"]
        if ignored.contains(last.lowercased()) { return nil }
        if last.contains(":") { return nil }
        return last
    }

    private static func extractWeiboAjaxStream(from root: [String: Any], headers: [String: String]) -> ResolvedStream? {
        if let resolved = extractWeiboPageInfoStream(from: root, headers: headers) {
            return resolved
        }
        if let retweeted = root["retweeted_status"] as? [String: Any],
           let resolved = extractWeiboPageInfoStream(from: retweeted, headers: headers) {
            return resolved
        }
        if let mix = root["mix_media_info"] as? [String: Any],
           let items = mix["items"] as? [[String: Any]] {
            for item in items {
                if let itemData = item["data"] as? [String: Any],
                   let resolved = extractWeiboMediaInfo(itemData["media_info"] as? [String: Any], title: itemData["title"] as? String, headers: headers) {
                    return resolved
                }
            }
        }
        return nil
    }

    private static func extractWeiboPageInfoStream(from dict: [String: Any], headers: [String: String]) -> ResolvedStream? {
        guard let pageInfo = dict["page_info"] as? [String: Any] else { return nil }
        let title = (pageInfo["title"] as? String) ?? (pageInfo["content1"] as? String)
        if let mediaInfo = pageInfo["media_info"] as? [String: Any],
           let resolved = extractWeiboMediaInfo(mediaInfo, title: title, headers: headers) {
            return resolved
        }
        return nil
    }

    private static func extractWeiboMediaInfo(_ mediaInfo: [String: Any]?, title: String?, headers: [String: String]) -> ResolvedStream? {
        guard let mediaInfo else { return nil }
        if let playbackList = mediaInfo["playback_list"] as? [[String: Any]] {
            for entry in playbackList {
                if let playInfo = entry["play_info"] as? [String: Any],
                   var urlStr = playInfo["url"] as? String, !urlStr.isEmpty {
                    let mime = (playInfo["mime"] as? String ?? "").lowercased()
                    if mime.isEmpty || mime.contains("mp4") || urlStr.lowercased().contains(".mp4") {
                        urlStr = normalizeHTTPS(urlStr)
                        if let streamURL = URL(string: urlStr) {
                            return ResolvedStream(streamURL: streamURL, headers: headers, title: title)
                        }
                    }
                }
            }
        }
        let streamKeys = ["mp4_720p_mp4", "mp4_hd_url", "stream_url_hd", "mp4_sd_url", "stream_url", "h265_mp4_hd"]
        for key in streamKeys {
            if var u = mediaInfo[key] as? String, !u.isEmpty {
                u = normalizeHTTPS(u)
                if let streamURL = URL(string: u) {
                    return ResolvedStream(streamURL: streamURL, headers: headers, title: title)
                }
            }
        }
        return nil
    }

    private static func extractWeiboOid(from dict: [String: Any]) -> String? {
        if let pageInfo = dict["page_info"] as? [String: Any],
           let objID = pageInfo["object_id"] as? String, !objID.isEmpty {
            return objID
        }
        if let retweeted = dict["retweeted_status"] as? [String: Any],
           let pageInfo = retweeted["page_info"] as? [String: Any],
           let objID = pageInfo["object_id"] as? String, !objID.isEmpty {
            return objID
        }
        return nil
    }

    private static func fetchWeiboComponentPlayinfo(
        endpoint: String,
        referer: String,
        oid: String,
        cookie: String?,
        playerHeaders: [String: String]
    ) async -> ResolvedStream? {
        guard let apiURL = URL(string: endpoint) else { return nil }
        var apiReq = URLRequest(url: apiURL)
        apiReq.httpMethod = "POST"
        apiReq.timeoutInterval = 12
        apiReq.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        apiReq.setValue(referer, forHTTPHeaderField: "Referer")
        apiReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        apiReq.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if let cookie {
            apiReq.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let payload = "data=%7B%22Component_Play_Playinfo%22%3A%7B%22oid%22%3A%22\(oid)%22%7D%7D"
        apiReq.httpBody = payload.data(using: .utf8)

        guard let (respData, _) = try? await URLSession.shared.data(for: apiReq),
              let root = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let playInfo = dataObj["Component_Play_Playinfo"] as? [String: Any],
              let urls = playInfo["urls"] as? [String: String] else {
            return nil
        }

        let title = playInfo["title"] as? String
        let preferredKeys = ["高清 1080P", "超清 720P", "高清 720P", "标清 480P", "流畅 360P"]
        var chosen: String?
        for key in preferredKeys {
            if let u = urls[key], !u.isEmpty {
                chosen = u
                break
            }
        }
        if chosen == nil {
            chosen = urls.values.first { !$0.isEmpty }
        }
        guard let rawStream = chosen else { return nil }
        let streamStr = normalizeHTTPS(rawStream)
        guard let streamURL = URL(string: streamStr) else { return nil }
        return ResolvedStream(streamURL: streamURL, headers: playerHeaders, title: title)
    }

    private static func normalizeHTTPS(_ raw: String) -> String {
        var str = raw
        if str.hasPrefix("//") { str = "https:" + str }
        if str.hasPrefix("http://") { str = "https://" + str.dropFirst("http://".count) }
        return str
    }
}

// MARK: - Native iOS AVPlayerViewController & System PiP Manager

@MainActor
@Observable
public final class NativePiPPlayerManager: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
    public static let shared = NativePiPPlayerManager()

    public var playerViewController: AVPlayerViewController?
    public var isResolving = false
    public var resolvedTitle: String = ""
    public var errorMessage: String?
    public var isPiPActive = false

    private weak var appState: AppState?
    private var activePresentation: VideoPlayerPresentation?
    private var player: AVPlayer?
    private var statusObserver: NSKeyValueObservation?
    private var tempLocalFileURL: URL?
    private var loadTask: Task<Void, Never>?

    public func bind(appState: AppState) {
        self.appState = appState
    }

    public func load(presentation: VideoPlayerPresentation) {
        // If restoring the exact same video from system PiP, reuse existing AVPlayerViewController seamlessly
        if activePresentation?.url == presentation.url,
           let pvc = playerViewController,
           player != nil {
            activePresentation = presentation
            if pvc.delegate == nil {
                pvc.delegate = self
            }
            return
        }

        cleanup()
        activePresentation = presentation
        resolvedTitle = presentation.title
        isResolving = true
        errorMessage = nil

        loadTask = Task { [weak self] in
            guard let self else { return }
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)

            do {
                let resolved = try await VideoStreamResolver.resolve(url: presentation.url)
                guard !Task.isCancelled else { return }
                if let t = resolved.title, !t.isEmpty {
                    self.resolvedTitle = t
                }
                self.startPlayer(streamURL: resolved.streamURL, headers: resolved.headers, allowLocalFallback: true)
                self.isResolving = false
            } catch {
                guard !Task.isCancelled else { return }
                self.isResolving = false
                self.errorMessage = "视频解析失败：\(error.localizedDescription)"
            }
        }
    }

    public func retry() {
        guard let presentation = activePresentation else { return }
        activePresentation = nil
        load(presentation: presentation)
    }

    public func handleSheetDismissed() {
        // Keep player alive if iOS native PiP is active; otherwise tear down cleanly
        if !isPiPActive {
            cleanup()
        }
    }

    public func cleanup() {
        loadTask?.cancel()
        loadTask = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player = nil
        playerViewController?.delegate = nil
        playerViewController?.player = nil
        playerViewController = nil
        activePresentation = nil
        isPiPActive = false
        if let tempLocalFileURL {
            try? FileManager.default.removeItem(at: tempLocalFileURL)
            self.tempLocalFileURL = nil
        }
    }

    private func startPlayer(streamURL: URL, headers: [String: String], allowLocalFallback: Bool) {
        let asset: AVURLAsset
        if headers.isEmpty {
            asset = AVURLAsset(url: streamURL)
        } else {
            asset = AVURLAsset(url: streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)

        statusObserver?.invalidate()
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            guard let self else { return }
            Task { @MainActor in
                if observedItem.status == .failed {
                    if allowLocalFallback {
                        await self.downloadAndPlayLocally(streamURL: streamURL, headers: headers)
                    } else {
                        self.player = nil
                        self.playerViewController = nil
                        self.errorMessage = observedItem.error?.localizedDescription ?? "视频无法播放"
                    }
                }
            }
        }

        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer

        let pvc = AVPlayerViewController()
        pvc.player = avPlayer
        pvc.showsPlaybackControls = true
        pvc.allowsPictureInPicturePlayback = true
        pvc.canStartPictureInPictureAutomaticallyFromInline = true
        pvc.entersFullScreenWhenPlaybackBegins = false
        pvc.exitsFullScreenWhenPlaybackEnds = false
        pvc.delegate = self
        self.playerViewController = pvc

        avPlayer.play()
    }

    private func downloadAndPlayLocally(streamURL: URL, headers: [String: String]) async {
        do {
            var request = URLRequest(url: streamURL)
            request.timeoutInterval = 25
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            let (dataURL, response) = try await URLSession.shared.download(for: request)
            guard !Task.isCancelled else { return }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("c001vid-\(UUID().uuidString).mp4")
            try FileManager.default.moveItem(at: dataURL, to: dest)
            tempLocalFileURL = dest
            startPlayer(streamURL: dest, headers: [:], allowLocalFallback: false)
        } catch {
            guard !Task.isCancelled else { return }
            player = nil
            playerViewController = nil
            errorMessage = "视频加载失败（\(error.localizedDescription)）"
        }
    }

    // MARK: - AVPlayerViewControllerDelegate

    public func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPiPActive = true
    }

    public func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPiPActive = true
        if appState?.videoPlayer != nil {
            appState?.videoPlayer = nil
        }
    }

    public func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPiPActive = false
        if appState?.videoPlayer == nil {
            cleanup()
        }
    }

    public func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        if let activePresentation, let appState {
            appState.videoPlayer = activePresentation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                completionHandler(true)
            }
        } else {
            completionHandler(false)
        }
    }
}

private struct NativeAVPlayerViewControllerRepresentable: UIViewControllerRepresentable {
    let controller: AVPlayerViewController

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
    }
}

// MARK: - Pure Native Video Player Sheet (Seamless Zoom + System PiP)

public struct NativeVideoPlayerSheet: View {
    public let presentation: VideoPlayerPresentation

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var manager = NativePiPPlayerManager.shared

    public init(presentation: VideoPlayerPresentation) {
        self.presentation = presentation
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let pvc = manager.playerViewController {
                NativeAVPlayerViewControllerRepresentable(controller: pvc)
                    .ignoresSafeArea()
            } else if let errorMessage = manager.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Button("重试") {
                            manager.retry()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("在浏览器中打开") {
                            UIApplication.shared.open(presentation.url)
                        }
                        .buttonStyle(.bordered)

                        Button("关闭") {
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                        .tint(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                    Text("正在解析视频流…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if manager.playerViewController == nil {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .padding(.top, 14)
                .padding(.trailing, 16)
            }
        }
        .task(id: presentation.id) {
            manager.bind(appState: appState)
            manager.load(presentation: presentation)
        }
        .onDisappear {
            manager.handleSheetDismissed()
        }
    }
}
