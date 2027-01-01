import SwiftUI
import UIKit

/// 直播间「横屏观看」：真旋转窗口，不是把画面 rotationEffect 假转 90°。
///
/// 为什么不假转：假转只转画面，状态栏、键盘、弹窗、安全区全都留在竖屏坐标系里，
/// 弹幕和输入框一碰键盘就错位，退出时还得反向补一次；系统级旋转由 UIKit 统一处理这些。
///
/// 方向锁定的出口只有一个：`DouDuoAppDelegate.application(_:supportedInterfaceOrientationsFor:)`
/// 读这里的 `lock`。它不是全局开关，谁打开谁负责关——离开直播间必须 `followSystem()`，
/// 否则整个 App 会被留在横屏，推荐页也会横着显示。
@MainActor
final class DYLiveOrientation: ObservableObject {
    static let shared = DYLiveOrientation()

    /// AppDelegate 在非隔离回调里读它，所以标 nonisolated(unsafe)。
    /// 只有本类型（全部入口都在主线程）会写。
    private(set) nonisolated(unsafe) static var lock: UIInterfaceOrientationMask?

    /// 给按钮用的镜像状态。系统的旋转回调不会回头通知 SwiftUI，所以这里自己记。
    @Published private(set) var landscape = false

    /// 进横屏并锁住
    func enter() { apply(.landscape) }
    /// 回竖屏并锁住（松手后不会又跟着设备转回去）
    func exit() { apply(.portrait) }
    /// 交还系统（离开直播间时调用）
    func followSystem() { apply(nil) }

    func toggle() { landscape ? exit() : enter() }

    /// 按「界面实际朝向」切换，而不是只看方向锁：
    /// 用户自己把手机横过来时锁是空的，但界面已经是横的，这时点按钮应该是回竖屏。
    func switchFrom(_ currentlyLandscape: Bool) {
        currentlyLandscape ? exit() : enter()
    }

    private func apply(_ mask: UIInterfaceOrientationMask?) {
        let previous = Self.lock
        Self.lock = mask
        landscape = (mask == UIInterfaceOrientationMask.landscape)
        guard let scene = Self.keyScene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        // 顺序不能反：先让系统重新询问 supportedInterfaceOrientations，再请求几何更新。
        if let forced = mask ?? DYOrientationLock.current.mask {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: forced)) { error in
                DYLiveModel.log("DDLIVE_ROTATE fail \(error.localizedDescription)")
            }
        } else if previous == .landscape {
            // 只有这次是从「被强制的横屏」交还时才需要转回；本来就没强制过就别碰方向
            DYOrientationLock.releaseForcedLandscape(scene)
        }
        DYLiveModel.log("DDLIVE_ROTATE mask=\(mask.map { String($0.rawValue) } ?? "system")")
    }

    /// 前台活跃的那个 scene；找不到就退到第一个连接的。
    static var keyScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

/// 「更多」里的横屏锁：竖屏时点一下转成横屏并锁住；解锁回到跟系统自动横竖屏。记在本机，下次打开照旧。
/// （横屏时导航胶囊收起，锁定入口只在竖屏的「更多」里；横屏锁住时右下角常驻一颗解锁按钮）
/// 直播间自己的横竖屏按钮（DYLiveOrientation.lock）优先；离开直播间交还系统时回到这里的设定。
enum DYOrientationLock: String, CaseIterable, Identifiable {
    case auto, landscape
    static let key = "douyin_orientation_lock_v1"
    static let moreIdentifier = "douyin.quick.orientation"
    var id: String { rawValue }

    nonisolated static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .auto
    }
    /// 不锁时的方向集合：与 Info.plist 一致（iPhone 竖屏 + 左右横屏，iPad 全部）
    nonisolated static var systemDefault: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
    nonisolated var mask: UIInterfaceOrientationMask? {
        switch self { case .auto: nil; case .landscape: .landscape }
    }
    /// 「更多」里点一下：自动 ⇄ 锁横屏
    var next: Self { self == .auto ? .landscape : .auto }
    /// 提示语（切换后弹出）
    var title: String {
        switch self { case .auto: "已解锁 · 自动横竖屏"; case .landscape: "已锁定横屏" }
    }
    /// 图标格下面的字：开关式，亮起 = 锁着
    var shortTitle: String { "锁横屏" }
    var icon: String {
        switch self { case .auto: "rotate.right"; case .landscape: "lock.rotation" }
    }

    /// 存下并立即转过去，弹一句提示
    @MainActor static func set(_ value: Self) {
        UserDefaults.standard.set(value.rawValue, forKey: key)
        apply()
        DYActionHUD.show(value.title, icon: value.icon)
        DYLiveModel.log("DDORIENT lock=\(value.rawValue)")
    }

    /// 让系统重新询问支持的方向，再按设定请求旋转。直播间锁着方向时由直播间说了算，这里不动。
    @MainActor static func apply() {
        guard DYLiveOrientation.lock == nil, let scene = DYLiveOrientation.keyScene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if let forced = current.mask {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: forced)) { error in
                DYLiveModel.log("DDORIENT fail \(error.localizedDescription)")
            }
        } else {
            releaseForcedLandscape(scene)
        }
    }

    /// 交还系统方向：只把「被 App 强制的横屏」放回去，其余一律不主动请求旋转。
    /// 主动用 requestGeometryUpdate 给出一组包含横屏的方向，系统会无视用户的「竖排方向锁定」直接转到设备朝向；
    /// 所以界面本来就是竖的就不动，之后是否跟着设备转由系统（含系统方向锁）决定。
    @MainActor static func releaseForcedLandscape(_ scene: UIWindowScene) {
        guard scene.interfaceOrientation.isLandscape else { return }
        // 手机本身就是横着拿的：留在横屏；否则回竖屏
        if physicalMask != nil, physicalMask != .portrait { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
            DYLiveModel.log("DDORIENT fail \(error.localizedDescription)")
        }
    }

    /// 手机此刻的物理朝向；平放 / 未知时返回 nil
    @MainActor private static var physicalMask: UIInterfaceOrientationMask? {
        let d = UIDevice.current
        if !d.isGeneratingDeviceOrientationNotifications { d.beginGeneratingDeviceOrientationNotifications() }
        switch d.orientation {
        case .portrait: return .portrait
        case .landscapeLeft: return .landscapeRight   // 设备朝向与界面朝向左右相反
        case .landscapeRight: return .landscapeLeft
        default: return nil
        }
    }
}

/// 列表式「更多」菜单（默认 / 简洁 / 极简 / 经典）里的锁定横屏开关
struct DYOrientationLockMenu: View {
    @AppStorage(DYOrientationLock.key) private var raw = DYOrientationLock.auto.rawValue
    private var lock: DYOrientationLock { DYOrientationLock(rawValue: raw) ?? .auto }

    var body: some View {
        Toggle(isOn: Binding(get: { lock == .landscape }, set: { DYOrientationLock.set($0 ? .landscape : .auto) })) {
            Label("锁定横屏", systemImage: "lock.rotation")
        }
        .accessibilityIdentifier(DYOrientationLock.moreIdentifier)
    }
}

/// 直播间画面右侧居中贴边的横屏 / 竖屏切换。
/// 按钮本身不决定位置，由直播页按 video 矩形的右边缘和垂直中点摆放，
/// 这样折叠分屏、横竖屏切换后都跟着画面走，不会和顶部主播栏、底部输入框抢位置。
struct DYLiveLandscapeButton: View {
    let tint: Color

    @StateObject private var orientation = DYLiveOrientation.shared

    /// 界面实际是不是横的：自己把手机横过来时方向锁是空的，但界面已经横了。
    /// 系统旋转不会通知 SwiftUI，所以在 body 求值时读一次——页面几何一变就会重算，
    /// 读数不会一直陈旧。
    private var isLandscape: Bool {
        orientation.landscape || (Self.sceneOrientation?.isLandscape ?? false)
    }

    private static var sceneOrientation: UIInterfaceOrientation? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.interfaceOrientation
    }

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { orientation.switchFrom(isLandscape) }
        } label: {
            Image(systemName: isLandscape ? "rectangle.portrait.arrowtriangle.2.inward"
                                          : "rectangle.landscape.rotate")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.28)))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLandscape ? "退出横屏" : "横屏观看")
        .accessibilityIdentifier("live.room.landscape")
    }
}
