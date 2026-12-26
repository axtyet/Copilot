import SwiftUI
import UIKit

enum PlayerFullscreenMetrics {
    static let backButtonHitSize: CGFloat = 44

    // 返回箭头在 44 点按钮里水平居中，状态行时间和进度条左侧与箭头左缘对齐。
    static let leadingGlyphInset: CGFloat = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        let glyphWidth = UIImage(systemName: "chevron.left", withConfiguration: configuration)?.size.width ?? 10
        return max(0, (backButtonHitSize - glyphWidth) / 2)
    }()

    // 更多按钮（...）在右侧按钮区域内居中，电量图标和进度条右侧与其右缘对齐。
    static func trailingGlyphInset(toolbarHitSize: CGFloat, symbolSize: CGFloat) -> CGFloat {
        let configuration = UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .medium)
        let glyphWidth = UIImage(systemName: "ellipsis", withConfiguration: configuration)?.size.width ?? 18
        return max(0, (toolbarHitSize - glyphWidth) / 2)
    }
}

struct PlayerTopBar<MoreMenuContent: View>: View {
    var controller: PlayerController
    var danmaku: PlayerDanmakuModel
    var menu: PlayerMenuModel
    var controls: PlayerControlModel
    var surface: PlayerSurfaceModel
    var isFullscreen: Bool
    var title: String
    var currentCollectType: CollectType
    var collectSymbolName: String
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    var pictureInPictureActive: Bool
    var pictureInPictureSupported: Bool
    var leadingPadding: CGFloat
    var trailingPadding: CGFloat
    var topPadding: CGFloat
    var onReturn: () -> Void
    var onOpenSyncPlay: () -> Void
    var onDanmakuButtonTap: () -> Void
    var onTogglePictureInPicture: () -> Void
    var onApplyCollectType: (CollectType) -> Void
    var onStartSleepTimer: (Int) -> Void
    var onCancelSleepTimer: () -> Void
    var onPinControlsWhileMenuOpen: () -> Void
    @ViewBuilder var moreMenu: () -> MoreMenuContent

    var body: some View {
        HStack(spacing: 6) {
            PlayerIconButton(hitSize: PlayerFullscreenMetrics.backButtonHitSize) {
                onReturn()
            } content: {
                Image(systemName: "chevron.left")
                    .playerIcon(pointSize: l2SymbolSize, weight: .semibold)
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(String(localized: "返回"))

            if isFullscreen {
                let episodeNumber = max(1, controller.currentEpisode)
                HStack(spacing: 4) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                    Text("· \(String(format: "%02d", episodeNumber))")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }

            if !isFullscreen {
                PlayerDanmakuButton(danmaku: danmaku, toolbarHitSize: toolbarHitSize, l2SymbolSize: l2SymbolSize, onTap: onDanmakuButtonTap)
            }

            HStack(spacing: 4) {
                if SyncplayManager.shared.isConnected {
                    Button {
                        onOpenSyncPlay()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 11, weight: .semibold))
                            if SyncplayManager.shared.rttMs > 0 {
                                Text("\(SyncplayManager.shared.rttMs)ms")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "一起看状态"))
                }
                PlayerSkipForwardButton(surface: surface, controls: controls, toolbarHitSize: toolbarHitSize)
                if pictureInPictureSupported {
                    pictureInPictureButton
                }
                if isFullscreen {
                    collectButton
                }
                sleepTimerButton
                    .overlay(alignment: .top) {
                        if isFullscreen, let sleepTimerEnd = menu.sleepTimerEnd {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let remaining = max(0, Int(sleepTimerEnd.timeIntervalSince(context.date)))
                                Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.85))
                                    .fixedSize()
                                    .accessibilityLabel(String(localized: "定时关闭"))
                            }
                            .offset(y: 6 - topPadding)
                            .allowsHitTesting(false)
                        }
                    }
                moreMenu()
            }
            .fixedSize()
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .padding(.top, topPadding)
        .overlay(alignment: .top) {
            if isFullscreen {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    fullscreenStatusLine(date: context.date)
                }
                .padding(.top, 6)
                .allowsHitTesting(false)
            }
        }
    }

    // 标题两侧给时间、电量留出位置，开启定时关闭时右侧还要放倒数，标题始终居中。
    private var statusTitleSideReserve: CGFloat {
        max(leadingPadding + 60, trailingPadding + 100)
    }

    private var episodeHeading: String {
        controller.currentEpisodeTitle ?? ""
    }

    private func fullscreenStatusLine(date: Date) -> some View {
        ZStack {
            if !episodeHeading.isEmpty {
                Text(episodeHeading)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, statusTitleSideReserve)
            }
            HStack(spacing: 6) {
                Text(date, format: .dateTime.hour().minute())
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 0)
                PlayerBatterySymbol()
            }
            .padding(.leading, leadingPadding + PlayerFullscreenMetrics.leadingGlyphInset)
            .padding(.trailing, trailingPadding + PlayerFullscreenMetrics.trailingGlyphInset(toolbarHitSize: toolbarHitSize, symbolSize: l2SymbolSize))
        }
    }

    private var pictureInPictureButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onTogglePictureInPicture()
        } content: {
            Image(systemName: pictureInPictureActive ? "pip.exit" : "pip.enter")
                .playerIcon(pointSize: max(12, l2SymbolSize - 2), weight: .medium, optical: .detailed)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(pictureInPictureActive ? String(localized: "退出画中画") : String(localized: "画中画"))
    }

    private var sleepTimerButton: some View {
        let isRunning = sleepTimerRemaining != nil
        return PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                selection: .init(options: [SystemMenuButton.Selection.Option(
                    title: String(localized: "不开启"),
                    isSelected: sleepTimerMinutes == nil
                ) {
                    onCancelSleepTimer()
                }] + [15, 30, 60, 90].map { minutes in
                    SystemMenuButton.Selection.Option(
                        title: sleepTimerItemTitle(minutes),
                        isSelected: sleepTimerMinutes == minutes
                    ) {
                        onStartSleepTimer(minutes)
                    }
                }),
                title: nil,
                symbol: isRunning ? "moon.zzz.fill" : "timer",
                accessibilityLabel: String(localized: "定时关闭，到点暂停并退出播放页"),
                tint: .white,
                symbolSize: isRunning ? l2SymbolSize : 17.4,
                symbolWeight: .medium,
                symbolOptical: isRunning ? .solid : .standard,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var sleepTimerRemaining: Int? {
        sleepTimerRemaining(at: Date())
    }

    private func sleepTimerRemaining(at date: Date) -> Int? {
        guard let sleepTimerEnd = menu.sleepTimerEnd else { return nil }
        return max(0, Int(sleepTimerEnd.timeIntervalSince(date)))
    }

    private var sleepTimerMinutes: Int? {
        menu.sleepTimerChosenMinutes
    }

    private func sleepTimerItemTitle(_ minutes: Int) -> String {
        if menu.sleepTimerChosenMinutes == minutes,
           let remaining = sleepTimerRemaining {
            return String(format: "%02d:%02d", remaining / 60, remaining % 60)
        }
        return String(localized: "\(String(describing: minutes)) 分钟")
    }

    private var collectButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                items: collectMenuItems,
                title: nil,
                symbol: collectSymbolName,
                accessibilityLabel: String(localized: "追番状态"),
                tint: .white,
                symbolSize: l2SymbolSize,
                symbolWeight: .medium,
                symbolOptical: collectSymbolOptical,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var collectMenuItems: [SystemMenuButton.Item] {
        var items = CollectType.enabledCases.map { type in
            SystemMenuButton.Item(
                title: type.buttonTitle,
                symbol: type.statusSymbol,
                isChecked: currentCollectType == type
            ) {
                onApplyCollectType(type)
            }
        }
        if currentCollectType != .none {
            items.append(
                SystemMenuButton.Item(
                    title: String(localized: "取消追番"),
                    symbol: "trash",
                    isDestructive: true
                ) {
                    onApplyCollectType(.none)
                }
            )
        }
        return items
    }

    private var collectSymbolOptical: PlayerIconOptical {
        switch currentCollectType {
        case .watching, .wish, .dropped: .solid
        default: .standard
        }
    }
}

// 电量图标随电量、充电和低电量/省电模式变化，不显示百分比；拿不到电量（模拟器、Mac）时不显示。
private struct PlayerBatterySymbol: View {
    @State private var level: Float = -1
    @State private var batteryState: UIDevice.BatteryState = .unknown
    @State private var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        ZStack {
            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .medium))
                    .imageScale(.medium)
                    .foregroundStyle(symbolColor)
                    .accessibilityLabel(Text("电池电量"))
            }
        }
        .frame(minWidth: 1, minHeight: 1)
        .task {
            refresh()
            if level < 0 || batteryState == .unknown {
                try? await Task.sleep(for: .milliseconds(250))
                refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private var isCharging: Bool {
        batteryState == .charging || batteryState == .full
    }

    private var percent: Double? {
        guard level >= 0 else { return nil }
        return Double(min(max(level, 0), 1)) * 100
    }

    private var symbolColor: Color {
        if isCharging {
            return .green
        }
        if let percent, percent < 20 {
            return .red
        }
        if isLowPowerMode {
            return .yellow
        }
        return .white.opacity(0.85)
    }

    private var symbolName: String? {
        guard let percent, batteryState != .unknown else { return nil }
        let step: Int
        switch percent {
        case ..<10: step = 0
        case ..<35: step = 25
        case ..<60: step = 50
        case ..<85: step = 75
        default: step = 100
        }
        let suffix = isCharging ? ".bolt" : ""
        return ["battery.\(step)percent\(suffix)", "battery.100percent\(suffix)", "battery.100percent", "battery.fill"]
            .first { UIImage(systemName: $0) != nil }
    }

    private func refresh() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        level = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

struct PlayerDanmakuButton: View {
    var danmaku: PlayerDanmakuModel
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    var onTap: () -> Void

    var body: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onTap()
        } content: {
            Image(systemName: danmaku.danmakuEnabled ? "text.bubble.fill" : "text.bubble")
                .playerIcon(
                    pointSize: l2SymbolSize,
                    weight: .medium,
                    optical: danmaku.danmakuEnabled ? .solid : .standard
                )
                .foregroundStyle(.white)
        }
        .accessibilityLabel(danmaku.danmakuEnabled ? String(localized: "关闭弹幕") : String(localized: "打开弹幕"))
    }
}

struct PlayerDanmakuSettingsButton: View {
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    var colorScheme: ColorScheme
    var onTap: () -> Void

    var body: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onTap()
        } content: {
            Image(uiImage: PlayerDanmakuSettingsIcon.image(colorScheme: colorScheme))
                .renderingMode(.template)
                .playerIcon(pointSize: l2SymbolSize, weight: .medium)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(String(localized: "弹幕设置"))
    }
}

struct PlayerSkipForwardButton: View {
    var surface: PlayerSurfaceModel
    var controls: PlayerControlModel
    var toolbarHitSize: CGFloat

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        skipButton(seconds: settings.buttonSkipTime, isForward: true)
            .gesture(
                LongPressGesture(minimumDuration: 1.0)
                    .onEnded { _ in controls.presentSkipSecondsDialog(currentSeconds: settings.buttonSkipTime) }
                    .exclusively(
                        before: TapGesture().onEnded {
                            surface.skipForward(seconds: Double(settings.buttonSkipTime))
                        }
                    )
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "快进"))
            .accessibilityHint(String(localized: "快进\(String(describing: settings.buttonSkipTime))秒，长按修改时间"))
            .accessibilityAddTraits(.isButton)
    }

    private func skipButton(seconds: Int, isForward: Bool) -> some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            ZStack {
                Image(systemName: isForward ? "goforward" : "gobackward")
                    .playerIcon(pointSize: 17, weight: .medium, optical: .detailed)
                    .foregroundStyle(.white)
                Text("\(seconds)")
                    .font(.system(size: 8, weight: .regular).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.white)
                    .offset(y: 1.0)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
    }
}

enum PlayerDanmakuSettingsIcon {
    @MainActor private static var cachedIcons: [String: UIImage] = [:]

    @MainActor static func image(colorScheme: ColorScheme) -> UIImage {
        let key = colorScheme == .dark ? "dark" : "light"
        if let cached = Self.cachedIcons[key] { return cached }
        let rendered = Self.renderIcon(scheme: colorScheme)
        Self.cachedIcons[key] = rendered
        return rendered
    }

    @MainActor private static func renderIcon(scheme: ColorScheme) -> UIImage {
        let dark = scheme == .dark
        let renderer = ImageRenderer(
            content: DanmakuSettingsGlyph(color: dark ? .white : .black)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = 3
        return (renderer.uiImage ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }
}
