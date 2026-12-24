//
//  SearchHistoryUseCases.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import Foundation

private enum SearchHistoryConstants {
    static let key = "mtsk.search.history"
    static let maxCount = 20
}

struct FetchSearchHistoryUseCase: @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func execute() -> [SearchHistoryItem] {
        let values = defaults.stringArray(forKey: SearchHistoryConstants.key) ?? []
        var seen = Set<String>()
        return values.compactMap { keyword in
            let normalized = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty, seen.insert(normalized).inserted else {
                return nil
            }
            return SearchHistoryItem(keyword: keyword)
        }
    }
}

struct SaveSearchHistoryUseCase {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func save(keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        var values = defaults.stringArray(forKey: SearchHistoryConstants.key) ?? []
        values.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        values.insert(trimmed, at: 0)
        if values.count > SearchHistoryConstants.maxCount {
            values = Array(values.prefix(SearchHistoryConstants.maxCount))
        }
        defaults.set(values, forKey: SearchHistoryConstants.key)
    }

    func remove(keyword: String) {
        var values = defaults.stringArray(forKey: SearchHistoryConstants.key) ?? []
        values.removeAll { $0.caseInsensitiveCompare(keyword) == .orderedSame }
        defaults.set(values, forKey: SearchHistoryConstants.key)
    }

    func clear() {
        defaults.removeObject(forKey: SearchHistoryConstants.key)
    }
}
