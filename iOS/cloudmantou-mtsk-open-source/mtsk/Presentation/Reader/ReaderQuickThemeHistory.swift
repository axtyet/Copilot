import Foundation

/// 阅读器快捷设置主题条的「最近使用」记录。
/// 主题条展示最近使用过的壁纸主题（最多 8 个），不足时用默认五张壁纸按默认顺序补齐：
/// 用过的按最近使用倒序在前，未使用过的默认壁纸排在后面。
enum ReaderQuickThemeHistory {
    /// UserDefaults 键：最近使用过的主题存储索引（按最近使用倒序，只存索引，读取时再按可用主题过滤）。
    static let defaultsKey = "reader.quickThemes.recentlyUsed"
    /// 默认五张壁纸：羊皮纸、白色、护眼绿、舒适、纹理。
    static let defaultShortcutIndexes = [3, 0, 1, 9, 8]
    /// 滑动区域最多支持的最近使用主题数。
    static let maximumShortcutCount = 8
    /// 记录上限，避免无限增长；只影响存储，不影响快捷条最多 8 项的展示。
    private static let maximumStoredCount = 32

    /// 返回约 5～8 项的快捷壁纸顺序：最近使用的主题在前（最多 8 个），
    /// 不足 8 个时按默认顺序补入未见过的默认五张壁纸。
    static func orderedShortcutIndexes(
        from defaults: UserDefaults = .standard,
        availableIndexes: Set<Int>? = nil,
        candidates: [Int] = defaultShortcutIndexes
    ) -> [Int] {
        let recent = storedIndexes(from: defaults)
        var seen = Set<Int>()
        var ordered: [Int] = []
        func appendIfAvailable(_ index: Int) {
            guard ordered.count < maximumShortcutCount else { return }
            guard availableIndexes?.contains(index) ?? true else { return }
            if seen.insert(index).inserted { ordered.append(index) }
        }
        for index in recent {
            guard ordered.count < maximumShortcutCount else { break }
            appendIfAvailable(index)
        }
        for index in candidates {
            guard ordered.count < maximumShortcutCount else { break }
            appendIfAvailable(index)
        }
        return ordered
    }

    /// 记录一次壁纸使用：把对应索引移到最前，已存在则去重。
    static func recordUse(ofStorageIndex index: Int, in defaults: UserDefaults = .standard) {
        var recent = storedIndexes(from: defaults)
        recent.removeAll { $0 == index }
        recent.insert(index, at: 0)
        if recent.count > maximumStoredCount {
            recent.removeLast(recent.count - maximumStoredCount)
        }
        defaults.set(recent, forKey: defaultsKey)
    }

    private static func storedIndexes(from defaults: UserDefaults) -> [Int] {
        (defaults.array(forKey: defaultsKey) ?? []).compactMap { ($0 as? NSNumber)?.intValue }
    }
}
