import Foundation

extension SQLiteSourceRepository {
    /// 搜索候选只读几列：名称、网址、分组、权重是写入时就取自同一份书源的列（见 upsert）；
    /// 类型、搜索请求、Legado 搜索地址、动作 id、解析器及规则引擎从规范化 JSON 取。
    /// 旧版香色 JS 的请求脚本只存在 raw_json，在 SQLite 内判断车道，不把所有脚本读入内存。
    /// 顺序与 `fetchEnabled` 相同。规范化 JSON 都解析不了的行，
    /// 逐行解码也看不到它，这里一并跳过；解析得了却解码不出书源的，搜到它时 `loadSearchSource` 返回 nil。
    func fetchSearchCandidates() async throws -> [SearchSourceCandidate] {
        let rows = try await database.query(
            """
            SELECT id, alias, source_name, source_url, source_group, weight,
                   CASE WHEN json_valid(normalized_json) THEN json_extract(normalized_json,
                        '$.sourceType', '$.searchBook.requestInfo', '$.legadoSource.searchUrl',
                        '$.searchBook.actionID', '$.ruleEngine', '$.searchBook.parserID')
                   END AS search_fields,
                   CASE WHEN json_valid(normalized_json) AND json_extract(normalized_json, '$.searchBook.parserID') = 'JS'
                        THEN CASE WHEN json_valid(raw_json) THEN CASE WHEN json_type(raw_json, '$.sourceName') = 'text' THEN
                                 json_extract(raw_json, '$.searchBook.requestJavascript') LIKE '%webview%' OR
                                 json_extract(raw_json, '$.searchBook.requestJavascript') LIKE '%webjs%'
                             ELSE raw_json END
                        END
                   END AS legacy_request_webview
            FROM sources WHERE enable != 0 ORDER BY custom_order ASC, weight ASC;
            """
        )
        return rows.compactMap { row in
            guard let text = row.optionalString("search_fields"),
                  let fields = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any],
                  fields.count == 6 else { return nil }
            let legacyWebView: Bool
            if case .text(let envelope)? = row["legacy_request_webview"], SourceRuntimeEngine.isNativeXiangse(fields[4] as? String) {
                let identity = SourceEnvelopeIdentity(alias: row.string("alias"), name: row.string("source_name"), url: row.string("source_url"))
                let action = XBSSourceRegistry.source(from: envelope, identity: identity)?.action(.searchBook)
                legacyWebView = SearchSourceCandidate.hasWebViewHint(action?.rule("requestJavascript"))
            } else {
                legacyWebView = row.integer("legacy_request_webview") != 0
            }
            return SearchSourceCandidate(
                rowID: row.string("id"),
                alias: row.string("alias"),
                name: row.string("source_name"),
                bookSourceUrl: row.string("source_url"),
                group: row.optionalString("source_group"),
                sourceType: fields[0] as? String ?? "",
                weight: Int(row.integer("weight")),
                usesWebViewForSearch: SearchSourceCandidate.searchUsesWebView(
                    requestInfo: fields[1] as? String,
                    legadoSearchUrl: fields[2] as? String,
                    parserID: fields[5] as? String,
                    ruleEngine: fields[4] as? String,
                    legacyRequestUsesWebView: legacyWebView
                ),
                searchActionID: fields[3] as? String ?? "",
                ruleEngine: fields[4] as? String
            )
        }
    }

    /// 在发起搜索的任务里读一行、解一行，不进仓库 actor：几十个源同时开搜时不必排队，
    /// 也不挡开书时的书源查找。
    nonisolated func loadSearchSource(_ candidate: SearchSourceCandidate) async throws -> StoredSource? {
        if let preloaded = candidate.preloaded { return preloaded }
        guard let rowID = candidate.rowID else { return try await fetchSource(alias: candidate.alias) }
        let rows = try await database.query(
            "SELECT * FROM sources WHERE id = ? AND enable != 0 LIMIT 1;",
            bindings: [.text(rowID)]
        )
        guard let row = rows.first else { return nil }
        return try? Self.decodeStoredSourceRow(row)
    }
}
