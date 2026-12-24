//
//  OfficialListeningQuotaStore.swift
//  mtsk
//
//  官方听书模型（OfficialTTSConfig）每日试听额度管理。
//  - 非 Pro 用户每天限试听 30 分钟（1800 秒），按自然日重置。
//  - 同时持久化至 UserDefaults 与 Keychain 镜像，避免重装清空额度。
//  - 记录最近一次观察到的自然日键，系统时间回拨时不重置当日已用额度。
//

import Combine
import Foundation

@MainActor
final class OfficialListeningQuotaStore: ObservableObject {
    static let shared = OfficialListeningQuotaStore()
    static let defaultDailyLimitSeconds: TimeInterval = 30 * 60
    static let defaultsKey = "com.mtsk.speech.official_listening_quota.v1"

    struct Record: Codable, Equatable, Sendable {
        var dayKey: String
        var usedSeconds: TimeInterval
        var lastWallTimestamp: TimeInterval
    }

    @Published private(set) var usedSecondsToday: TimeInterval = 0
    @Published private(set) var currentDayKey: String

    let dailyLimitSeconds: TimeInterval
    private let defaults: UserDefaults
    private let secureStore: (any SecureCredentialStoring)?
    private let keychainAccount: String
    private let calendar: Calendar
    private let nowProvider: () -> Date
    private var lastPersistedUsedSeconds: TimeInterval = 0
    private var record: Record

    init(
        dailyLimitSeconds: TimeInterval = OfficialListeningQuotaStore.defaultDailyLimitSeconds,
        defaults: UserDefaults = .standard,
        secureStore: (any SecureCredentialStoring)? = KeychainCredentialStore.shared,
        keychainAccount: String = SensitiveCredentialAccount.officialListeningQuota.rawValue,
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.dailyLimitSeconds = max(dailyLimitSeconds, 0)
        self.defaults = defaults
        self.secureStore = secureStore
        self.keychainAccount = keychainAccount
        self.calendar = calendar
        self.nowProvider = now

        let currentDate = now()
        let todayKey = Self.dayKey(for: currentDate, calendar: calendar)
        let loaded = Self.loadBestRecord(
            defaults: defaults,
            secureStore: secureStore,
            keychainAccount: keychainAccount
        )
        let initial = Self.reconcile(loaded: loaded, todayKey: todayKey, now: currentDate)
        self.record = initial
        self.currentDayKey = initial.dayKey
        self.usedSecondsToday = initial.usedSeconds
        self.lastPersistedUsedSeconds = initial.usedSeconds
    }

    // MARK: - Queries

    func refreshIfNeeded(at date: Date? = nil) {
        let currentDate = date ?? nowProvider()
        let todayKey = Self.dayKey(for: currentDate, calendar: calendar)
        if todayKey > record.dayKey {
            record = Record(
                dayKey: todayKey,
                usedSeconds: 0,
                lastWallTimestamp: currentDate.timeIntervalSince1970
            )
            currentDayKey = todayKey
            usedSecondsToday = 0
            lastPersistedUsedSeconds = 0
            persist(record)
        } else if todayKey == record.dayKey,
                  currentDate.timeIntervalSince1970 > record.lastWallTimestamp {
            record.lastWallTimestamp = currentDate.timeIntervalSince1970
        }
    }

    func remainingSeconds(at date: Date? = nil) -> TimeInterval {
        refreshIfNeeded(at: date)
        return max(dailyLimitSeconds - record.usedSeconds, 0)
    }

    func isExhausted(at date: Date? = nil) -> Bool {
        remainingSeconds(at: date) <= 0
    }

    func nextResetDate(from date: Date? = nil) -> Date {
        let currentDate = date ?? nowProvider()
        let startOfToday = calendar.startOfDay(for: currentDate)
        return calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(24 * 60 * 60)
    }

    func remainingMinutesRoundedUp(at date: Date? = nil) -> Int {
        let remaining = remainingSeconds(at: date)
        guard remaining > 0 else { return 0 }
        return max(1, Int(ceil(remaining / 60.0)))
    }

    func remainingSummaryText(at date: Date? = nil) -> String {
        let remaining = remainingSeconds(at: date)
        guard remaining > 0 else {
            return String(localized: "今日 30 分钟试听已用完，明日 0 点恢复")
        }
        if remaining < 60 {
            return String(localized: "今日试听剩余不足 1 分钟")
        }
        let minutes = remainingMinutesRoundedUp(at: date)
        return String(localized: "今日试听剩余 \(minutes) 分钟")
    }

    /// 预取窗口收缩：剩余额度不足时避免后台提前合成大量官方音频。
    func recommendedPrefetchSegmentLimit(
        unlimited: Bool,
        defaultLimit: Int,
        at date: Date? = nil
    ) -> Int {
        guard !unlimited else { return defaultLimit }
        let remaining = remainingSeconds(at: date)
        if remaining <= 0 { return 0 }
        if remaining < 60 { return min(1, defaultLimit) }
        if remaining < 180 { return min(2, defaultLimit) }
        return defaultLimit
    }

    // MARK: - Accounting

    /// 累计官方模型真实听书时长（秒）。
    /// 返回本次记账后是否已耗尽今日额度。
    @discardableResult
    func recordListening(
        seconds: TimeInterval,
        at date: Date? = nil,
        persistImmediately: Bool = false
    ) -> Bool {
        let currentDate = date ?? nowProvider()
        refreshIfNeeded(at: currentDate)
        guard seconds.isFinite, seconds > 0 else {
            return isExhausted(at: currentDate)
        }
        let clamped = min(record.usedSeconds + seconds, dailyLimitSeconds)
        if clamped != record.usedSeconds {
            record.usedSeconds = clamped
            usedSecondsToday = clamped
        }
        record.lastWallTimestamp = max(record.lastWallTimestamp, currentDate.timeIntervalSince1970)
        let exhausted = clamped >= dailyLimitSeconds
        if persistImmediately || exhausted || (clamped - lastPersistedUsedSeconds) >= 5.0 {
            persist(record)
            lastPersistedUsedSeconds = clamped
        }
        return exhausted
    }

    func flush() {
        guard record.usedSeconds != lastPersistedUsedSeconds else { return }
        persist(record)
        lastPersistedUsedSeconds = record.usedSeconds
    }

    func resetForTesting(at date: Date? = nil) {
        let currentDate = date ?? nowProvider()
        let todayKey = Self.dayKey(for: currentDate, calendar: calendar)
        record = Record(
            dayKey: todayKey,
            usedSeconds: 0,
            lastWallTimestamp: currentDate.timeIntervalSince1970
        )
        currentDayKey = todayKey
        usedSecondsToday = 0
        lastPersistedUsedSeconds = 0
        defaults.removeObject(forKey: Self.defaultsKey)
        _ = secureStore?.remove(account: keychainAccount)
    }

    // MARK: - Persistence & Day Key

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func reconcile(loaded: Record?, todayKey: String, now: Date) -> Record {
        guard let loaded else {
            return Record(dayKey: todayKey, usedSeconds: 0, lastWallTimestamp: now.timeIntervalSince1970)
        }
        if todayKey > loaded.dayKey {
            return Record(dayKey: todayKey, usedSeconds: 0, lastWallTimestamp: now.timeIntervalSince1970)
        }
        // todayKey <= loaded.dayKey：同一天或系统时间被回拨，绝不清空已用额度。
        return Record(
            dayKey: loaded.dayKey,
            usedSeconds: max(loaded.usedSeconds, 0),
            lastWallTimestamp: max(loaded.lastWallTimestamp, now.timeIntervalSince1970)
        )
    }

    private static func loadBestRecord(
        defaults: UserDefaults,
        secureStore: (any SecureCredentialStoring)?,
        keychainAccount: String
    ) -> Record? {
        let fromDefaults = defaults.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        let fromKeychain = secureStore?.data(for: keychainAccount)
            .flatMap { try? JSONDecoder().decode(Record.self, from: $0) }

        switch (fromDefaults, fromKeychain) {
        case (nil, nil):
            return nil
        case (let lhs?, nil):
            return lhs
        case (nil, let rhs?):
            return rhs
        case (let lhs?, let rhs?):
            if lhs.dayKey != rhs.dayKey {
                return lhs.dayKey > rhs.dayKey ? lhs : rhs
            }
            return lhs.usedSeconds >= rhs.usedSeconds ? lhs : rhs
        }
    }

    private func persist(_ record: Record) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
        _ = secureStore?.save(
            data,
            for: keychainAccount,
            accessibility: .afterFirstUnlockThisDeviceOnly
        )
    }
}
