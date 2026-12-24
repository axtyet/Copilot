import Foundation

extension BookExtraEntry {
    /// Reuse the existing extensible metadata column; preserve other consumers' keys.
    var customTitle: String? {
        get {
            guard let data = extraJSON?.data(using: .utf8),
                  let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return values["customTitle"] as? String
        }
        set {
            var values: [String: Any] = [:]
            if let data = extraJSON?.data(using: .utf8) {
                guard let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                values = existing
            }
            values["customTitle"] = newValue
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                extraJSON = String(data: data, encoding: .utf8)
            }
        }
    }

    /// 单书繁简转换模式：
    /// nil 或 -1: 跟随全局设置
    /// 0: 保持原文
    /// 1: 强制简体
    /// 2: 强制繁体
    var fanjianMode: Int? {
        get {
            guard let data = extraJSON?.data(using: .utf8),
                  let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            guard let mode = values["fanjianMode"] as? Int, (0...2).contains(mode) else { return nil }
            return mode
        }
        set {
            var values: [String: Any] = [:]
            if let data = extraJSON?.data(using: .utf8) {
                guard let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                values = existing
            }
            if let newValue, (0...2).contains(newValue) {
                values["fanjianMode"] = newValue
            } else {
                values.removeValue(forKey: "fanjianMode")
            }
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                extraJSON = String(data: data, encoding: .utf8)
            }
        }
    }

    /// 计算当前书生效的繁简模式：优先使用单书独立设置，未单独设置时回退至全局设置。
    func effectiveFanjianMode(global: Int) -> Int {
        if let mode = fanjianMode, mode >= 0 {
            return mode
        }
        return global
    }

    /// 书架详情快照：从书架进入详情页时先展示本地缓存，避免等待书源网络。
    var detailSnapshot: BookDetailModel? {
        get {
            guard let data = extraJSON?.data(using: .utf8),
                  let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let json = values["detailSnapshot"] as? String,
                  let jsonData = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(BookDetailModel.self, from: jsonData)
        }
        set {
            var values: [String: Any] = [:]
            if let data = extraJSON?.data(using: .utf8) {
                guard let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                values = existing
            }
            if let newValue, let encoded = try? JSONEncoder().encode(newValue),
               let json = String(data: encoded, encoding: .utf8) {
                values["detailSnapshot"] = json
            } else {
                values.removeValue(forKey: "detailSnapshot")
            }
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                extraJSON = String(data: data, encoding: .utf8)
            }
        }
    }
}
