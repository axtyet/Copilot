import Combine
import AppKit
import SwiftUI

extension Notification.Name {
    static let appPortsCompanionRouteDidChange = Notification.Name("AppPorts.companionRouteDidChange")
}

@MainActor
final class PendingCompanionRouteStore {
    static let shared = PendingCompanionRouteStore()

    enum Route {
        case unlock(RegisteredExternalDrive, [ContainerMountRecord])
        case tasks
    }

    private var pending: Route?

    func enqueue(_ route: Route) {
        pending = route
        NotificationCenter.default.post(name: .appPortsCompanionRouteDidChange, object: nil)
    }

    func consume() -> Route? {
        defer { pending = nil }
        return pending
    }
}

struct CompanionDrive: Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case offline, online, ejecting, paused(PhysicalDiskState, UUID), imagePaused

        var retryID: UUID? {
            if case .paused(.online, let id) = self { return id }
            return nil
        }

        var canEject: Bool { self == .online || retryID != nil }
    }

    let drive: RegisteredExternalDrive
    let state: State
    var space: StorageSpaceSnapshot?
    var locked: [ContainerMountRecord] = []
    var id: String { drive.id }
    var needsAttention: Bool {
        switch state {
        case .offline, .ejecting:
            return false
        case .online:
            return !locked.isEmpty
        case .paused, .imagePaused:
            return true
        }
    }

    static func matches(_ drive: RegisteredExternalDrive, mountedUUID: String?) -> Bool {
        guard let uuid = drive.volumeUUID else { return true }
        return mountedUUID?.uppercased() == uuid.uppercased()
    }

    static func isMounted(_ drive: RegisteredExternalDrive) -> Bool {
        DiskEjectionController.mountedExternalVolumeRoot(for: drive.url) != nil
            && matches(drive, mountedUUID: DiskUtility.mountedVolumeUUID(at: drive.url))
    }

    static func read(_ drive: RegisteredExternalDrive, suppressed: State?, mounts: [ContainerMountRecord],
                     isMounted: (RegisteredExternalDrive) -> Bool = isMounted,
                     capacity: (URL) -> StorageSpaceSnapshot? = StorageSpaceSnapshot.read,
                     needsPassword: (ContainerMountRecord) throws -> Bool = needsPassword) throws -> Self {
        if let suppressed { return Self(drive: drive, state: suppressed) }
        guard isMounted(drive) else { return Self(drive: drive, state: .offline) }
        let locked = try mounts.filter { record in
            guard record.isEncrypted == true,
                  ExternalDriveRegistry.belongsToDrive(
                    recordPath: record.imagePath ?? record.externalRootPath,
                    recordVolumeUUID: record.backingVolumeUUID, targetURL: drive.url,
                    targetVolumeRoot: ExternalDriveRegistry.externalVolumeRoot(from: drive.path),
                    targetVolumeUUID: drive.volumeUUID
                  ) else { return false }
            return try needsPassword(record)
        }
        return Self(drive: drive, state: .online, space: capacity(drive.url), locked: locked)
    }

    private static func needsPassword(_ record: ContainerMountRecord) throws -> Bool {
        guard !DiskUtility.isMountPoint(record.mountPointURL),
              try !ContainerMountStore.shared.isManuallyUnmounted(record) else { return false }
        switch record.effectiveBackingEngine {
        case .apfsSubvolume:
            return (try? APFSVolumeEncryption.reusablePassphrase(for: record.volumeUUID))?.isEmpty != false
        case .sparseBundle:
            return (try? SparseBundleEncryptionService.shared.passphrase(forVolumeUUID: record.volumeUUID, interactive: false))?.isEmpty != false
        }
    }
}

/// 菜单栏伴侣配置常量（生命周期由 `AppDelegate` 的 `MenuBarCompanionHost` 持有）。
enum MenuBarCompanion {
    static let defaultsKey = "showMenuBarCompanion"
}

@MainActor
final class MenuBarCompanionHost {
    private let defaults: UserDefaults
    private var observer: AnyCancellable?
    private var controller: CompanionController?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        sync()
        observer = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
    }

    func stop() {
        observer?.cancel()
        observer = nil
        controller?.stop()
        controller = nil
    }

    private func sync() {
        let enabled = defaults.bool(forKey: MenuBarCompanion.defaultsKey)
        if enabled {
            guard controller == nil else { return }
            let next = CompanionController()
            next.openUnlock = { drive, records in
                PendingCompanionRouteStore.shared.enqueue(.unlock(drive, records))
            }
            next.openTasks = {
                PendingCompanionRouteStore.shared.enqueue(.tasks)
            }
            controller = next
        } else if let current = controller {
            current.stop()
            controller = nil
        }
    }
}

@MainActor
final class CompanionController: NSObject, ObservableObject {
    enum Activity {
        case checking, quitting, blocked(String), failed(String)
        var busy: Bool {
            switch self {
            case .checking, .quitting: return true
            default: return false
            }
        }
    }
    @Published var drives: [CompanionDrive] = []
    @Published var activity: Activity? {
        didSet { updateIcon() }
    }
    @Published var inspectionError: String?
    @Published var inspecting = true
    var openUnlock: ((RegisteredExternalDrive, [ContainerMountRecord]) -> Void)?
    var openTasks: (() -> Void)?
    private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let dot = CALayer()
    private let ejection = DiskEjectionController.shared
    private let tasks = MigrationTaskCenter.shared
    private let operations = AppOperationState.shared
    private let registry = ExternalDriveRegistry.shared
    private var subscriptions = Set<AnyCancellable>()
    private var inspection: Task<Void, Never>?
    private var action: Task<Void, Never>?

    /// 生成 18×18pt 单色矢量模板图标（左下虚线圆角方框 + 透明隔离带 + 右上实心圆角方框），
    /// 对应 `app_icon_frost.png` 品牌识别，随系统浅色/深色菜单栏自动反色。
    static func makeStatusBarIcon(size: NSSize = NSSize(width: 18, height: 18)) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            let side = min(rect.width, rect.height)
            let scale = side / 18.0
            let ox = rect.minX + (rect.width - side) / 2
            let oy = rect.minY + (rect.height - side) / 2

            let backRect = CGRect(
                x: ox + 2.1 * scale,
                y: oy + 2.1 * scale,
                width: 9.8 * scale,
                height: 9.8 * scale
            )
            let backPath = NSBezierPath(roundedRect: backRect, xRadius: 2.6 * scale, yRadius: 2.6 * scale)
            backPath.lineWidth = 1.35 * scale
            backPath.lineCapStyle = .round
            backPath.lineJoinStyle = .round
            let dash: [CGFloat] = [2.4 * scale, 2.1 * scale]
            backPath.setLineDash(dash, count: dash.count, phase: 0.4 * scale)
            NSColor.black.setStroke()
            backPath.stroke()

            let frontRect = CGRect(
                x: ox + 6.1 * scale,
                y: oy + 6.1 * scale,
                width: 9.8 * scale,
                height: 9.8 * scale
            )
            let cutoutRect = frontRect.insetBy(dx: -1.1 * scale, dy: -1.1 * scale)
            let cutoutPath = NSBezierPath(roundedRect: cutoutRect, xRadius: 3.4 * scale, yRadius: 3.4 * scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            NSColor.clear.setFill()
            cutoutPath.fill()
            NSGraphicsContext.restoreGraphicsState()

            let frontPath = NSBezierPath(roundedRect: frontRect, xRadius: 2.7 * scale, yRadius: 2.7 * scale)
            NSColor.black.setFill()
            frontPath.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    override init() {
        super.init()
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        popover.behavior = .transient
        popover.animates = false
        if let button = item.button {
            button.target = self
            button.action = #selector(toggle)
            button.wantsLayer = true
            dot.backgroundColor = NSColor.systemOrange.cgColor
            dot.cornerRadius = 2.5
            button.layer?.addSublayer(dot)
        }
        tasks.objectWillChange.merge(with: ejection.$errorMessage.map { _ in () })
            .receive(on: RunLoop.main).sink { [weak self] in self?.updateIcon() }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.MergeMany([
            registry.$drives.map { _ in () }.eraseToAnyPublisher(),
            operations.$recordsRevision.map { _ in () }.eraseToAnyPublisher(),
            ejection.$isRequestingEjection.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            ejection.$connectionStates.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            ejection.$pauses.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            ejection.$imagePauses.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            workspace.publisher(for: NSWorkspace.didMountNotification).map { _ in () }.eraseToAnyPublisher(),
            workspace.publisher(for: NSWorkspace.didUnmountNotification).map { _ in () }.eraseToAnyPublisher()
        ])
        .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
        .sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
        updateIcon()
        refresh()
    }

    func stop() {
        subscriptions.removeAll()
        inspection?.cancel()
        action?.cancel()
        popover.close()
        popover.contentViewController = nil
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        if activity?.busy == false {
            activity = nil
        }
        refresh()
        popover.contentViewController = NSHostingController(rootView: CompanionPanel(model: self)
            .environment(\.locale, LanguageManager.shared.locale)
            .environment(\.layoutDirection, LanguageManager.shared.layoutDirection))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func openMainWindow() {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !AppDelegate.bringMainWindowToFront(),
           let url = URL(string: "appports://open") {
            NSWorkspace.shared.open(url)
        }
    }

    private func updateIcon() {
        guard let button = item.button else { return }
        let migrating = tasks.jobs.contains { $0.status == .running }
        let warning = ejection.errorMessage != nil || inspectionError != nil || activity?.busy == false
            || drives.contains(where: \.needsAttention)
            || tasks.jobs.contains { $0.status == .attention || $0.status == .failed }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if button.bounds.width > 0 {
            let dotSize: CGFloat = 5
            let x = max(0, button.bounds.maxX - dotSize - 2)
            let y = button.isFlipped ? 3 : max(0, button.bounds.maxY - dotSize - 3)
            dot.frame = CGRect(x: x, y: y, width: dotSize, height: dotSize)
            dot.cornerRadius = dotSize / 2
        }
        dot.isHidden = !warning
        CATransaction.commit()
        let title = migrating ? "任务正在处理中".localized : warning ? "需要处理".localized : drives.isEmpty ? "未连接".localized : "正常在线".localized
        button.toolTip = "AppPorts".localized + " · " + title
        button.setAccessibilityLabel(button.toolTip)
        let icon = Self.makeStatusBarIcon()
        icon.accessibilityDescription = title
        button.image = icon
        let key = "migration"
        guard migrating && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            button.layer?.removeAnimation(forKey: key)
            return
        }
        if button.layer?.animation(forKey: key) == nil {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.58
            pulse.duration = 1
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            button.layer?.add(pulse, forKey: key)
        }
    }

    private func suppression(for drive: RegisteredExternalDrive) -> CompanionDrive.State? {
        guard ejection.suppressesVolumeAccess(at: drive.url) else { return nil }
        if ejection.isRequestingEjection { return .ejecting }
        if let pause = ejection.relevantPauses(for: drive.url).first {
            return .paused(ejection.state(for: pause), pause.id)
        }
        return .imagePaused
    }

    private func refresh() {
        inspection?.cancel()
        let inputs = registry.drives.map { ($0, suppression(for: $0)) }
        let worker = Task.detached(priority: .utility) {
            let mounts = try ContainerMountStore.shared.recordsStrict()
            return try inputs.map { drive, suppressed in
                try Task.checkCancellation()
                return try CompanionDrive.read(drive, suppressed: suppressed, mounts: mounts)
            }
        }
        inspection = Task { [weak self] in
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled else { return }
            inspecting = false
            switch result {
            case .success(let rows):
                drives = rows
                inspectionError = nil
                if !popover.isShown && activity?.busy == false {
                    activity = nil
                }
            case .failure(let error):
                drives = []
                inspectionError = error.localizedDescription
            }
            updateIcon()
        }
    }

    func eject(_ row: CompanionDrive, quit: Bool) {
        guard activity?.busy != true else { return }
        activity = .checking
        action = Task {
            do {
                try await validate(row)
                let image = AppLibraryImageController.shared.record.flatMap {
                    PortalImageLaunchPreparation.contains(row.drive.path, in: $0.libraryPath ?? $0.mountPath) ? $0 : nil
                }
                let blockers = await OverviewDashboardModel.inspectAppsBlockingEjection(externalDriveURL: row.drive.url, legacyImageRecord: image)
                if !blockers.isEmpty {
                    guard quit else {
                        activity = .blocked(blockers.map(\.name).localizedListJoined)
                        return
                    }
                    try await validate(row)
                    activity = .quitting
                    try await OverviewDashboardModel.requestGracefulQuit(for: blockers, extensionForceGracePeriod: nil)
                }
                try await validate(row)
                activity = nil
                ejection.eject(at: row.state.retryID == nil ? row.drive.url : nil, retrying: row.state.retryID)
            } catch ManualSparseCompactService.CompactError.appsStillRunning(let names) {
                activity = .failed(ShortcutActionError.gracefulQuitFailed(appNames: names).localizedDescription)
            } catch {
                activity = .failed(error.localizedDescription)
            }
        }
    }

    private func validate(_ row: CompanionDrive) async throws {
        let mounted = await Task.detached { CompanionDrive.isMounted(row.drive) }.value
        try Task.checkCancellation()
        guard !operations.isBusy, !tasks.hasUnfinishedJobs, !ejection.isWorking else { throw DiskEjectionError.busy }
        guard mounted, registry.drives.contains(row.drive), row.state.canEject,
              (suppression(for: row.drive) ?? .online) == row.state else { throw DiskEjectionError.unavailable }
    }
}

@MainActor
struct CompanionPanel: View {
    @ObservedObject var model: CompanionController
    @ObservedObject private var tasks = MigrationTaskCenter.shared
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var ejection = DiskEjectionController.shared

    private var busy: Bool {
        operations.isBusy || tasks.hasUnfinishedJobs || ejection.isWorking || model.activity?.busy == true
    }

    var body: some View {
        let activeJobs = tasks.jobs.filter { !$0.status.isFinished }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: "AppPorts").font(.headline)
                Spacer()
                Button("打开 AppPorts".localized) { model.openMainWindow() }
            }
            Divider()
            feedback
            if let error = model.inspectionError {
                Text(error).foregroundStyle(.red)
            } else if model.drives.isEmpty {
                Text(model.inspecting ? "正在检查…".localized : "尚未在 AppPorts 中配置外置存储。".localized)
                    .foregroundStyle(.secondary)
            } else if model.drives.count <= 2 {
                drivesStack
            } else {
                ScrollView {
                    drivesStack
                }
                .frame(maxHeight: 280)
            }
            Divider()
            HStack {
                Text("任务中心".localized).font(.headline)
                Spacer()
                Button("查看任务".localized) {
                    model.openMainWindow()
                    model.openTasks?()
                }
            }
            if !activeJobs.isEmpty {
                if activeJobs.count <= 2 {
                    jobsStack(activeJobs)
                } else {
                    ScrollView {
                        jobsStack(activeJobs)
                    }
                    .frame(maxHeight: 120)
                }
            } else if let failed = tasks.jobs.first(where: { $0.status == .attention || $0.status == .failed }) {
                Text(failed.displayTitle + " · " + failed.stateTitle).lineLimit(2)
            } else {
                Text("暂无迁移任务".localized).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .padding(14)
        .frame(width: 348, alignment: .leading)
        .background(AppSurfaceColors.content)
    }

    private var drivesStack: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.drives) { row in
                if row.id != model.drives.first?.id { Divider() }
                driveRow(row)
            }
        }
        .padding(.vertical, 2)
    }

    private func jobsStack(_ jobs: [MigrationJob]) -> some View {
        VStack(spacing: 8) {
            ForEach(jobs) { job in
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let fraction = min(1, max(0, job.fraction))
                    HStack {
                        Text(verbatim: job.displayTitle).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(job.stateTitle).foregroundStyle(.secondary)
                        Text(fraction, format: .percent).monospacedDigit()
                    }
                    ProgressView(value: fraction).accessibilityLabel(job.displayTitle)
                }
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if ejection.isRequestingEjection {
            Text("正在请求弹出…".localized)
        } else if let error = ejection.errorMessage {
            Text(error).foregroundStyle(.red)
        } else {
            switch model.activity {
            case .checking: Text("检查占用…".localized)
            case .quitting: Text("等待应用退出".localized)
            case .blocked(let names):
                Text("拔盘前需要先退出应用".localized + " · " + names).lineLimit(3).help(names)
            case .failed(let message): Text(message).foregroundStyle(.red)
            case nil: EmptyView()
            }
        }
    }

    private func driveRow(_ row: CompanionDrive) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(verbatim: row.drive.displayName).fontWeight(.medium).lineLimit(1)
                    .truncationMode(.middle).help(row.drive.path)
                Spacer()
                if let space = row.space {
                    Text(String(format: "可用 %@ / %@".localized,
                        LocalizedByteCountFormatter.string(fromByteCount: space.available),
                        LocalizedByteCountFormatter.string(fromByteCount: space.total)))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            switch row.state {
            case .offline: Text("未连接".localized).foregroundStyle(.secondary)
            case .paused(let state, _): Text(state.statusText).foregroundStyle(.secondary)
            case .imagePaused: Text("已暂停自动处理".localized).foregroundStyle(.secondary)
            case .ejecting: Text("正在请求弹出…".localized)
            case .online: EmptyView()
            }
            if row.state.canEject {
                HStack {
                    Button(row.state.retryID == nil ? "安全拔盘".localized : "重试弹出".localized) {
                        model.eject(row, quit: false)
                    }
                    Button { model.eject(row, quit: true) } label: {
                        Text("温和退出占用进程并弹出".localized)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .help("退出不会强制关闭未保存文件".localized)
                }.disabled(busy)
            }
            let apfs = row.locked.filter { $0.effectiveBackingEngine == .apfsSubvolume }
            if !apfs.isEmpty {
                unlockButton(row, records: apfs, title: "%d 个加密数据卷需要输入密码解锁".localizedFormat(apfs.count))
            }
            ForEach(row.locked.filter { $0.effectiveBackingEngine == .sparseBundle }) { record in
                unlockButton(row, records: [record], title: record.appName + " · " + "等待解锁".localized)
            }
        }
    }

    private func unlockButton(_ row: CompanionDrive, records: [ContainerMountRecord], title: String) -> some View {
        HStack {
            Text(title).lineLimit(2)
            Spacer()
            Button("解锁".localized) {
                model.openMainWindow()
                model.openUnlock?(row.drive, records)
            }.disabled(busy)
        }
    }
}
