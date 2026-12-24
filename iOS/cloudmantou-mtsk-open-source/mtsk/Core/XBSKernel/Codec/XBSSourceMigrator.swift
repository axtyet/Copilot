//
//  XBSSourceMigrator.swift
//  mtsk
//
//  入库后的书源进新内核前，先过一遍 `customSourceModelInfo:`（白皮书 §3.2.1）和
//  `upgradeModel211031:`（§3.3）。否则 2019–2021 年的旧书源（`%@js`、`%@replace`、`ruleList`、
//  `chapterContent.list`）在新内核里会全部失效。
//
//  只作用于新内核看到的视图（`XBSSourceRegistry` 读取时调用），不改库里的原始字典：
//  现有链路照旧读原始字典，在新内核按动作开启之前行为不变。
//
//  白皮书前后两处描述不一致时，取第 3 章的二进制级描述（§11 是复刻建议）：
//  - 触发条件：`parserType` 必须等于 `"DOM"`（`isEqualToString:@"DOM"`），缺省不触发；
//  - `chapterContent` 合并：`[list stringByAppendingString:content]`，直接相接。
//

import Foundation

enum XBSSourceMigrator {
    /// 升级后写入的版本号（`_dicBaseModelTemplateDom[@"miniAppVersion"]`）。
    static let upgradedVersion = "2.53.2"
    /// 低于这个版本的 DOM 书源要升级。
    static let upgradeBelowVersion = "2.52.0"

    /// `dicUpgradeKey211031`：旧键名 → 新键名。
    static let renamedKeys: [String: String] = [
        "ruleList": "list",
        "ruleContent": "content",
        "ruleSuccess": "success",
        "ruleNextPage": "nextPageUrl",
        "ruleJSParser": "JSParser"
    ]

    /// `customSourceModelInfo:`：补缺省值，必要时升级旧语法，并把扁平的分类动作包成二级。
    /// `now` 用来补 `lastModifyTime`，测试可注入。
    static func customSourceModelInfo(
        _ model: [String: SourceScalar],
        now: @autoclosure () -> Date = Date()
    ) -> [String: SourceScalar] {
        var model = model
        if model["enable"] == nil { model["enable"] = .int(1) }
        if (model["sourceType"]?.nonEmptyString) == nil { model["sourceType"] = .string("text") }
        if (model["lastModifyTime"]?.nonEmptyString) == nil {
            model["lastModifyTime"] = .string(String(Int(now().timeIntervalSince1970)))
        }
        let weight = model["weight"]?.intValue ?? 0
        model["weight"] = .int(weight <= 0 ? 1 : weight)

        model = upgradeModel211031(model)

        // 旧版单分类：动作配置直接平铺在 bookWorld / shudanList 下，而不是「分类名 → 配置」。
        for (key, defaultCategory) in [("bookWorld", "排行榜"), ("shudanList", "书单")] {
            if case .object(let dict)? = model[key], dict["requestInfo"] != nil {
                model[key] = .object([defaultCategory: .object(dict)])
            }
        }
        return model
    }

    /// `upgradeModel211031:`。
    static func upgradeModel211031(_ model: [String: SourceScalar]) -> [String: SourceScalar] {
        guard model["parserType"]?.stringValue == XBSParserType.dom.rawValue,
              compareVersions(model["miniAppVersion"]?.stringValue ?? "", upgradeBelowVersion) == .orderedAscending
        else { return model }

        var model = model
        model["miniAppVersion"] = .string(upgradedVersion)
        for (key, value) in model {
            guard case .object(let dict) = value else { continue }
            if XBSActionID(rawValue: key)?.isCategorized == true, dict["requestInfo"] == nil {
                model[key] = .object(dict.mapValues { category in
                    guard case .object(let config) = category else { return category }
                    return .object(upgradeConfig211031(config))
                })
            } else {
                model[key] = .object(upgradeConfig211031(dict))
            }
        }

        if case .object(var detail)? = model[XBSActionID.bookDetail.rawValue],
           detail["bookName"] != nil || detail["author"] != nil {
            // 新版详情接口不再允许覆盖书名和作者。
            detail["bookName"] = nil
            detail["author"] = nil
            model[XBSActionID.bookDetail.rawValue] = .object(detail)
        }

        if case .object(var content)? = model[XBSActionID.chapterContent.rawValue],
           let list = content["list"]?.nonEmptyString,
           let rule = content["content"]?.nonEmptyString,
           list.hasPrefix("//"), rule.hasPrefix("//"),
           !list.contains("|"), !list.contains("@js:"), !list.contains("@replace:") {
            content["content"] = .string(list + rule)
            content["list"] = nil
            if let parser = content["JSParser"]?.nonEmptyString {
                content["JSParser"] = .string(parser.replacingOccurrences(of: "result.response", with: "result.content"))
            }
            model[XBSActionID.chapterContent.rawValue] = .object(content)
        }
        return model
    }

    /// `upgradeConfig211031:`：动作字典顶层的字符串值替换旧前缀，旧键名改新键名（嵌套的 `moreKeys` 不动）。
    static func upgradeConfig211031(_ config: [String: SourceScalar]) -> [String: SourceScalar] {
        func upgraded(_ value: SourceScalar) -> SourceScalar {
            guard case .string(let text) = value else { return value }
            return .string(text
                .replacingOccurrences(of: "%@js", with: "@js:")
                .replacingOccurrences(of: "%@replace", with: "@replace:"))
        }
        var result: [String: SourceScalar] = [:]
        for (key, value) in config where renamedKeys[key] == nil {
            result[key] = upgraded(value)
        }
        // 旧键迁到新键再删除旧键：新旧并存时旧键的值覆盖新键。
        for (old, new) in renamedKeys {
            if let value = config[old] { result[new] = upgraded(value) }
        }
        return result
    }

    /// `-[LCCommonTool version:compare:]`：按 `.` 分段逐段比较整数，缺的段当 0。空版本最小。
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
