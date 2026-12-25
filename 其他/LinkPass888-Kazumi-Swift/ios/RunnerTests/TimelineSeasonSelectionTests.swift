import Foundation
import Testing
@testable import Runner

@MainActor
struct TimelineSeasonSelectionTests {
    private typealias Days = [[BangumiItem]]
    private let history = Date(timeIntervalSince1970: 978_350_400) // 2001 年的季度

    private func days(_ id: Int) -> Days {
        [[BangumiItem(id: id, name: "test", nameCn: "测试")]] + Array(repeating: [], count: 6)
    }

    private func ids(_ controller: TimelineController) -> [Int] {
        controller.bangumiCalendar.flatMap { $0.map(\.id) }
    }

    // 所有请求由测试放行；尤其不让 Task.cancel() 自动恢复旧请求，模拟迟到的非协作响应。
    @MainActor private final class Gate {
        private var entered = false
        private var released = false
        private var waiter: CheckedContinuation<Void, Never>?

        func pause() async {
            entered = true
            guard !released else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func waitForEntry() async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while !entered && clock.now < deadline { await Task.yield() }
            // 超时只用来使回归明确失败，正常路径靠 entered 同步，不靠睡眠猜调度顺序。
            try #require(entered)
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }

    private func sources(network: @escaping @MainActor (Date) async -> Days) -> TimelineController.Sources {
        .init(cached: { _ in nil }, network: network, airTimes: { _ in },
              aniList: { _ in }, merge: { grouped, _, _ in grouped })
    }

    @Test("当季 → 往季 → 同一个当季：旧结果既不能盖列表，也不能提前结束新的加载")
    func returnToSameSeasonWithPreviousLoadInFlight() async throws {
        let first = Gate(), last = Gate()
        defer { first.release(); last.release() }
        let current = Date()
        var currentVisits = 0
        let controller = TimelineController(sources: sources { date in
            if date == history { return days(202) }
            currentVisits += 1
            if currentVisits == 1 { await first.pause(); return days(101) }
            await last.pause()
            return days(303)
        })

        let old = controller.selectSeason(current)
        try await first.waitForEntry()
        let middle = controller.selectSeason(history)
        #expect(controller.selectedDate == history) // 点击同步生效，不等服务端。
        await middle.value
        #expect(ids(controller) == [202])
        let newest = controller.selectSeason(current)
        #expect(controller.selectedDate == current)
        #expect(ids(controller).isEmpty)
        controller.loadIfNeeded(collectTypes: [:]) // 重新出现不另选今天或另发一份。
        try await last.waitForEntry()
        first.release()
        await old.value
        #expect(controller.isLoading)
        #expect(!controller.isTimeOut)
        #expect(ids(controller).isEmpty)
        last.release()
        await newest.value
        #expect(!controller.isLoading)
        #expect(ids(controller) == [303])
        #expect(currentVisits == 2)
    }

    @Test("迟到的磁盘缓存、条目合并及播出时刻补全不能把旧季写回来", arguments: [Stage.cache, .merge, .airTime, .aniList])
    func ignoresStaleStages(_ stage: Stage) async throws {
        let stale = Gate()
        defer { stale.release() }
        let current = Date()
        var deps = sources { date in date == history ? days(111) : days(222) }
        deps.cached = { date in
            guard date == history, stage == .cache else { return nil }
            await stale.pause()
            return days(110)
        }
        deps.merge = { grouped, _, _ in
            if stage == .merge && grouped.joined().contains(where: { $0.id == 111 }) { await stale.pause() }
            return grouped
        }
        deps.airTimes = { date in if stage == .airTime && date == history { await stale.pause() } }
        deps.aniList = { ids in if stage == .aniList && ids.contains(111) { await stale.pause() } }
        let controller = TimelineController(sources: deps)
        let old = controller.selectSeason(history)
        try await stale.waitForEntry()
        await controller.selectSeason(current).value
        #expect(ids(controller) == [222])
        stale.release()
        await old.value
        #expect(controller.selectedDate == current)
        #expect(ids(controller) == [222])
        #expect(!controller.isTimeOut)
    }

    enum Stage: Equatable, Sendable { case cache, merge, airTime, aniList }

    @Test("无数据可在同一季重试；已有同季列表时刷新失败仍保留列表")
    func retriesAndKeepsLastUsableList() async {
        var calls = 0
        let controller = TimelineController(sources: sources { _ in
            calls += 1
            return calls == 2 ? days(777) : Array(repeating: [], count: 7)
        })
        await controller.loadSeason(history)
        #expect(controller.isTimeOut)
        #expect(!controller.isLoading)
        let retry = controller.selectSeason(controller.selectedDate)
        #expect(!controller.isTimeOut)
        await retry.value
        #expect(ids(controller) == [777])
        await controller.loadSeason() // 下拉刷新不重置到今天。
        #expect(controller.selectedDate == history)
        #expect(ids(controller) == [777])
        #expect(!controller.isTimeOut)
        #expect(calls == 3)
    }

    @Test("手动补番仅在本季合入；往季官方条目不消失，手改星期也保留")
    func extrasFollowSelectedSeasonWithoutChangingRecords() async throws {
        let suite = "TimelineSeasonSelectionTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BangumiTimelineStore(defaults: defaults)
        func item(_ id: Int) -> BangumiItem { BangumiItem(id: id, name: "fixture", nameCn: "测试") }
        let extra = item(1_900_001), customExtra = item(1_900_002)
        let overlap = item(1_900_003), officialMoved = item(1_900_004)
        store.setShowInTimeline(true, for: extra.id, weekday: 3)
        store.setShowInTimeline(true, for: customExtra.id, weekday: 2)
        store.setWeekday(4, for: customExtra.id)
        store.setShowInTimeline(true, for: overlap.id, weekday: 7)
        store.setWeekday(5, for: officialMoved.id)
        let types: [Int: CollectType] = [extra.id: .watching, customExtra.id: .watching, overlap.id: .watching]
        let current = Date()
        let currentDays: Days = [[officialMoved]] + Array(repeating: [], count: 6)
        let pastDays: Days = [[], [overlap, officialMoved], [], [], [], [], []]
        var lookupIDs: [Int] = []
        var deps = sources { date in date == history ? pastDays : currentDays }
        deps.cached = { date in date == history ? pastDays : currentDays }
        deps.merge = { grouped, types, includeAdditions in
            await TimelineController.mergeCustomEntries(
                into: grouped, collectTypes: types, includeManualAdditions: includeAdditions,
                store: store, cachedItem: { id in
                    lookupIDs.append(id)
                    return item(id) // 本地夹具使本用例绝不会发详情网络请求。
                }
            )
        }
        let controller = TimelineController(sources: deps)
        @MainActor func column(_ id: Int) -> Int? {
            controller.bangumiCalendar.firstIndex { $0.contains { $0.id == id } }.map { $0 + 1 }
        }

        await controller.loadSeason(current, collectTypes: types)
        #expect(column(extra.id) == 3)
        #expect(column(customExtra.id) == 4)
        #expect(column(overlap.id) == 7)
        #expect(column(officialMoved.id) == 5)
        let beforeHistory = lookupIDs

        await controller.loadSeason(history, collectTypes: types)
        #expect(ids(controller).sorted() == [overlap.id, officialMoved.id]) // 官方同 ID 只有一份。
        #expect(column(overlap.id) == 2) // 仅打开「展示」不覆盖官方分组。
        #expect(column(officialMoved.id) == 5)
        store.setWeekday(6, for: extra.id)
        if let refresh = controller.refreshCustomEntries(collectTypes: types) { await refresh.value }
        await controller.loadSeason(collectTypes: types) // 下拉刷新仍是往季。
        #expect(ids(controller).sorted() == [overlap.id, officialMoved.id])
        #expect(lookupIDs == beforeHistory) // 缓存、网络和补时刻都不能偷偷取往季额外条目。

        await controller.loadSeason(current, collectTypes: types)
        #expect(column(extra.id) == 6)
        #expect(column(customExtra.id) == 4)
        #expect(column(overlap.id) == 7)
        #expect(ids(controller).sorted() == [extra.id, customExtra.id, overlap.id, officialMoved.id])
        #expect(BangumiTimelineStore(defaults: defaults).entry(for: extra.id)?.showInTimeline == true)
    }
}
