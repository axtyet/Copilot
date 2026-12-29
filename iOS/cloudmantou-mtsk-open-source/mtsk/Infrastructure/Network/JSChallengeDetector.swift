//
//  JSChallengeDetector.swift
//  mtsk
//
//  有些站点对原生 HTTP 请求返回 HTTP 200 + `x-challenge: cn-js`，正文不是内容，
//  而是一页靠 JavaScript 写 Cookie（如 `__cn_v`）再自动刷新的验证页。
//  原生请求不执行脚本，永远过不了；只能识别出来交给 WebView。
//  识别只认响应头这个明确信号，不靠正文猜测，避免把正常章节误判成验证页。
//

import Foundation

enum JSChallengeDetector {
    /// 响应是不是一页需要执行 JavaScript 才能通过的验证页。
    /// 只认 2xx + `x-challenge` 头里带 js/javascript 标记（如 `cn-js`）；
    /// captcha 之类需要真人交互的验证不算，后台 WebView 也过不了。
    static func isJSChallenge(statusCode: Int?, headers: [String: String]) -> Bool {
        guard let statusCode, (200...299).contains(statusCode) else { return false }
        for (name, value) in headers where name.caseInsensitiveCompare("x-challenge") == .orderedSame {
            let tokens = value.lowercased().split { !$0.isLetter && !$0.isNumber }
            if tokens.contains("js") || tokens.contains("javascript") {
                return true
            }
        }
        return false
    }

    /// WebView 交回的页面是不是还没过验证（刷新还没完成就被取走）。
    /// 只认已知的验证页特征组合，正常正文不会同时出现这两样。
    static func isChallengeDocument(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        let head = text.prefix(131_072).lowercased()
        return head.contains("__cn_v") && head.contains("document.cookie")
    }
}
