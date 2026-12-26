//
//  TextMatchNormalizer.swift
//  mtsk
//
//  文本匹配用的归一规则：搜索比较、搜索去重、书名/作者匹配共用同一份实现，
//  避免各层对「绝 / 絕」、全角半角、大小写的判断不一致。
//

import Foundation

enum TextMatchNormalizer {
    /// 同一文本在进度刷新、去重和界面行里会被反复归一；词典短语匹配逐字回溯，缓存结果避免重复开销。
    private static let canonicalCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4_096
        return cache
    }()

    private static let matchKeyCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4_096
        return cache
    }()

    /// 搜索比较键：繁转简后折叠大小写与变音符，去掉空白。
    static func canonical(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let key = text as NSString
        if let cached = canonicalCache.object(forKey: key) {
            return cached as String
        }
        let value = ChineseConverter.traditionalToSimplified(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        canonicalCache.setObject(value as NSString, forKey: key)
        return value
    }

    /// 书名/作者匹配键：繁转简、全角转半角后只保留字母和数字。
    /// 换源、目录与章节定位、封面匹配、阅读过滤范围共用（原 `normalizedBookMatchText`）。
    static func matchKey(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        let key = text as NSString
        if let cached = matchKeyCache.object(forKey: key) {
            return cached as String
        }
        let simplified = ChineseConverter.traditionalToSimplified(text)
        let value = String((simplified.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? simplified)
            .lowercased()
            .filter { character in
                character.isLetter || character.isNumber
            })
        matchKeyCache.setObject(value as NSString, forKey: key)
        return value
    }
}
