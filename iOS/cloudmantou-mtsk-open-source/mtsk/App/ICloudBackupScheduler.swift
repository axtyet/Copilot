import Foundation
import BackgroundTasks

@MainActor
final class ICloudBackupScheduler {
    static let shared = ICloudBackupScheduler()
    static let taskIdentifier = "com.mantou.mtsk.icloud.backup"
    private var registered = false
    private init() {}

    func register(controller: ICloudBackupController) {
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { task in
            Task { @MainActor in
                self.schedule()
                let work = Task { @MainActor in
                    let success = await controller.automaticBackupIfNeeded()
                    task.setTaskCompleted(success: success && !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
        schedule()
    }

    func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: ICloudBackupController.automaticKey) else { return }
        let hours = min(168, max(1, ICloudBackupController.intervalHours(in: defaults)))
        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(hours * 3600))
        do { try BGTaskScheduler.shared.submit(request) }
        catch { NSLog("iCloud backup background scheduling unavailable: %@", error.localizedDescription) }
    }
}
