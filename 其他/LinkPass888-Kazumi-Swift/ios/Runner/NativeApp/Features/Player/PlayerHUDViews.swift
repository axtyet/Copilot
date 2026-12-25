//
//  PlayerHUDViews.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：加载判据、HUD 定位容器、亮度/音量与
//  跳转/播放暂停气泡、长按倍速胶囊、Toast 与「跳过秒数」对话框。
//  手势判定、HUD 显隐定时与音量监听仍留在 PlayerScreen；
//  这里只画气泡本身，版面、文案、动画与时长一行未改。
//

import SwiftUI

extension PlayerSurfaceModel {
    /// 加载符号该不该出现。
    ///
    /// 三件事都算「在加载」：起播还没真正开始、中途卡住（网卡缓冲）、正在 seek。
    ///
    /// 判据只看引擎推过来的相位（`isLoadingFirstFrame`）：打开中、等首帧才转，
    /// 到「在播」就收，播完 / 暂停 / 拖进度各按自己的标志走（Fuck 4816 提的那两种）。
    /// 唯一的例外是「有画面但暂停着」：那时画面已经在了，不该用圈盖住它。
    var showsLoadingHUD: Bool {
        // 缓冲 / 拖进度：短暂提示，跟首帧那套逻辑分开（LP 4818 第 7 条）。
        if isSeeking || isStalled { return true }
        return isLoadingFirstFrame
    }

    /// 加载圈下面那行「到底在等什么」。
    ///
    /// 速度没出来时以前是「— KB/s」，看不出是在连源、等首帧还是卡在缓冲。
    /// 这里按状态说人话；速度出来后 HUD 会多一行实时速率。
    var playbackLoadingInfo: String? {
        if isSeeking {
            return String(localized: "正在跳转…")
        }
        if isStalled {
            return String(localized: "正在缓冲…")
        }
        if isLoadingFirstFrame {
            return downloadSpeed > 0
                ? String(localized: "正在缓冲…")
                : String(localized: "正在连接播放源…")
        }
        return nil
    }
}

/// 起播 / 缓冲的加载 HUD（圈 + 加载信息 + 网速）。
///
/// 单独成子视图：`showsLoadingHUD` / `downloadSpeed` / `playbackLoadingInfo`
/// 只在这里读，播放状态快照 4Hz 带来的网速变化只重算这一小块，不再牵动
/// 整个 `PlayerScreen.body`（以及它下面整棵画面与控制层）。
struct PlayerLoadingHUDOverlay: View {
    var surface: PlayerSurfaceModel
    /// 播放/暂停气泡居中显示时暂隐，免得两个 HUD 重叠。
    var isPlayPauseHUDVisible: Bool
    /// 还没拿到播放地址时没有加载圈可言（由解析浮层负责）。
    var hasPlaybackURL: Bool

    @ViewBuilder
    var body: some View {
        if surface.showsLoadingHUD,
           !isPlayPauseHUDVisible,
           surface.errorMessage == nil,
           hasPlaybackURL {
            PlayerLoadingCenterLine {
                PlayerLoadingHUD(
                    bytesPerSecond: surface.downloadSpeed,
                    info: surface.playbackLoadingInfo,
                    reservesSpeedLine: false
                )
            }
            .transition(.opacity)
        }
    }
}

struct PlayerLoadingCenterLine<Content: View>: View {
    @ViewBuilder var content: () -> Content

    /// 加载符号的**圆心**钉在画面正中那条线上——跟两侧快进快退同一水平，
    /// 加载信息与网速顺着往下排（LP 4913）。
    ///
    /// 钉的是圆心不是整块的中心：下面多一行 / 少一行字时，圈本身一动不动
    /// （LP 4870 说的「跳了一下」）。
    var body: some View {
        let resolved = content()
        return GeometryReader { proxy in
            resolved
                .frame(maxWidth: .infinity)
                .padding(.top, proxy.size.height / 2 - PlayerLoadingHUD.circleHeight / 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .allowsHitTesting(false)
    }
}

struct PlayerHUDQuarterContainer<Content: View>: View {
    var interactive: Bool = false
    @ViewBuilder var content: () -> Content

    /// 画面上 1/4 高度 HUD 容器（亮度/音量、快进秒数、超分、长按倍速、动作结果提示）。
    var body: some View {
        let resolved = content()
        return GeometryReader { proxy in
            resolved
                .position(x: proxy.size.width / 2, y: proxy.size.height / 4)
        }
        .allowsHitTesting(interactive)
    }
}

struct PlayerHUDCenterContainer<Content: View>: View {
    var interactive: Bool = false
    @ViewBuilder var content: () -> Content

    /// 画面正中央 HUD 容器（仅用于播放 / 暂停反馈气泡）。
    var body: some View {
        let resolved = content()
        return GeometryReader { proxy in
            resolved
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .allowsHitTesting(interactive)
    }
}

struct PlayerGestureHUDView: View {
    var hud: GestureHUDValue

    /// 亮度 / 音量的竖滑指示（L3 胶囊层级：`15pt .semibold` 图标 + `13pt .semibold monospacedDigit` 数值，胶囊高 `≥ 32pt`）。
    var body: some View {
        let value = max(0, min(1, hud.value))
        return HStack(spacing: 8) {
            Image(systemName: hud.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(hud.symbolColor)
                .contentTransition(.symbolEffect(.replace))

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(.white.opacity(0.3))
                Rectangle()
                    .fill(.white)
                    .frame(width: 120 * value)
            }
            .frame(width: 120, height: 8)
            .clipShape(Capsule())

            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 32)
        .playerGlass(in: Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

struct PlayerSeekHUDView: View {
    var seconds: Int
    var targetText: String?

    /// 横滑 / 两侧跳转的进度：横滑显示目标时间与偏移，双击只显示偏移。
    var body: some View {
        HStack(spacing: 8) {
            if let targetText {
                Text(targetText)
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(seconds > 0 ? "+\(seconds)s" : "\(seconds)s")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                Text(seconds > 0 ? "+\(seconds)s" : "\(seconds)s")
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 32)
        .playerGlass(in: Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
    }
}

struct PlayerPlayPauseBubble: View {
    var symbol: String

    /// 中央播放 / 暂停反馈浮层：恢复原始小符号尺寸（12pt .semibold）与圆角玻璃气泡。
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
            Text(symbol == "play.fill" ? "暂停" : "播放")
                .font(.footnote.weight(.medium))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .playerGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

struct PlayerTemporarySpeedCapsule: View {
    var rate: Float

    /// 长按加速的浮层：顶部正中一颗胶囊，写当前倍数（L3：胶囊整体高度 `≥ 32pt`）。
    var body: some View {
        Text(PlaybackSpeed.label(Double(rate)))
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minWidth: 52, minHeight: 32)
            .playerGlass(in: Capsule(style: .continuous))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 提示挂在哪：顶部那条是说明性的话，画面 1/4 那条是动作结果（LP 4668）。
enum PlayerToastSlot {
    case top
    case hud
}

extension PlayerSurfaceModel {
    /// 2 秒后自己收；task 以文案为 id，快速连点时上一条定时器自然作废。
    func hideToast(_ message: String, slot: PlayerToastSlot) async {
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        switch slot {
        case .top:
            if toastMessage == message { toastMessage = nil }
        case .hud:
            if hudToastMessage == message { hudToastMessage = nil }
        }
    }
}

struct PlayerToastBubble: View {
    var message: String

    /// 提示气泡本身：顶部那条和 HUD 那条线共用，只是位置不同。
    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
    }
}

struct PlayerHUDToastBubble: View {
    var message: String

    /// 画面 1/4 处那句动作结果（倍速 / 收藏 / 定时关闭 / 已标记本集看过）。
    ///
    /// 玻璃跟其它 HUD 走同一个 `playerGlass` 入口：`ultraThinMaterial` 在深色画面上
    /// 偏灰发亮，跟旁边倍速胶囊、播放暂停气泡并排就露馅（LP 2026-11-08）。
    /// 形状和 14pt 圆角照旧，只换材质。
    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .playerGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct PlayerTopToastView: View {
    var surface: PlayerSurfaceModel

    @ViewBuilder
    var body: some View {
        if let message = surface.toastMessage {
            PlayerToastBubble(message: message)
                .padding(.top, 8)
                .task(id: message) { await surface.hideToast(message, slot: .top) }
        }
    }
}

struct PlayerSkipSecondsDialog: View {
    var controls: PlayerControlModel

    @Environment(SettingsStore.self) private var settings
    /// 播放页整页忽略键盘安全区（舞台不许被键盘压），对话框
    /// 自己量键盘高度上移避让，与面板同一口径。
    @State private var keyboardHeight: CGFloat = 0

    /// 「跳过秒数」弹框：对应原版 player_item_panel 的 _showForwardChange。
    @ViewBuilder
    var body: some View {
        if controls.isEditingSkipSeconds {
            ZStack {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { dismissDialog() }
                VStack(spacing: 14) {
                    Text("跳过秒数")
                        .font(.headline)
                    HStack(spacing: 8) {
                        TextField("秒", text: Binding(get: { controls.skipSecondsInput }, set: { controls.skipSecondsInput = $0 }))
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                        Text("秒")
                            .foregroundStyle(.secondary)
                    }
                    if let error = controls.skipSecondsError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 12) {
                        Button("取消") { dismissDialog() }
                            .buttonStyle(.bordered)
                        Spacer(minLength: 0)
                        Button("确定") { commit() }
                            .buttonStyle(.borderedProminent)
                            .tint(KazumiPalette.accent(for: .dark))
                            .foregroundStyle(KazumiPalette.onAccent(for: .dark))
                    }
                }
                .padding(20)
                .frame(maxWidth: 320)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.regularMaterial)
                )
                .padding(40)
                .offset(y: -keyboardHeight / 2)
                .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            }
            .modifier(PlayerPanelKeyboardHeight(height: $keyboardHeight))
            .transition(.opacity)
        }
    }

    private func dismissDialog() {
        withAnimation(.easeOut(duration: 0.15)) {
            controls.isEditingSkipSeconds = false
        }
    }

    private func commit() {
        let normalized = controls.skipSecondsInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        guard let rawValue = Double(normalized), rawValue.isFinite else {
            controls.skipSecondsError = String(localized: "请输入数字")
            return
        }
        let value = Int(rawValue.rounded(.toNearestOrAwayFromZero))
        guard value > 0 else {
            controls.skipSecondsError = String(localized: "请输入大于0的数字")
            return
        }
        settings.buttonSkipTime = value
        dismissDialog()
    }
}
