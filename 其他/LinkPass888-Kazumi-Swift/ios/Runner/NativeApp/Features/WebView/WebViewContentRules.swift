import Foundation
import WebKit

@MainActor
final class WebViewContentRules {
    private static let ruleIdentifier = "KazumiVideoSourceBlocker.v2"
    private static var cachedList: WKContentRuleList?
    private static var compileTask: Task<WKContentRuleList?, Never>?

    static let json = """
    [
      {
        "trigger": { "url-filter": "^https?://.+?devtools-detector\\\\.js", "resource-type": ["script"] },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*", "resource-type": ["image", "font"] },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://.+?googleads", "resource-type": ["document"] },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://.+?googlesyndication\\\\.com", "resource-type": ["document"] },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://.+?prestrain\\\\.html", "resource-type": ["document"] },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://.+?prestrain%2Ehtml", "resource-type": ["document"] },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://.+?adtrafficquality", "resource-type": ["document"] },
        "action": { "type": "block" }
      }
    ]
    """

    static func ruleList() async -> WKContentRuleList? {
        if let cachedList { return cachedList }
        if let compileTask {
            return await compileTask.value
        }
        let task = Task { () -> WKContentRuleList? in
            if let existing = await lookUpRuleList(forIdentifier: Self.ruleIdentifier) {
                return existing
            }
            do {
                return try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: Self.ruleIdentifier,
                    encodedContentRuleList: json
                )
            } catch {
                KazumiLog.plugin.error("WebView: content rule list compile failed: \(error.localizedDescription)")
                return nil
            }
        }
        compileTask = task
        let list = await task.value
        cachedList = list
        compileTask = nil
        return list
    }

    private static func lookUpRuleList(forIdentifier identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }
}
