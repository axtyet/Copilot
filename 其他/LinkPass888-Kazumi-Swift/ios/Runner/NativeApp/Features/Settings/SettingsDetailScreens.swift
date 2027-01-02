import SwiftUI
import UIKit
import UserNotifications

private struct KazumiSettingsDetailStyle: ViewModifier {
    let title: LocalizedStringKey
    var onGlass = false
    var inPlayerPanel = false

    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if inPlayerPanel {
            content
                .scrollEdgeEffectStyle(.soft, for: .top)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
                .scrollContentBackground(.hidden)
        } else {
        content
            .scrollEdgeEffectStyle(.soft, for: .top)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .settingsDetailNavigationTitle(title, .large)
            .scrollContentBackground(.hidden)
            .background {
                if !onGlass {
                    KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea()
                }
            }
        }
    }
}

extension View {
    func kazumiSettingsDetail(
        _ title: LocalizedStringKey,
        onGlass: Bool = false,
        inPlayerPanel: Bool = false
    ) -> some View {
        modifier(KazumiSettingsDetailStyle(
            title: title,
            onGlass: onGlass,
            inPlayerPanel: inPlayerPanel
        ))
    }
}

// MARK: - 播放设置

struct PlayerSettingsScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @State private var isConfirmingRestore = false
    @State private var showRestoredToast = false

    var body: some View {
        Form {
            Section {
                Group {
                    Toggle("硬件解码", isOn: hardwareDecodeBinding)
                    Picker("硬件解码模式", selection: hardwareDecodeModeBinding) {
                        ForEach(HardwareDecodeMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(!settings.hardwareDecodeEnabled || settings.backgroundAutoPiP)
                    Picker("超分辨率", selection: superResolutionBinding) {
                        ForEach(SuperResolutionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Picker("低内存模式", selection: lowMemoryModeBinding) {
                        ForEach(LowMemoryMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("解码与渲染")
            } footer: {
                Text("解码设置重新打开播放器后生效。直通为零拷贝；非直通会多一次内存拷贝。开启「后台自动画中画」时固定使用非直通模式。")
            }
            Section {
                Group {
                    Toggle("切后台继续播放音频", isOn: backgroundPlaybackBinding)
                    Toggle("后台自动画中画", isOn: backgroundAutoPiPBinding)
                    Toggle("回到前台自动播放", isOn: resumeOnForegroundBinding)
                    Toggle("自动连播", isOn: autoPlayNextBinding)
                    Toggle("自动跳转到上次播放位置", isOn: playResumeBinding)
                    Toggle("隐身模式", isOn: privateModeBinding)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("播放行为")
            } footer: {
                Text("开启隐身模式后不保留观看记录")
            }
            Section("播放参数") {
                Group {
                    Picker("默认倍速", selection: playSpeedBinding) {
                        ForEach(PlaybackSpeed.all, id: \.self) { speed in
                            Text(PlaybackSpeed.label(speed)).tag(speed)
                        }
                    }
                    row {
                        Stepper(value: buttonSkipTimeBinding, in: 5...90, step: 1) {
                            LabeledContent("跳过时长", value: String(localized: "\(String(describing: settings.buttonSkipTime)) 秒"))
                        }
                    }
                    row {
                        HStack {
                            Text("控制栏消失时间")
                            Spacer(minLength: 8)
                            Text(controlBarHideLabel)
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: controlBarHideBinding, in: 1...10, step: 0.5)
                    }
                    row {
                        Picker("默认视频比例", selection: aspectRatioBinding) {
                            ForEach(PlayerAspectRatioMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }
            Section {
                Group {
                    row {
                        Picker("双击快进/快退时长", selection: doubleTapSkipTimeBinding) {
                            Text("关闭").tag(0)
                            ForEach(Self.doubleTapSkipOptions, id: \.self) { seconds in
                                Text(String(localized: "\(String(describing: seconds)) 秒")).tag(seconds)
                            }
                        }
                        .accessibilityHint(String(localized: "关闭后两侧双击改为播放或暂停"))
                    }
                    Toggle("双击播放/暂停", isOn: doubleTapPlayPauseGestureBinding)
                    row {
                        Picker("长按倍速播放", selection: longPressSpeedBinding) {
                            Text("关闭").tag(0.0)
                            ForEach(PlaybackSpeed.all, id: \.self) { speed in
                                Text(PlaybackSpeed.label(speed)).tag(speed)
                            }
                        }
                        .accessibilityHint(String(localized: "关闭后长按画面不再加速"))
                    }
                    Toggle("横向滑动调整进度", isOn: horizontalSeekGestureBinding)
                    Toggle("竖向滑动调音量和亮度", isOn: brightnessVolumeGestureBinding)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("手势设置")
            } footer: {
                Text("关闭双击快进/快退后，画面两侧双击改为播放或暂停。")
            }
            Section {
                Group {
                    Toggle(
                        "AniSkip 片头片尾",
                        isOn: Binding(
                            get: { settings.aniSkipLookup },
                            set: { settings.aniSkipLookup = $0 }
                        )
                    )
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("片头片尾")
            } footer: {
                Text("在线查询 AniSkip 社区时间轴，进入片头/片尾时提示跳过")
            }
            Section {
                Toggle(
                    "截图写入番剧关键词",
                    isOn: Binding(
                        get: { settings.screenshotKeywordsEnabled },
                        set: { settings.screenshotKeywordsEnabled = $0 }
                    )
                )
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } footer: {
                Text("保存截图时写入番剧名、集数和播放时刻三个图片关键词。")
            }
            Section {
                Group {
                    Button {
                        isConfirmingRestore = true
                    } label: {
                        Text("恢复默认设置")
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }
        }
        .kazumiSettingsDetail("播放设置")
        .confirmationDialog(
            "恢复默认播放设置",
            isPresented: $isConfirmingRestore,
            titleVisibility: .visible
        ) {
            Button("恢复", role: .destructive) {
                settings.resetPlayerSettings()
                withAnimation { showRestoredToast = true }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { showRestoredToast = false }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("播放设置将恢复为默认值。")
        }
        .overlay(alignment: .top) {
            if showRestoredToast {
                Text("已恢复默认播放设置")
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
        }
    }

    private var autoPlayNextBinding: Binding<Bool> {
        Binding(get: { settings.autoPlayNext }, set: { settings.autoPlayNext = $0 })
    }

    private var playResumeBinding: Binding<Bool> {
        Binding(get: { settings.playResume }, set: { settings.playResume = $0 })
    }

    private var backgroundPlaybackBinding: Binding<Bool> {
        Binding(get: { settings.backgroundPlayback }, set: { settings.backgroundPlayback = $0 })
    }

    private var backgroundAutoPiPBinding: Binding<Bool> {
        Binding(get: { settings.backgroundAutoPiP }, set: { settings.backgroundAutoPiP = $0 })
    }

    private var resumeOnForegroundBinding: Binding<Bool> {
        Binding(get: { settings.resumeOnForeground }, set: { settings.resumeOnForeground = $0 })
    }

    private var brightnessVolumeGestureBinding: Binding<Bool> {
        Binding(
            get: { settings.brightnessVolumeGesture },
            set: { settings.brightnessVolumeGesture = $0 }
        )
    }

    private var hardwareDecodeBinding: Binding<Bool> {
        Binding(
            get: { settings.hardwareDecodeEnabled },
            set: { settings.hardwareDecodeEnabled = $0 }
        )
    }

    private var hardwareDecodeModeBinding: Binding<HardwareDecodeMode> {
        Binding(
            get: { settings.backgroundAutoPiP ? .videotoolboxCopy : settings.hardwareDecodeMode },
            set: { newValue in
                guard !settings.backgroundAutoPiP else { return }
                settings.hardwareDecodeMode = newValue
            }
        )
    }

    private var lowMemoryModeBinding: Binding<LowMemoryMode> {
        Binding(
            get: { settings.lowMemoryMode },
            set: { settings.lowMemoryMode = $0 }
        )
    }

    private var privateModeBinding: Binding<Bool> {
        Binding(get: { settings.privateMode }, set: { settings.privateMode = $0 })
    }

    private var playSpeedBinding: Binding<Double> {
        Binding(get: { settings.playSpeed }, set: { settings.playSpeed = $0 })
    }

    private var doubleTapPlayPauseGestureBinding: Binding<Bool> {
        Binding(
            get: { settings.doubleTapPlayPauseGestureEnabled },
            set: { settings.doubleTapPlayPauseGestureEnabled = $0 }
        )
    }

    private var horizontalSeekGestureBinding: Binding<Bool> {
        Binding(
            get: { settings.horizontalSeekGestureEnabled },
            set: { settings.horizontalSeekGestureEnabled = $0 }
        )
    }

    private static let doubleTapSkipOptions = SettingsStore.skipSecondTiers

    private var doubleTapSkipTimeBinding: Binding<Int> {
        Binding(
            get: {
                settings.doubleTapSkipGestureEnabled
                    ? SettingsStore.nearestSkipSecond(settings.doubleTapSkipTime)
                    : 0
            },
            set: { seconds in
                if seconds == 0 {
                    settings.doubleTapSkipGestureEnabled = false
                } else {
                    settings.doubleTapSkipTime = SettingsStore.nearestSkipSecond(seconds)
                    settings.doubleTapSkipGestureEnabled = true
                }
            }
        )
    }

    private var longPressSpeedBinding: Binding<Double> {
        Binding(
            get: { settings.longPressSpeedGestureEnabled ? settings.longPressSpeed : 0 },
            set: { speed in
                if speed == 0 {
                    settings.longPressSpeedGestureEnabled = false
                } else {
                    settings.longPressSpeed = speed
                    settings.longPressSpeedGestureEnabled = true
                }
            }
        )
    }

    private var buttonSkipTimeBinding: Binding<Int> {
        Binding(
            get: { settings.buttonSkipTime },
            set: { settings.buttonSkipTime = min(90, max(1, $0)) }
        )
    }

    private var controlBarHideBinding: Binding<Double> {
        Binding(
            get: { Double(settings.playerControllerLayerDisappearTime) / 1000 },
            set: { settings.playerControllerLayerDisappearTime = Int(($0 * 1000).rounded()) }
        )
    }

    private var controlBarHideLabel: String {
        let seconds = Double(settings.playerControllerLayerDisappearTime) / 1000
        return seconds == seconds.rounded()
            ? String(localized: "\(String(describing: Int(seconds))) 秒")
            : String(format: String(localized: "%.1f 秒"), seconds)
    }

    private var superResolutionBinding: Binding<SuperResolutionMode> {
        Binding(
            get: { settings.superResolutionMode },
            set: { settings.superResolutionMode = $0 }
        )
    }

    private var aspectRatioBinding: Binding<PlayerAspectRatioMode> {
        Binding(
            get: { settings.defaultAspectRatio },
            set: { settings.defaultAspectRatio = $0 }
        )
    }
}

// MARK: - 弹幕设置

private struct DanmakuRequestHeaderRow: Identifiable {
    let id = UUID()
    var name = ""
    var value = ""
}

struct DanmakuSettingsScreen: View {
    var isSlim = false
    var inPlayerPanel = false
    private var rowBackground: Color {
        isSlim ? KazumiPalette.glassSurface : KazumiPalette.groupedRow(for: colorScheme)
    }
    private var sectionCaptionColor: Color {
        isSlim ? KazumiPalette.glassSecondaryText : Color.secondary
    }
    @Environment(SettingsStore.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.settingsDetailPush) private var settingsDetailPush
    @Environment(\.colorScheme) private var colorScheme
    @State private var isConfirmingRestore = false
    @State private var showRestoredToast = false
    @State private var isDanmakuAPIConfigExpanded = false
    @State private var danmakuAPIURLText = ""
    @State private var danmakuAPIRequestHeaderRows: [DanmakuRequestHeaderRow] = []
    @State private var danmakuAPIConfigError: String?
    @State private var danmakuAPIToast: LocalizedStringKey?
    @State private var danmakuAPIBanner: KazumiBannerState?
    @State private var isDanmakuAPITesting = false
    @State private var didPrefillDanmakuAPIConfig = false

    var body: some View {
        settingsForm
    }

    private var settingsForm: some View {
        Form {
            if !isSlim {
            Section("弹幕来源") {
                Group {
                    Toggle(isOn: biliBiliSourceBinding) {
                        Label("BiliBili", systemImage: "tv")
                    }
                    Toggle(isOn: gamerSourceBinding) {
                        Label("Gamer", systemImage: "gamecontroller")
                    }
                    Toggle(isOn: danDanSourceBinding) {
                        Label("弹弹play", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                .listRowBackground(rowBackground)
            }
            }
            Section {
                Group {
                    if inPlayerPanel {
                        DanmakuShieldEditor(onGlass: isSlim)
                    } else if let settingsDetailPush {
                        Button {
                            settingsDetailPush.push(.danmakuShield)
                        } label: {
                            HStack(spacing: 8) {
                                Label("关键词屏蔽", systemImage: "eye.slash")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        NavigationLink {
                            DanmakuShieldScreen()
                        } label: {
                            Label("关键词屏蔽", systemImage: "eye.slash")
                        }
                    }
                }
                .listRowBackground(rowBackground)
            } header: {
                if inPlayerPanel {
                    Text("关键词屏蔽")
                        .foregroundStyle(sectionCaptionColor)
                }
            } footer: {
                Text("按关键词过滤掉不想看的弹幕，规则可同步到 WebDAV。")
                    .foregroundStyle(sectionCaptionColor)
            }
            Section {
                Group {
                    Toggle("显示弹幕", isOn: enabledBinding)
                    sliderRow(
                        title: "弹幕区域",
                        value: "\(Int((settings.danmakuArea * 100).rounded()))%",
                        binding: areaBinding,
                        range: 0...1,
                        step: 0.125
                    )
                    sliderRow(
                        title: "弹幕持续时间",
                        value: String(localized: "\(String(describing: Int(settings.danmakuDuration.rounded()))) 秒"),
                        binding: durationBinding,
                        range: 2...16,
                        step: 1
                    )
                    sliderRow(
                        title: "弹幕行高",
                        value: String(format: "%.1f", settings.danmakuLineHeight),
                        binding: lineHeightBinding,
                        range: 0...3,
                        step: 0.1
                    )
                    Toggle("弹幕跟随视频倍速", isOn: followSpeedBinding)
                    Toggle("顶部弹幕", isOn: topBinding)
                    Toggle("底部弹幕", isOn: bottomBinding)
                    Toggle("滚动弹幕", isOn: scrollBinding)
                    Toggle("弹幕叠加绘制", isOn: massiveBinding)
                    Toggle("弹幕去重", isOn: dedupBinding)
                }
                .listRowBackground(rowBackground)
            } header: {
                Text("弹幕显示")
                    .foregroundStyle(sectionCaptionColor)
            }
            Section {
                Group {
                    Toggle("弹幕描边", isOn: borderBinding)
                    sliderRow(
                        title: "弹幕描边粗细",
                        value: String(format: "%.1f", settings.danmakuBorderSize),
                        binding: borderSizeBinding,
                        range: 0.1...3,
                        step: 0.1
                    )
                    Toggle("弹幕颜色", isOn: colorBinding)
                    sliderRow(
                        title: "字体大小",
                        value: "\(Int(settings.danmakuFontSize.rounded()))",
                        binding: fontSizeBinding,
                        range: 10...48,
                        step: 1
                    )
                    sliderRow(
                        title: "字体字重",
                        value: "\(settings.danmakuFontWeight)",
                        binding: fontWeightBinding,
                        range: 1...9,
                        step: 1
                    )
                    sliderRow(
                        title: "弹幕不透明度",
                        value: "\(Int((settings.danmakuOpacity * 100).rounded()))%",
                        binding: opacityBinding,
                        range: 0.1...1,
                        step: 0.05
                    )
                }
                .listRowBackground(rowBackground)
            } header: {
                Text("弹幕样式")
                    .foregroundStyle(sectionCaptionColor)
            }
            if !isSlim {
            Section {
                Group {
                    HStack(alignment: .center, spacing: 8) {
                        Text("API 地址")
                            .frame(width: 80, alignment: .leading)

                        TextField("内置", text: $danmakuAPIURLText)
                            .multilineTextAlignment(.leading)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: danmakuAPIURLText) {
                                danmakuAPIConfigError = nil
                            }
                            .padding(.trailing, settings.hasCustomDanmakuAPI ? 52 : 0)
                    }
                    .overlay(alignment: .trailing) {
                        if settings.hasCustomDanmakuAPI {
                            Button {
                                restorePackagedDanmakuAPIConfig()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 17))
                            }
                            .buttonStyle(.borderless)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .accessibilityLabel(String(localized: "恢复安装包内置配置"))
                            .disabled(isDanmakuAPITesting)
                        }
                    }

                    danmakuAPIConfigRow

                    if isDanmakuAPIConfigExpanded {
                        ForEach($danmakuAPIRequestHeaderRows) { $row in
                            VStack(spacing: 0) {
                                HStack(spacing: 8) {
                                    Button(role: .destructive) {
                                        danmakuAPIRequestHeaderRows.removeAll {
                                            $0.id == row.id
                                        }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .font(.system(size: 17))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(String(localized: "删除请求头"))

                                    GeometryReader { proxy in
                                        let nameWidth = max(0, (proxy.size.width - 8) * 0.3)
                                        HStack(spacing: 8) {
                                            TextField("键", text: $row.name)
                                                .frame(width: nameWidth, height: 40)
                                                .textInputAutocapitalization(.never)
                                                .autocorrectionDisabled()
                                                .onChange(of: row.name) {
                                                    danmakuAPIConfigError = nil
                                                }

                                            TextField("值", text: $row.value)
                                                .frame(maxWidth: .infinity, minHeight: 40)
                                                .textInputAutocapitalization(.never)
                                                .autocorrectionDisabled()
                                                .onChange(of: row.value) {
                                                    danmakuAPIConfigError = nil
                                                }
                                        }
                                    }
                                    .frame(height: 40)
                                }
                                .frame(height: 40)
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                            .listRowBackground(rowBackground)
                        }
                        .onMove { from, to in
                            danmakuAPIRequestHeaderRows.move(fromOffsets: from, toOffset: to)
                        }

                        Button {
                            danmakuAPIRequestHeaderRows.append(DanmakuRequestHeaderRow())
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 17))
                                Text("添加请求头")
                                    .font(.system(size: 17))
                            }
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        }
                        .buttonStyle(.borderless)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(rowBackground)

                        if let danmakuAPIConfigError {
                            Text(danmakuAPIConfigError)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Button {
                        saveAndTestDanmakuAPIConfig()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                                .opacity(isDanmakuAPITesting ? 1 : 0)
                            Text(isDanmakuAPITesting ? "正在测试…" : "保存并测试")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    .disabled(isDanmakuAPITesting)
                }
                .listRowBackground(rowBackground)
            } header: {
                Text("自定义弹幕接口")
            } footer: {
                Text("仅兼容 DanDanPlay v2 接口协议；其他格式的第三方接口暂不支持。")
            }
            .animation(nil, value: isDanmakuAPIConfigExpanded)
            Section {
                Group {
                    Button {
                        isConfirmingRestore = true
                    } label: {
                        Text("恢复默认设置")
                    }
                }
                .listRowBackground(rowBackground)
            }
            }
        }
        .kazumiSettingsDetail("弹幕设置", onGlass: isSlim, inPlayerPanel: inPlayerPanel)
        .onAppear { if !isSlim { prefillDanmakuAPIConfig() } }
        .confirmationDialog(
            "恢复默认弹幕设置",
            isPresented: $isConfirmingRestore,
            titleVisibility: .visible
        ) {
            Button("恢复默认", role: .destructive) {
                settings.resetDanmakuSettings()
                withAnimation { showRestoredToast = true }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { showRestoredToast = false }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("弹幕来源、显示和样式设置将恢复为默认值，关键词屏蔽列表不会被清空。")
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let danmakuAPIBanner {
                    KazumiBanner(
                        token: danmakuAPIBanner.id,
                        title: danmakuAPIBanner.title,
                        detail: danmakuAPIBanner.detail,
                        variant: danmakuAPIBanner.variant,
                        mode: danmakuAPIBanner.mode,
                        onDismiss: {
                            withAnimation(.snappy) { self.danmakuAPIBanner = nil }
                        }
                    )
                }
                if showRestoredToast {
                    toastLabel("已恢复默认弹幕设置")
                }
                if let danmakuAPIToast {
                    toastLabel(danmakuAPIToast)
                }
            }
            .padding(.top, 8)
        }
        .animation(.snappy, value: danmakuAPIBanner != nil)
    }

    private func toastLabel(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.thinMaterial, in: Capsule())
            .transition(.opacity)
    }

    private var danmakuAPIConfigRow: some View {
        Button {
            isDanmakuAPIConfigExpanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Text("自定义请求头")
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Text(danmakuAPIRequestHeaderCountText)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                    .rotationEffect(.degrees(isDanmakuAPIConfigExpanded ? 180 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "自定义请求头"))
        .accessibilityValue(danmakuAPIRequestHeaderCountText)
        .accessibilityHint(isDanmakuAPIConfigExpanded ? String(localized: "收起配置") : String(localized: "展开配置"))
    }

    private var danmakuAPIRequestHeaderCountText: String {
        String(localized: "\(danmakuAPIRequestHeaderRows.count) 项")
    }

    private var danmakuAPIConfigSummary: String {
        guard settings.hasCustomDanmakuAPI else {
            return String(localized: "安装包内置")
        }
        let customURL = settings.danmakuAPIURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customURL.isEmpty {
            return URL(string: customURL)?.host ?? customURL
        }
        return String(localized: "自定义请求头")
    }

    private func prefillDanmakuAPIConfig() {
        guard !didPrefillDanmakuAPIConfig else { return }
        didPrefillDanmakuAPIConfig = true
        danmakuAPIURLText = settings.danmakuAPIURL
        let parsed = (try? DanDanRequestHeaders.parse(settings.danmakuAPIRequestHeaders)) ?? [:]
        danmakuAPIRequestHeaderRows = parsed
            .sorted { $0.key < $1.key }
            .map { DanmakuRequestHeaderRow(name: $0.key, value: $0.value) }
    }

    private func saveAndTestDanmakuAPIConfig() {
        let baseURL = danmakuAPIURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestHeaders = danmakuAPIRequestHeaderRows.compactMap { row in
            let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty || !value.isEmpty else { return nil }
            return "\(name): \(value)"
        }.joined(separator: "\n")

        if !baseURL.isEmpty {
            guard let components = URLComponents(string: baseURL),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  components.host != nil
            else {
                danmakuAPIConfigError = String(localized: "API 地址格式错误，请使用 http:// 或 https:// 地址")
                return
            }
        }
        do {
            _ = try DanDanRequestHeaders.parse(requestHeaders)
        } catch {
            danmakuAPIConfigError = error.localizedDescription
            return
        }

        isDanmakuAPITesting = true
        Task { @MainActor in
            do {
                try await DanmakuAPI.testConnection(
                    baseURL: baseURL,
                    requestHeaders: requestHeaders
                )
                settings.danmakuAPIURL = baseURL
                settings.danmakuAPIRequestHeaders = requestHeaders
                danmakuAPIConfigError = nil
                withAnimation(.snappy) {
                    danmakuAPIBanner = KazumiBannerState(
                        title: "连接正常",
                        variant: .success
                    )
                }
            } catch {
                withAnimation(.snappy) {
                    danmakuAPIBanner = KazumiBannerState(
                        title: "连接失败",
                        detail: error.localizedDescription
                    )
                }
            }
            isDanmakuAPITesting = false
        }
    }

    private func restorePackagedDanmakuAPIConfig() {
        danmakuAPIURLText = ""
        danmakuAPIRequestHeaderRows = []
        danmakuAPIConfigError = nil
        settings.danmakuAPIURL = ""
        settings.danmakuAPIRequestHeaders = ""
        flashDanmakuAPI("已恢复安装包内置配置")
    }

    private func flashDanmakuAPI(_ text: LocalizedStringKey) {
        withAnimation { danmakuAPIToast = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { danmakuAPIToast = nil }
        }
    }

    private func sliderRow(
        title: LocalizedStringKey,
        value: String,
        binding: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text(value)
                    .foregroundStyle(.secondary)
            }
            Slider(value: binding, in: range, step: step)
        }
    }

    private func bool(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: keyPath] }, set: { settings[keyPath: keyPath] = $0 })
    }

    private func double(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Double>) -> Binding<Double> {
        Binding(get: { settings[keyPath: keyPath] }, set: { settings[keyPath: keyPath] = $0 })
    }

    private var enabledBinding: Binding<Bool> { bool(\.danmakuEnabled) }
    private var followSpeedBinding: Binding<Bool> { bool(\.danmakuFollowSpeed) }
    private var topBinding: Binding<Bool> { bool(\.danmakuTop) }
    private var bottomBinding: Binding<Bool> { bool(\.danmakuBottom) }
    private var scrollBinding: Binding<Bool> { bool(\.danmakuScroll) }
    private var massiveBinding: Binding<Bool> { bool(\.danmakuMassive) }
    private var dedupBinding: Binding<Bool> { bool(\.danmakuDeduplication) }
    private var borderBinding: Binding<Bool> { bool(\.danmakuBorder) }
    private var colorBinding: Binding<Bool> { bool(\.danmakuColor) }
    private var biliBiliSourceBinding: Binding<Bool> { bool(\.danmakuBiliBiliSource) }
    private var gamerSourceBinding: Binding<Bool> { bool(\.danmakuGamerSource) }
    private var danDanSourceBinding: Binding<Bool> { bool(\.danmakuDanDanSource) }

    private var fontSizeBinding: Binding<Double> { double(\.danmakuFontSize) }
    private var opacityBinding: Binding<Double> { double(\.danmakuOpacity) }
    private var areaBinding: Binding<Double> { double(\.danmakuArea) }
    private var durationBinding: Binding<Double> { double(\.danmakuDuration) }
    private var lineHeightBinding: Binding<Double> { double(\.danmakuLineHeight) }
    private var borderSizeBinding: Binding<Double> { double(\.danmakuBorderSize) }

    private var fontWeightBinding: Binding<Double> {
        Binding(
            get: { Double(settings.danmakuFontWeight) },
            set: { settings.danmakuFontWeight = Int($0.rounded()) }
        )
    }
}

// MARK: - 下载设置

struct DownloadSettingsScreen: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.settingsDetailPush) private var settingsDetailPush
    @Environment(DownloadDirectoryStore.self) private var downloadDirectory
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Group {
                    Button {
                        openDownloadManager()
                    } label: {
                        Label("下载管理", systemImage: "arrow.down.circle")
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } footer: {
                Text("下载管理里可以查看已下载的剧集。")
            }
            Section {
                Group {
                    Button {
                        chooseDirectory()
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text("下载位置")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(downloadDirectory.displayName)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                                    .lineLimit(2)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("下载位置")
                                    .foregroundStyle(.primary)
                                Text(downloadDirectory.displayName)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if downloadDirectory.hasCustomSelection {
                        Button("恢复默认") {
                            downloadDirectory.reset()
                            message = nil
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } footer: {
                if let message {
                    Text(message)
                } else if downloadDirectory.customUnavailable {
                    Text("这个文件夹现在打不开，下载仍存在文件 App 内。把 App 完全关掉重开一次，或重新选一次文件夹。")
                } else {
                    Text("侧载安装可能无法正常更改，这是已知问题。换位置只对之后下载的剧集生效，之前的不会跟着搬。")
                }
            }

            Section {
                Group {
                    row {
                        Stepper(value: parallelEpisodesBinding, in: 1...5, step: 1) {
                            LabeledContent("同时下载", value: String(localized: "\(String(describing: settings.downloadParallelEpisodes)) 集"))
                        }
                    }
                    row {
                        Stepper(value: parallelSegmentsBinding, in: 1...10, step: 1) {
                            LabeledContent("每集同时下载", value: String(localized: "\(String(describing: settings.downloadParallelSegments)) 个分片"))
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("并发")
            } footer: {
                Text("同时下载几集，和每一集内部同时拉几个分片。改完立刻对之后开始的部分生效，已经在下的一集不会重新排。")
            }
        }
        .kazumiSettingsDetail("下载设置")
    }

    private func openDownloadManager() {
        if let settingsDetailPush {
            settingsDetailPush.push(.download)
        } else {
            router.push(.download)
        }
    }

    private func chooseDirectory() {
        downloadDirectory.choose { result in
            switch result {
            case .success:
                message = nil
            case .failure(let error):
                if let pickerError = error as? DocumentPickerBridge.PickerError,
                   case .cancelled = pickerError { return }
                message = error.localizedDescription
            }
        }
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
        }
    }

    private var parallelEpisodesBinding: Binding<Int> {
        Binding(
            get: { settings.downloadParallelEpisodes },
            set: { settings.downloadParallelEpisodes = min(5, max(1, $0)) }
        )
    }

    private var parallelSegmentsBinding: Binding<Int> {
        Binding(
            get: { settings.downloadParallelSegments },
            set: { settings.downloadParallelSegments = min(10, max(1, $0)) }
        )
    }
}

// MARK: - 通知设置

struct NotificationSettingsScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @State private var permission: UNAuthorizationStatus = .notDetermined
    @State private var isBusy = false
    @State private var isShowingSchedule = false

    var body: some View {
        Form {
            Section {
                Group {
                    Button {
                        Task { await handlePermissionTap() }
                    } label: {
                        HStack {
                            Text("通知权限")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(permissionLabel)
                                .foregroundStyle(permission == .authorized ? Color.secondary : Color.orange)
                        }
                    }
                    .disabled(isBusy)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("通知权限")
            } footer: {
                Text(permissionCaption)
            }

            Section {
                Group {
                    Picker("提醒范围", selection: scopeBinding) {
                        Text("关闭").tag(false)
                        Text("我在追的动画").tag(true)
                    }
                    .pickerStyle(.menu)
                    .disabled(isBusy)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } footer: {
                Text("「我在追的动画」包含所有标记「在看」的番剧。")
            }

            Section {
                Group {
                    Button {
                        isShowingSchedule = true
                    } label: {
                        HStack {
                            Text("查看排程")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(scheduledSummary)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .disabled(isBusy)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("通知排程")
            } footer: {
                Text("按追番列表里每部番的放送时刻排定，最多排未来 7 天。")
            }
        }
        .kazumiSettingsDetail("通知设置")
        .task { await refreshPermission() }
        .sheet(isPresented: $isShowingSchedule) {
            UpdateScheduleSheet()
        }
        .onChange(of: settings.updateNotificationEnabled) { _, _ in
            Task { await environment.refreshUpdateNotifications() }
        }
    }

    private var scopeBinding: Binding<Bool> {
        Binding(
            get: { settings.updateNotificationEnabled },
            set: { newValue in
                if newValue {
                    Task { await enableScope() }
                } else {
                    settings.updateNotificationEnabled = false
                }
            }
        )
    }

    private func enableScope() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let outcome = await UpdateNotificationScheduler.shared.ensurePermission()
        await refreshPermission()
        switch outcome {
        case .granted:
            settings.updateNotificationEnabled = true
            await environment.refreshUpdateNotifications()
        case .asked:
            settings.updateNotificationEnabled = false
        case .needsSettings:
            settings.updateNotificationEnabled = false
            if let url = URL(string: UIApplication.openSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        }
    }

    private var permissionLabel: LocalizedStringKey {
        switch permission {
        case .authorized, .provisional, .ephemeral: "已允许"
        case .denied: "已关闭"
        case .notDetermined: "未询问"
        @unknown default: "未知"
        }
    }

    private var permissionCaption: LocalizedStringKey {
        switch permission {
        case .authorized, .provisional, .ephemeral:
            "更新提醒会以系统通知送达。"
        case .denied:
            "系统里已经关掉了这个 App 的通知，点这一行去系统设置里打开。"
        case .notDetermined:
            "点这一行申请通知权限。"
        @unknown default:
            "点这一行申请通知权限。"
        }
    }

    private var scheduledSummary: LocalizedStringKey {
        if !settings.updateNotificationEnabled { return "提醒已关闭" }
        return "查看已排定的更新提醒"
    }

    private func refreshPermission() async {
        permission = await UpdateNotificationScheduler.shared.authorizationStatus()
    }

    private func handlePermissionTap() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let outcome = await UpdateNotificationScheduler.shared.ensurePermission()
        await refreshPermission()
        switch outcome {
        case .granted:
            await environment.refreshUpdateNotifications()
        case .asked:
            break
        case .needsSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        }
    }
}

private struct UpdateScheduleSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(SettingsStore.self) private var settings
    @State private var items: [ScheduledUpdateNotification] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            List {
                if isLoading && items.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(String(localized: "正在同步通知排程…"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else if items.isEmpty {
                    Text(String(localized: "当前没有已排定的提醒。\n标记「在看」的番剧在未来 7 天内有更新时间数据时，会自动排定。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.body)
                            .font(.subheadline)
                        Text(Self.format(item.fireAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("通知排程")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await reload(forceRefresh: true)
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            await reload(forceRefresh: false)
        }
    }

    private func reload(forceRefresh: Bool) async {
        isLoading = true
        defer { isLoading = false }
        if forceRefresh {
            await environment.refreshUpdateNotifications()
        } else {
            await environment.settlePendingUpdateNotifications()
        }
        var current = await UpdateNotificationScheduler.shared.scheduledNotifications()
        if current.isEmpty,
           !forceRefresh,
           settings.updateNotificationEnabled,
           !environment.library.watchingEntries.isEmpty {
            await environment.refreshUpdateNotifications()
            current = await UpdateNotificationScheduler.shared.scheduledNotifications()
        }
        items = current
    }

    private static func format(_ date: Date) -> String {
        let day = date.formatted(Date.FormatStyle(date: .complete, time: .omitted))
        return "\(day) \(KazumiTimeText.clock(date))"
    }
}

// MARK: - 外观设置

struct ThemeSettingsScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme

    private static let startupPages: [(value: String, title: String)] = [
        ("/tab/popular/", "推荐"),
        ("/tab/timeline/", "时间表"),
        ("/tab/collect/", "追番"),
        ("/tab/my/", "我的"),
    ]

    var body: some View {
        Form {
            Section("主题") {
                Group {
                    row {
                        Picker("应用主题", selection: themeBinding) {
                            ForEach(KazumiThemeMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                    }
                    row {
                        Button {
                            router.isShowingThemeColorSheet = true
                        } label: {
                            HStack {
                                Label("强调色", systemImage: "paintpalette")
                                Spacer()
                                Text(settings.themeColor.title)
                                    .foregroundStyle(.secondary)
                                KazumiThemeColorSwatch(color: settings.themeColor, size: 18)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }
            Section("启动") {
                Group {
                    Picker("打开时进入", selection: startupBinding) {
                        ForEach(Self.startupPages, id: \.value) { page in
                            Text(page.title).tag(page.value)
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }
            Section("显示效果") {
                Group {
                    Toggle("OLED优化", isOn: oledBinding)
                    Toggle("触感反馈", isOn: hapticBinding)
                    #if !targetEnvironment(macCatalyst)
                    Toggle("上滑时缩小底部标签栏", isOn: tabBarBinding)
                    #endif
                    Toggle(isOn: searchNSFWBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("搜索结果显示 NSFW")
                            Text("开启后主动搜索会使用 Bangumi Token，并显示受限条目")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: showRatingBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("显示评分")
                            Text("关闭后隐藏概览和时间表里的评分信息")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: timelineShowCountBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("时间表番剧计数")
                            Text("关闭后时间表的星期换成普通标签栏")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }
        }
        .kazumiSettingsDetail("外观与界面")
    }

    private var themeBinding: Binding<KazumiThemeMode> {
        Binding(get: { settings.themeMode }, set: { settings.themeMode = $0 })
    }

    private var oledBinding: Binding<Bool> {
        Binding(get: { settings.oledEnhance }, set: { settings.oledEnhance = $0 })
    }

    private var hapticBinding: Binding<Bool> {
        Binding(
            get: { settings.hapticFeedbackEnabled },
            set: { settings.hapticFeedbackEnabled = $0 }
        )
    }

    private var searchNSFWBinding: Binding<Bool> {
        Binding(
            get: { settings.searchNSFWEnabled },
            set: { settings.searchNSFWEnabled = $0 }
        )
    }

    private var showRatingBinding: Binding<Bool> {
        Binding(get: { settings.showRating }, set: { settings.showRating = $0 })
    }

    private var timelineShowCountBinding: Binding<Bool> {
        Binding(
            get: { settings.timelineShowCount },
            set: { settings.timelineShowCount = $0 }
        )
    }

    private var tabBarBinding: Binding<Bool> {
        Binding(
            get: { settings.tabBarShrinkOnScroll },
            set: { settings.tabBarShrinkOnScroll = $0 }
        )
    }

    private var startupBinding: Binding<String> {
        Binding(
            get: { settings.defaultStartupPage },
            set: { settings.defaultStartupPage = $0 }
        )
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
        }
    }
}

// MARK: - 界面设置

// MARK: - 网络设置

struct NetworkSettingsScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @State private var banner: KazumiBannerState?
    @State private var isProxyConfigExpanded = false
    @State private var proxyAddressText = ""
    @State private var proxyTestText = ""
    @State private var proxyAddressError: String?
    @FocusState private var proxyAddressFocused: Bool
    @State private var isProxyTesting = false

    var body: some View {
        Form {
            Section {
                Group {
                    BangumiSubjectAccelerationMenu(asListRows: true)
                    BangumiTimelineAccelerationMenu(asListRows: true)
                    BangumiSearchAccelerationMenu(asListRows: true)
                    ImageAccelerationMenu(asListRows: true)
                    RulesMirrorMenu(asListRows: true)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("访问加速")
            } footer: {
                Text("评论、开启 NSFW 后的搜索、受限条目与收藏同步始终直连官方，不经过镜像。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Group {
                    Toggle("启用代理", isOn: proxyEnabledBinding)

                    proxyConfigRow

                    if isProxyConfigExpanded {
                        HStack(alignment: .top, spacing: 8) {
                            Text("代理地址")
                                .frame(width: 72, alignment: .leading)

                            VStack(alignment: .leading, spacing: 4) {
                                TextField("请填入代理地址", text: $proxyAddressText)
                                    .multilineTextAlignment(.leading)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .focused($proxyAddressFocused)
                                    .onChange(of: proxyAddressText) {
                                        proxyAddressError = nil
                                    }

                                if let proxyAddressError {
                                    Text(proxyAddressError)
                                        .foregroundStyle(.red)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            Text("测试地址")
                                .frame(width: 72, alignment: .leading)

                            TextField("https://www.google.com", text: $proxyTestText)
                                .multilineTextAlignment(.leading)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }

                        Button {
                            saveAndTestProxy()
                        } label: {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                    .opacity(isProxyTesting ? 1 : 0)
                                Text(isProxyTesting ? "正在测试…" : "保存并测试")
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                        .disabled(isProxyTesting)
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("代理")
            } footer: {
                if let proxyState {
                    Text(proxyState)
                        .foregroundStyle(.secondary)
                }
            }
            .animation(nil, value: isProxyConfigExpanded)
        }
        .kazumiSettingsDetail("网络设置")
        .onAppear { prefillProxyFields() }
        .onChange(of: proxyAddressFocused) { _, focused in
            if !focused { proxyAddressError = proxyAddressProblem }
        }
        .onChange(of: proxyAddressError) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        .overlay(alignment: .top) {
            if let banner {
                KazumiBanner(
                    token: banner.id,
                    title: banner.title,
                    detail: banner.detail,
                    variant: banner.variant,
                    mode: banner.mode,
                    onDismiss: { withAnimation(.snappy) { self.banner = nil } }
                )
            }
        }
        .animation(.snappy, value: banner != nil)
    }

    private var proxyEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.proxyEnabled },
            set: { enabled in
                if enabled, !settings.proxyConfigured {
                    flash("请先在「代理配置」里完成测试")
                    return
                }
                settings.proxyEnabled = enabled
            }
        )
    }

    private func flash(_ text: String) {
        withAnimation(.snappy) {
            banner = KazumiBannerState(title: text, variant: .info, mode: .automatic)
        }
    }

    private var proxyState: LocalizedStringKey? {
        guard settings.proxyEnabled else {
            return nil
        }
        guard settings.proxyConfigured else {
            return "还没测试通过，先展开「代理配置」填地址并测试"
        }
        guard let url = settings.playerProxyURL else {
            return "地址格式不对，展开「代理配置」改一下"
        }
        return "播放内核和 App 内请求都走 \(url)"
    }

    private var proxyConfigRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isProxyConfigExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text("代理配置")
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    Text(proxyConfigSummary)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                        .rotationEffect(.degrees(isProxyConfigExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("代理配置")
            .accessibilityValue(proxyConfigSummary)
            .accessibilityHint(isProxyConfigExpanded ? "收起代理地址" : "展开代理地址")
        }
    }

    private var proxyConfigSummary: String {
        settings.proxyUrl.isEmpty
            ? String(localized: "未填写")
            : (ProxyURL.hostPort(settings.proxyUrl) ?? settings.proxyUrl)
    }

    private func prefillProxyFields() {
        if proxyAddressText.isEmpty {
            proxyAddressText = settings.proxyUrl.isEmpty
                ? "http://"
                : (ProxyURL.formatted(settings.proxyUrl) ?? settings.proxyUrl)
        }
        if proxyTestText.isEmpty {
            proxyTestText = settings.proxyTestUrl.isEmpty
                ? "https://www.google.com"
                : settings.proxyTestUrl
        }
    }

    private var proxyAddressProblem: String? {
        let typed = proxyAddressText.trimmingCharacters(in: .whitespacesAndNewlines)
        var bare = typed
        for prefix in ["http://", "https://"] where bare.lowercased().hasPrefix(prefix) {
            bare.removeFirst(prefix.count)
        }
        if bare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请填入代理地址"
        }
        return ProxyURL.formatted(typed) == nil ? "格式错误，请使用 http://host:port 格式" : nil
    }

    private func saveAndTestProxy() {
        let typed = proxyAddressText.trimmingCharacters(in: .whitespacesAndNewlines)
        proxyAddressError = proxyAddressProblem
        guard let url = ProxyURL.formatted(typed), proxyAddressError == nil else { return }

        let target = proxyTestText.trimmingCharacters(in: .whitespacesAndNewlines)
        let testURL = target.isEmpty ? "https://www.google.com" : target

        isProxyTesting = true
        Task { @MainActor in
            let ok = await ProxyURL.test(proxy: url, target: testURL)
            isProxyTesting = false
            settings.proxyUrl = url
            settings.proxyTestUrl = testURL
            settings.proxyEnabled = true
            if ok {
                settings.proxyConfigured = true
                withAnimation(.snappy) {
                    banner = KazumiBannerState(
                        title: "连接正常",
                        variant: .success
                    )
                }
                KazumiLogBuffer.network("代理测试通过 \(ProxyURL.formatted(url) ?? url)")
            } else {
                settings.proxyConfigured = false
                settings.proxyEnabled = false
                withAnimation(.snappy) {
                    banner = KazumiBannerState(
                        title: "连接失败",
                        detail: "检查地址和端口，或确认代理软件已启动"
                    )
                }
                KazumiLogBuffer.network("代理测试失败 \(ProxyURL.formatted(url) ?? url) -> \(testURL)")
            }
        }
    }
}

// MARK: - 更新设置

struct UpdateSettingsScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Form {
            Section {
                Group {
                    Toggle("应用更新", isOn: autoUpdateBinding)
                    Toggle("规则更新", isOn: pluginUpdateBinding)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("启动时检查更新")
            } footer: {
                Text("应用更新会在启动时比对最新版本并提示更新日志；规则更新会检查已安装规则的版本。")
            }
            Section("应用") {
                Group {
                    LabeledContent("当前版本", value: KazumiAppInfo.fullVersion)
                    LabeledContent("规则 API 级别", value: "\(KazumiAppInfo.ruleAPILevel)")
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }
        }
        .kazumiSettingsDetail("更新设置")
    }

    private var autoUpdateBinding: Binding<Bool> {
        Binding(get: { settings.autoUpdateCheck }, set: { settings.autoUpdateCheck = $0 })
    }

    private var pluginUpdateBinding: Binding<Bool> {
        Binding(
            get: { settings.checkPluginUpdateOnStartup },
            set: { settings.checkPluginUpdateOnStartup = $0 }
        )
    }
}
