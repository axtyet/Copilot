import Foundation

/// 搜索调度只需要的几个字段：按范围筛、排序、分车道、写失败报告。完整规则（几十 KB 的 JSON）
/// 等这个源的搜索任务真正开跑时才解码（`SourceRepositoryProtocol.loadSearchSource`）。
/// 原来点搜索要先把全部启用书源解完，SE 上九百多个源要数秒，解完还常驻约 73 MB。
struct SearchSourceCandidate: Sendable {
    /// `sources` 表的行 id；从现成的 `StoredSource` 构造时为 nil。
    let rowID: String?
    let alias: String
    let name: String
    let bookSourceUrl: String
    let group: String?
    let sourceType: String
    let weight: Int
    let usesWebViewForSearch: Bool
    let searchActionID: String
    let ruleEngine: String?
    /// 已经解码好的书源（测试替身、旧仓库走这条），有它就不必再读库。
    let preloaded: StoredSource?

    init(_ stored: StoredSource) {
        rowID = nil
        alias = stored.alias
        name = stored.source.sourceName
        bookSourceUrl = stored.bookSourceUrl
        group = stored.source.sourceGroup
        sourceType = stored.normalized.sourceType
        weight = stored.normalized.weight
        usesWebViewForSearch = Self.searchUsesWebView(
            requestInfo: stored.normalized.searchBook.requestInfo,
            legadoSearchUrl: stored.normalized.legadoSource?.searchUrl,
            parserID: stored.source.searchBook.parserID,
            ruleEngine: stored.normalized.ruleEngine,
            legacyRequestUsesWebView: Self.hasWebViewHint(
                stored.source.searchBook.legacyJavaScriptAction(.searchBook)?.rule("requestJavascript")
            )
        )
        searchActionID = stored.normalized.searchBook.actionID
        ruleEngine = stored.normalized.ruleEngine
        preloaded = stored
    }

    init(
        rowID: String,
        alias: String,
        name: String,
        bookSourceUrl: String,
        group: String?,
        sourceType: String,
        weight: Int,
        usesWebViewForSearch: Bool,
        searchActionID: String,
        ruleEngine: String?
    ) {
        self.rowID = rowID
        self.alias = alias
        self.name = name
        self.bookSourceUrl = bookSourceUrl
        self.group = group
        self.sourceType = sourceType
        self.weight = weight
        self.usesWebViewForSearch = usesWebViewForSearch
        self.searchActionID = searchActionID
        self.ruleEngine = ruleEngine
        preloaded = nil
    }

    /// 搜索规则写着要用 WebView 的源走 WebView 车道（并发更低、超时更长）。
    static func searchUsesWebView(
        requestInfo: String?, legadoSearchUrl: String?, parserID: String?, ruleEngine: String?, legacyRequestUsesWebView: Bool
    ) -> Bool {
        if SourceRuntimeEngine.isNativeXiangse(ruleEngine), parserID == "JS" { return legacyRequestUsesWebView }
        return hasWebViewHint(requestInfo) || hasWebViewHint(legadoSearchUrl)
    }

    static func hasWebViewHint(_ script: String?) -> Bool {
        guard let text = script?.lowercased() else { return false }
        return text.contains("webview") || text.contains("webjs")
    }
}
