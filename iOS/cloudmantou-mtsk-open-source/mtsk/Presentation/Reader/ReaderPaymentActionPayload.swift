import Foundation

/// Carries the complete Legado `payAction` result across confirmation, browser,
/// and refresh flows without keeping this model embedded in the reader screen.
struct ReaderPaymentActionPayload: Identifiable {
    let id = UUID()
    let source: StoredSource
    let chapter: ChapterItem
    let nextChapterURL: String?
    /// 打开支付确认时捕获的书籍与导航代次：回调刷新前校验，
    /// 用户已切换上下文则跳过自动刷新（见调用处）。
    let bookID: String
    let generation: UInt64
    /// Raw JS eval result string, matching Android AnalyzeRule.evalJS behavior.
    let jsEvalResult: String?
    /// Pre-resolved request URL used as a fallback when JS does not return a URL.
    let requestURL: String?
    let method: HTTPMethod?

    /// JS eval result is an absolute URL, matching Legado String.isAbsUrl behavior.
    var jsResultIsAbsUrl: Bool {
        guard let result = jsEvalResult, !result.isEmpty else {
            return false
        }
        return result.hasPrefix("http://") || result.hasPrefix("https://")
    }

    /// JS eval result is truthy, matching Legado String.isTrue behavior.
    var jsResultIsTrue: Bool {
        guard let result = jsEvalResult, !result.isEmpty else {
            return false
        }
        if result == "null" || result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return result.range(of: "^(false|no|not|0)$", options: .caseInsensitive) == nil
    }
}
