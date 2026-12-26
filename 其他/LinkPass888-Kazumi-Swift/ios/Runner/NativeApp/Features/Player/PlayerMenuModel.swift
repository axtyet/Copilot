import Foundation

@MainActor
@Observable
final class PlayerSleepTimerStore {
    static let shared = PlayerSleepTimerStore()

    private(set) var end: Date?
    private(set) var chosenMinutes: Int?
    private var task: Task<Void, Never>?
    private var generation = 0
    private var activeHandlerID: ObjectIdentifier?
    private var onExpire: (@MainActor () async -> Void)?

    private init() {}

    func register(owner: PlayerMenuModel, onExpire: @escaping @MainActor () async -> Void) {
        activeHandlerID = ObjectIdentifier(owner)
        self.onExpire = onExpire
    }

    func unregister(owner: PlayerMenuModel) {
        guard activeHandlerID == ObjectIdentifier(owner) else { return }
        activeHandlerID = nil
        onExpire = nil
    }

    func start(minutes: Int) {
        task?.cancel()
        let seconds = Double(minutes * 60)
        generation &+= 1
        let currentGeneration = generation
        end = Date().addingTimeInterval(seconds)
        chosenMinutes = minutes
        task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self.generation == currentGeneration else { return }
            self.end = nil
            self.chosenMinutes = nil
            self.task = nil
            await self.onExpire?()
        }
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        end = nil
        chosenMinutes = nil
    }
}

@MainActor
@Observable
final class PlayerMenuModel {
    var menuOpen = false
    var menuOpenedAt = Date()
    var probeSawMenu = false
    var probeLastSeen = Date()
    var hideGeneration = 0
    var activeSheet: PlayerSheet?
    var mediaURLCopied = false
    var mediaURLCopiedSerial = 0
    var sleepTimerEnd: Date? { PlayerSleepTimerStore.shared.end }
    var sleepTimerChosenMinutes: Int? { PlayerSleepTimerStore.shared.chosenMinutes }
    var isPlayerScreenOnScreen = false
    var playerSourceController: InfoController?
    var openRuleShopAfterSourceSheet = false
}
