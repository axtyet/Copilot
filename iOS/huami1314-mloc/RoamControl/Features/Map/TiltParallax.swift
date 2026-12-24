import CoreMotion
import SwiftUI

/// 手机左右、前后倾斜时，浮在地图上的玻璃层轻微跟着移动（视差）。
///
/// 只动玻璃层，地图本体不动：SwiftUI 地图每帧重算的成本太高。
/// 只在前台、且没开「减弱动态效果」时运行。
@MainActor
@Observable
final class TiltParallax {
    /// 玻璃层当前的偏移，单位为点。
    private(set) var offset: CGSize = .zero

    /// 倾斜到这个角度（弧度，约 29°）时，偏移达到上限。
    private let fullTilt = 0.5
    /// 偏移上限，单位为点。
    private let maxOffset: CGFloat = 6

    private let motion = CMMotionManager()
    private var isRunning = false

    func start() {
        guard !isRunning, motion.isDeviceMotionAvailable else { return }
        isRunning = true
        motion.deviceMotionUpdateInterval = 1.0 / 30.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] deviceMotion, _ in
            guard let deviceMotion else { return }
            let roll = deviceMotion.attitude.roll
            let pitch = deviceMotion.attitude.pitch
            MainActor.assumeIsolated {
                self?.apply(roll: roll, pitch: pitch)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        motion.stopDeviceMotionUpdates()
        offset = .zero
    }

    private func apply(roll: Double, pitch: Double) {
        let target = CGSize(
            width: CGFloat(clamped(roll / fullTilt)) * maxOffset,
            height: CGFloat(clamped(pitch / fullTilt)) * maxOffset
        )
        // 低通平滑：手一抖，玻璃层不会跟着跳。
        let next = CGSize(
            width: offset.width + (target.width - offset.width) * 0.2,
            height: offset.height + (target.height - offset.height) * 0.2
        )
        // 几乎没变就不写，省得界面白刷新。
        guard abs(next.width - offset.width) > 0.05 || abs(next.height - offset.height) > 0.05 else { return }
        offset = next
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, -1), 1)
    }
}

/// 只读偏移的修饰符：被包的内容不会因为倾斜而重算，只改它的位置。
struct TiltParallaxModifier: ViewModifier {
    let parallax: TiltParallax

    func body(content: Content) -> some View {
        content.offset(parallax.offset)
    }
}

extension View {
    /// 让这一层玻璃跟着手机倾斜轻微移动。
    func tiltParallax(_ parallax: TiltParallax) -> some View {
        modifier(TiltParallaxModifier(parallax: parallax))
    }
}
