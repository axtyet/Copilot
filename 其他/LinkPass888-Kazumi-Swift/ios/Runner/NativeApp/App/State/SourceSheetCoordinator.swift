import SwiftUI

@MainActor
@Observable
final class SourceSheetCoordinator {
    static let shared = SourceSheetCoordinator()

    private(set) var controller: InfoController?
    var isPresented = false
    private(set) var onPlay: ((String, SearchItem) -> Void)?
    private(set) var onOpenRuleShop: (() -> Void)?

    private(set) var reopenSourcesBangumiID: Int?

    var shouldReopenSourcesOnReturn: Bool {
        get { reopenSourcesBangumiID != nil }
        set { if !newValue { reopenSourcesBangumiID = nil } }
    }

    private var cachedControllers: [Int: InfoController] = [:]
    private var cacheOrder: [Int] = []
    private let maxCachedControllers = 5

    func markFailedReturnToSources(bangumiID: Int) {
        reopenSourcesBangumiID = bangumiID
    }

    func clearFailedReturnToSources() {
        reopenSourcesBangumiID = nil
    }

    func consumeShouldReopenSourcesOnReturn(for bangumiID: Int) -> Bool {
        guard reopenSourcesBangumiID == bangumiID else { return false }
        reopenSourcesBangumiID = nil
        return true
    }

    func consumeShouldReopenSourcesOnReturn() -> Bool {
        let value = reopenSourcesBangumiID != nil
        reopenSourcesBangumiID = nil
        return value
    }

    func cacheController(_ controller: InfoController) {
        let id = controller.item.id
        cachedControllers[id] = controller
        cacheOrder.removeAll { $0 == id }
        cacheOrder.append(id)
        while cacheOrder.count > maxCachedControllers {
            let evicted = cacheOrder.removeFirst()
            cachedControllers.removeValue(forKey: evicted)
        }
    }

    func cachedController(for bangumiID: Int) -> InfoController? {
        guard let hit = cachedControllers[bangumiID] else { return nil }
        cacheOrder.removeAll { $0 == bangumiID }
        cacheOrder.append(bangumiID)
        return hit
    }

    private init() {}

    func present(
        controller: InfoController,
        onPlay: @escaping (String, SearchItem) -> Void,
        onOpenRuleShop: @escaping () -> Void
    ) {
        cacheController(controller)
        self.controller = controller
        self.onPlay = onPlay
        self.onOpenRuleShop = onOpenRuleShop
        reopenSourcesBangumiID = nil
        SheetTiming.markReady()
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }

    func clearIfNeeded() {
        guard !isPresented else { return }
        controller = nil
        onPlay = nil
        onOpenRuleShop = nil
    }
}
