//
//  ReadingStatsViewModel.swift
//  mtsk
//
//  个人阅读报告 ViewModel：支持近 7 天 / 近 30 天周期切换、大数字累计时长、今日/日均/连续阅读指标、
//  每日趋势柱状图总结，以及按「阅读方式 / 书籍」的时间分配占比。
//

import Foundation

@MainActor
final class ReadingStatsViewModel: ObservableObject {
    enum Period: Int, CaseIterable, Identifiable, Sendable {
        case sevenDays = 7
        case thirtyDays = 30

        var id: Int { rawValue }
        var dayCount: Int { rawValue }

        var title: String {
            switch self {
            case .sevenDays: return String(localized: "近 7 天")
            case .thirtyDays: return String(localized: "近 30 天")
            }
        }

        var cumulativeLabel: String {
            switch self {
            case .sevenDays: return String(localized: "近 7 天累计时长")
            case .thirtyDays: return String(localized: "近 30 天累计时长")
            }
        }
    }

    enum DistributionMode: Int, CaseIterable, Identifiable, Sendable {
        case method = 0
        case book = 1

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .method: return String(localized: "方式")
            case .book: return String(localized: "书籍")
            }
        }
    }

    /// 面向用户的阅读方式分类（在线文字与本地文字合并为「文字阅读」）。
    enum MethodCategory: String, CaseIterable, Identifiable, Sendable {
        case textReading
        case audiobook
        case readAloud
        case comic

        var id: String { rawValue }

        var title: String {
            switch self {
            case .textReading: return String(localized: "文字阅读")
            case .audiobook: return String(localized: "听书")
            case .readAloud: return String(localized: "朗读")
            case .comic: return String(localized: "漫画")
            }
        }

        var colorIndex: Int {
            switch self {
            case .textReading: return 0
            case .audiobook: return 1
            case .readAloud: return 2
            case .comic: return 3
            }
        }

        static func from(_ mediaType: ReadingMediaType) -> Self {
            switch mediaType {
            case .text, .local: return .textReading
            case .audiobook: return .audiobook
            case .readAloud: return .readAloud
            case .comic: return .comic
            }
        }
    }

    struct DayBar: Identifiable, Equatable, Sendable {
        let id: String
        let date: Date
        let seconds: Int
        let isToday: Bool
    }

    struct BookRanking: Identifiable, Equatable, Sendable {
        let bookID: String
        let mediaType: ReadingMediaType
        let mediaTypes: Set<ReadingMediaType>
        let title: String
        let seconds: Int
        var id: String { bookID }

        init(
            bookID: String,
            mediaType: ReadingMediaType,
            mediaTypes: Set<ReadingMediaType>? = nil,
            title: String,
            seconds: Int
        ) {
            self.bookID = bookID
            self.mediaType = mediaType
            let resolved = mediaTypes ?? [mediaType]
            self.mediaTypes = resolved.isEmpty ? [mediaType] : resolved
            self.seconds = seconds
            self.title = title
        }
    }

    struct DistributionSlice: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let seconds: Int
        let percentage: Int
        let colorIndex: Int
    }

    struct HeroDurationParts: Equatable, Sendable {
        let hours: Int
        let minutes: Int
    }

    @Published var selectedPeriod: Period = .sevenDays
    /// 当前页面数据实际对应的周期：只有查询成功后才更新，避免切换失败时出现「新周期标题 + 旧周期数据」。
    @Published private(set) var displayedPeriod: Period = .sevenDays
    @Published var selectedDistribution: DistributionMode = .method
    @Published private(set) var isLoading = false
    @Published private(set) var todaySeconds = 0
    @Published private(set) var weekSeconds = 0
    @Published private(set) var periodTotalSeconds = 0
    @Published private(set) var dailyAverageSeconds = 0
    @Published private(set) var streakDays = 0
    @Published private(set) var dateRangeText = ""
    @Published private(set) var dailyBars: [DayBar] = []
    @Published private(set) var topBooks: [BookRanking] = []
    @Published private(set) var methodDistribution: [DistributionSlice] = []
    @Published private(set) var bookDistribution: [DistributionSlice] = []
    @Published private(set) var trendSummaryText = ""
    @Published private(set) var failedRetryPeriod: Period?
    @Published var errorMessage: String?

    /// 「其他书籍」汇总槽位独立于前四本书的色板（0...3），避免与第 4 本撞色。
    static let otherBooksColorIndex = 4

    var activeDistribution: [DistributionSlice] {
        switch selectedDistribution {
        case .method: return methodDistribution
        case .book: return bookDistribution
        }
    }

    /// 连续天数往前看多久：够用又不会把整张表都扫一遍。
    private static let streakLookbackDays = 120
    private static let topBooksDisplayLimit = 4
    private static let topBooksQueryLimit = 5
    private static let weekdayLabels = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    private let repository: any ReadingStatsRepositoryProtocol
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private var loadRevision = 0

    init(
        repository: any ReadingStatsRepositoryProtocol,
        nowProvider: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.repository = repository
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    func selectPeriod(_ period: Period) async {
        guard selectedPeriod != period || displayedPeriod != period || dailyBars.count != period.dayCount else { return }
        selectedPeriod = period
        await load(targetPeriod: period)
    }

    func load() async {
        await load(targetPeriod: selectedPeriod)
    }

    func retryLastLoad() async {
        let target = failedRetryPeriod ?? selectedPeriod
        selectedPeriod = target
        await load(targetPeriod: target)
    }

    func dismissError() {
        errorMessage = nil
        failedRetryPeriod = nil
    }

    private func load(targetPeriod period: Period) async {
        loadRevision += 1
        let revision = loadRevision
        isLoading = true
        errorMessage = nil
        defer { if revision == loadRevision { isLoading = false } }

        let now = nowProvider()
        let todayStart = calendar.startOfDay(for: now)
        let days: [Date] = (0..<period.dayCount).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: todayStart)
        }
        let dayKeys = days.map { ReadingSessionTiming.dayKey(for: $0, calendar: calendar) }
        let sinceKey = calendar.date(byAdding: .day, value: -Self.streakLookbackDays, to: todayStart)
            .map { ReadingSessionTiming.dayKey(for: $0, calendar: calendar) }

        do {
            async let dailyTotalsTask = repository.fetchDailyTotals(dayKeys: dayKeys)
            async let mediaTotalsTask = repository.fetchMediaTotals(dayKeys: dayKeys)
            async let bookTotalsTask = repository.fetchBookTotals(dayKeys: dayKeys, limit: Self.topBooksQueryLimit)
            async let activeDayKeysTask = fetchActiveDayKeys(sinceKey: sinceKey)

            let totals = try await dailyTotalsTask
            let mediaTotals = try await mediaTotalsTask
            let bookTotals = try await bookTotalsTask
            let activeDayKeys = try await activeDayKeysTask
            guard revision == loadRevision else { return }

            let bars = zip(days, dayKeys).map { date, key in
                DayBar(id: key, date: date, seconds: totals[key] ?? 0, isToday: calendar.isDate(date, inSameDayAs: now))
            }
            let periodTotal = bars.reduce(0) { $0 + $1.seconds }
            let mergedBooks = Self.mergeBookTotals(bookTotals)

            displayedPeriod = period
            selectedPeriod = period
            failedRetryPeriod = nil
            errorMessage = nil
            dailyBars = bars
            todaySeconds = bars.last?.seconds ?? 0
            periodTotalSeconds = periodTotal
            if period == .sevenDays {
                weekSeconds = periodTotal
            } else {
                weekSeconds = bars.suffix(7).reduce(0) { $0 + $1.seconds }
            }
            dailyAverageSeconds = period.dayCount > 0
                ? Int((Double(periodTotal) / Double(period.dayCount)).rounded())
                : 0
            dateRangeText = Self.formattedDateRange(first: days.first, last: days.last, calendar: calendar)
            trendSummaryText = Self.makeTrendSummary(bars: bars, period: period, calendar: calendar)

            topBooks = mergedBooks.map {
                BookRanking(
                    bookID: $0.bookID,
                    mediaType: $0.mediaType,
                    mediaTypes: $0.mediaTypes,
                    title: $0.bookTitle,
                    seconds: $0.seconds
                )
            }
            methodDistribution = Self.buildMethodDistribution(from: mediaTotals)
            bookDistribution = Self.buildBookDistribution(
                bookTotals: mergedBooks,
                periodTotalSeconds: periodTotal
            )
            streakDays = ReadingSessionTiming.streakDays(activeDayKeys: activeDayKeys, today: now, calendar: calendar)
        } catch {
            guard revision == loadRevision, !Task.isCancelled else { return }
            selectedPeriod = displayedPeriod
            failedRetryPeriod = period
            errorMessage = String(localized: "加载阅读统计失败：\(error.localizedDescription)")
        }
    }

    private func fetchActiveDayKeys(sinceKey: String?) async throws -> Set<String> {
        guard let sinceKey else { return [] }
        return try await repository.fetchActiveDayKeys(sinceDayKey: sinceKey)
    }

    // MARK: - Pure Aggregation & Formatting Helpers

    static func buildMethodDistribution(from mediaTotals: [ReadingMediaType: Int]) -> [DistributionSlice] {
        var bucketSeconds: [MethodCategory: Int] = [:]
        for (mediaType, seconds) in mediaTotals where seconds > 0 {
            let category = MethodCategory.from(mediaType)
            bucketSeconds[category, default: 0] += seconds
        }
        let ordered = MethodCategory.allCases.compactMap { category -> (MethodCategory, Int)? in
            guard let seconds = bucketSeconds[category], seconds > 0 else { return nil }
            return (category, seconds)
        }.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.colorIndex < rhs.0.colorIndex
        }
        let percentages = allocatePercentages(ordered.map(\.1))
        return zip(ordered, percentages).map { entry, pct in
            DistributionSlice(
                id: "method.\(entry.0.rawValue)",
                title: entry.0.title,
                subtitle: nil,
                seconds: entry.1,
                percentage: pct,
                colorIndex: entry.0.colorIndex
            )
        }
    }

    /// 按稳定 `bookID` 合并可能重复的跨媒介记录，保证每本书只出现一次并按总时长降序排列。
    static func mergeBookTotals(_ bookTotals: [ReadingStatsBookTotal]) -> [ReadingStatsBookTotal] {
        struct Bucket {
            let firstIndex: Int
            var bookTitle: String
            var seconds: Int
            var dominantMediaType: ReadingMediaType
            var mediaSeconds: [ReadingMediaType: Int]
            var mediaTypes: Set<ReadingMediaType>
        }

        let mediaOrder = Dictionary(uniqueKeysWithValues: ReadingMediaType.allCases.enumerated().map { ($1, $0) })
        var buckets: [String: Bucket] = [:]

        for (index, item) in bookTotals.enumerated() where item.seconds > 0 {
            if var existing = buckets[item.bookID] {
                existing.seconds += item.seconds
                existing.mediaTypes.formUnion(item.mediaTypes)
                existing.mediaSeconds[item.mediaType, default: 0] += item.seconds
                let trimmedNew = item.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedOld = existing.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedOld.isEmpty && !trimmedNew.isEmpty {
                    existing.bookTitle = item.bookTitle
                }
                if let dominant = existing.mediaSeconds.max(by: { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value < rhs.value }
                    return (mediaOrder[lhs.key] ?? Int.max) > (mediaOrder[rhs.key] ?? Int.max)
                }) {
                    existing.dominantMediaType = dominant.key
                }
                buckets[item.bookID] = existing
            } else {
                buckets[item.bookID] = Bucket(
                    firstIndex: index,
                    bookTitle: item.bookTitle,
                    seconds: item.seconds,
                    dominantMediaType: item.mediaType,
                    mediaSeconds: [item.mediaType: item.seconds],
                    mediaTypes: item.mediaTypes
                )
            }
        }

        return buckets
            .sorted { lhs, rhs in
                if lhs.value.seconds != rhs.value.seconds {
                    return lhs.value.seconds > rhs.value.seconds
                }
                return lhs.value.firstIndex < rhs.value.firstIndex
            }
            .map { bookID, bucket in
                ReadingStatsBookTotal(
                    bookID: bookID,
                    bookTitle: bucket.bookTitle,
                    mediaType: bucket.dominantMediaType,
                    mediaTypes: bucket.mediaTypes,
                    seconds: bucket.seconds
                )
            }
    }

    static func buildBookDistribution(
        bookTotals: [ReadingStatsBookTotal],
        periodTotalSeconds: Int
    ) -> [DistributionSlice] {
        let positiveBooks = mergeBookTotals(bookTotals)
        guard !positiveBooks.isEmpty else { return [] }

        let primary = Array(positiveBooks.prefix(topBooksDisplayLimit))
        let primarySum = primary.reduce(0) { $0 + $1.seconds }
        let effectiveTotal = max(periodTotalSeconds, primarySum)
        let otherSeconds = max(0, effectiveTotal - primarySum)

        var rawItems: [(id: String, title: String, subtitle: String?, seconds: Int, colorIndex: Int)] = primary.enumerated().map { index, book in
            (
                id: "book.\(book.bookID)",
                title: book.bookTitle,
                subtitle: bookSubtitle(for: book.mediaTypes, dominant: book.mediaType),
                seconds: book.seconds,
                colorIndex: index
            )
        }
        if otherSeconds > 0 {
            rawItems.append((
                id: "book.__others__",
                title: String(localized: "其他书籍"),
                subtitle: nil,
                seconds: otherSeconds,
                colorIndex: otherBooksColorIndex
            ))
        }

        let percentages = allocatePercentages(rawItems.map(\.seconds))
        return zip(rawItems, percentages).map { item, pct in
            DistributionSlice(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                seconds: item.seconds,
                percentage: pct,
                colorIndex: item.colorIndex
            )
        }
    }

    private static func bookSubtitle(for mediaTypes: Set<ReadingMediaType>, dominant: ReadingMediaType) -> String {
        let categories = Set(mediaTypes.map(MethodCategory.from))
        if categories.count > 1 {
            return String(localized: "多种方式")
        }
        return MethodCategory.from(dominant).title
    }

    /// 最大余数法分配整数百分比，保证各项总和精确为 100 且任一正值项至少 1%。
    static func allocatePercentages(_ values: [Int]) -> [Int] {
        let total = values.reduce(0, +)
        guard total > 0 else { return Array(repeating: 0, count: values.count) }
        let exact = values.map { Double($0) * 100.0 / Double(total) }
        var floors = exact.map { Int(floor($0)) }
        var remainder = 100 - floors.reduce(0, +)
        let order = exact.enumerated()
            .sorted { lhs, rhs in
                let fracL = lhs.element - floor(lhs.element)
                let fracR = rhs.element - floor(rhs.element)
                if abs(fracL - fracR) > 1e-9 { return fracL > fracR }
                return values[lhs.offset] > values[rhs.offset]
            }
            .map(\.offset)
        var cursor = 0
        while remainder > 0, !order.isEmpty {
            floors[order[cursor % order.count]] += 1
            remainder -= 1
            cursor += 1
        }
        // 确保极小正占比不会显示成 0%（从最大项借 1%）。
        for idx in values.indices where values[idx] > 0 && floors[idx] == 0 {
            if let donor = floors.indices.max(by: { floors[$0] < floors[$1] }), floors[donor] > 1 {
                floors[donor] -= 1
                floors[idx] = 1
            }
        }
        return floors
    }

    static func makeTrendSummary(
        bars: [DayBar],
        period: Period,
        calendar: Calendar = .current
    ) -> String {
        let activeDays = bars.filter { $0.seconds > 0 }.count
        guard activeDays > 0,
              let peak = bars.max(by: { lhs, rhs in
                  if lhs.seconds != rhs.seconds { return lhs.seconds < rhs.seconds }
                  return lhs.date < rhs.date
              }),
              peak.seconds > 0 else {
            return String(localized: "\(period.title)还没有阅读记录，打开一本书读一读就会出现在这里。")
        }
        let peakLabel: String
        if peak.isToday {
            peakLabel = String(localized: "今天")
        } else if period == .sevenDays {
            let weekday = calendar.component(.weekday, from: peak.date)
            peakLabel = weekdayLabels[(max(1, min(weekday, 7))) - 1]
        } else {
            peakLabel = shortMonthDay(peak.date, calendar: calendar)
        }
        return String(localized: "\(period.title)读了 \(activeDays) 天，\(peakLabel)阅读时间最长（\(formattedCompactDuration(peak.seconds))）。")
    }

    static func shortMonthDay(_ date: Date, calendar: Calendar = .current) -> String {
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        return "\(month)/\(day)"
    }

    static func formattedDateRange(first: Date?, last: Date?, calendar: Calendar = .current) -> String {
        guard let first, let last else { return "" }
        return "\(shortMonthDay(first, calendar: calendar)) – \(shortMonthDay(last, calendar: calendar))"
    }

    static func heroDurationParts(_ seconds: Int) -> HeroDurationParts {
        guard seconds > 0 else { return HeroDurationParts(hours: 0, minutes: 0) }
        let hours = seconds / 3600
        let remainderMinutes = (seconds % 3600) / 60
        if hours > 0 {
            return HeroDurationParts(hours: hours, minutes: remainderMinutes)
        }
        return HeroDurationParts(hours: 0, minutes: max(1, remainderMinutes))
    }

    static func formattedDuration(_ seconds: Int) -> String {
        guard seconds > 0 else { return String(localized: "0 分钟") }
        let hours = seconds / 3600
        let remainderMinutes = (seconds % 3600) / 60
        if hours > 0 {
            return String(localized: "\(hours) 小时 \(remainderMinutes) 分钟")
        }
        let minutes = max(1, remainderMinutes)
        return String(localized: "\(minutes) 分钟")
    }

    static func formattedCompactDuration(_ seconds: Int) -> String {
        guard seconds > 0 else { return String(localized: "0 分钟") }
        let hours = seconds / 3600
        let remainderMinutes = (seconds % 3600) / 60
        if hours > 0 {
            if remainderMinutes == 0 {
                return String(localized: "\(hours) 小时")
            }
            return String(localized: "\(hours) 时 \(remainderMinutes) 分")
        }
        let minutes = max(1, remainderMinutes)
        return String(localized: "\(minutes) 分钟")
    }
}
