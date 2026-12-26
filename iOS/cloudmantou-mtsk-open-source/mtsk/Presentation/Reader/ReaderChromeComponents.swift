//
//  ReaderChromeComponents.swift
//  mtsk
//
//  阅读器 chrome 共享组件（文字 / 漫画共用；自 ReaderView 纯移动，零逻辑改动）。
//

import SwiftUI

/// 仅当提供标识时才附加（保持旧调用方行为不变）。
extension View {
    @ViewBuilder
    func optionalAccessibilityIdentifier(_ id: String?) -> some View {
        if let id {
            accessibilityIdentifier(id)
        } else {
            self
        }
    }
}

/// 经典皮肤底栏按钮（纸墨皮肤由 `ReaderBottomBar` 的 `InkReaderBarIcon` 分支负责，皮肤判定统一走 `readerBars.isInk`）。
struct ReaderBottomToolbarButton: View {
    let title: String
    let assetName: String
    let selectedAssetName: String
    /// 没有经典位图资源的新候选功能改用 SF Symbol 渲染。
    var systemImage: String? = nil
    let isSelected: Bool
    let accent: Color
    let animation: Animation
    let action: () -> Void
    /// 可选测试标识（文字阅读器传 nil；漫画透传 comic.tab.*）。
    var accessibilityID: String? = nil

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Group {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 21, weight: .regular))
                    } else {
                        Image(isSelected ? selectedAssetName : assetName)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .frame(width: 30, height: 30)
                Text(title)
                    .appChromeFont(size: 11.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(isSelected ? accent : ReadingChromeStyle.iconTint)
            .background(alignment: .bottom) {
                Capsule()
                    .fill(accent.opacity(isSelected ? 0.92 : 0))
                    .frame(width: isSelected ? 18 : 4, height: 2)
                    .padding(.bottom, 2)
                    .animation(animation, value: isSelected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ReaderToolbarButtonStyle())
        .frame(maxWidth: .infinity, minHeight: ReadingChromeStyle.toolbarHeight)
        .accessibilityLabel(title)
        .optionalAccessibilityIdentifier(accessibilityID)
    }
}

struct ReaderBottomToolbar: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let assetName: String
        let selectedAssetName: String
        var systemImage: String? = nil
        let isSelected: Bool
        let action: () -> Void
        /// 可选测试标识（文字阅读器不传）。
        var accessibilityID: String? = nil
    }

    let items: [Item]
    let accent: Color
    let animation: Animation

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                ReaderBottomToolbarButton(
                    title: item.title,
                    assetName: item.assetName,
                    selectedAssetName: item.selectedAssetName,
                    systemImage: item.systemImage,
                    isSelected: item.isSelected,
                    accent: accent,
                    animation: animation,
                    action: item.action,
                    accessibilityID: item.accessibilityID
                )
            }
        }
        .frame(height: ReadingChromeStyle.toolbarHeight)
    }
}

struct ReaderBottomChapterStepper: View {
    let canGoPrevious: Bool
    let canGoNext: Bool
    let progress: Double
    let currentPage: Int
    let totalPages: Int
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onScrub: (Double) -> Void
    var previousTitle: String = "上一章"
    var nextTitle: String = "下一章"

    @ViewBuilder
    var body: some View {
        // 底栏部件统一按 `readerBars` 判定皮肤，避免与 `ReaderBottomBar` 各自读不同字段。
        if AppSkinLayout.active.readerBars.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 新版：没有凹槽分隔，两端是带箭头的轻按钮，中间细进度条。
    private var inkBody: some View {
        HStack(spacing: 4) {
            inkStepButton(previousTitle, systemImage: "chevron.left", leading: true,
                          isEnabled: canGoPrevious, action: onPrevious)
            ReaderToolbarProgressSlider(
                progress: progress,
                isEnabled: totalPages > 1,
                currentPage: currentPage,
                totalPages: totalPages,
                onChange: onScrub
            )
            .padding(.horizontal, 6)
            inkStepButton(nextTitle, systemImage: "chevron.right", leading: false,
                          isEnabled: canGoNext, action: onNext)
        }
        .padding(.horizontal, 6)
    }

    private func inkStepButton(_ title: String, systemImage: String, leading: Bool,
                               isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if leading { Image(systemName: systemImage).font(.system(size: 11, weight: .bold)) }
                Text(title).appChromeFont(size: 13.5, weight: .medium)
                if !leading { Image(systemName: systemImage).font(.system(size: 11, weight: .bold)) }
            }
            .foregroundStyle(isEnabled ? InkReader.text.opacity(0.86) : InkReader.tertiary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                Capsule(style: .continuous)
                    .fill(InkChrome.paperBar)
                    .overlay(Capsule(style: .continuous).strokeBorder(ReadingChromeStyle.hairline, lineWidth: 0.5))
            )
            .frame(height: ReadingChromeStyle.stepperHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    private var classicBody: some View {
        HStack(spacing: 0) {
            stepButton(previousTitle, isEnabled: canGoPrevious, action: onPrevious)
            ReaderToolbarProgressSlider(
                progress: progress,
                isEnabled: totalPages > 1,
                currentPage: currentPage,
                totalPages: totalPages,
                onChange: onScrub
            )
            .padding(.horizontal, 14)
            stepButton(nextTitle, isEnabled: canGoNext, action: onNext)
        }
    }

    private func stepButton(_ title: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .appChromeFont(size: 15)
                .foregroundStyle(isEnabled ? ReadingChromeStyle.iconTint : .white.opacity(0.25))
                .frame(width: 66, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ReadingChromeStyle.controlBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(ReadingChromeStyle.hairline, lineWidth: 0.5)
                        )
                )
                .frame(width: 66, height: ReadingChromeStyle.stepperHeight)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }
}

struct ReaderToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(AppMotion.fast, value: configuration.isPressed)
    }
}

struct ReaderAssetButtonStyle: ButtonStyle {
    let highlightedAssetName: String
    let imageSize: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0 : 1)
            .overlay {
                if configuration.isPressed {
                    Image(highlightedAssetName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: imageSize, height: imageSize)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(AppMotion.fast, value: configuration.isPressed)
    }
}

/// 在线阅读器与本地阅读器共用的顶栏书签按钮。
/// 纸墨皮肤使用 SF Symbol，经典皮肤使用位图资源，尺寸、配色与按压反馈都保持一致。
struct ReaderTopBarBookmarkButton: View {
    let isBookmarked: Bool
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        if AppSkinLayout.active.readerBars.isInk {
            Button {
                AppHaptics.light()
                action()
            } label: {
                Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    .appChromeFont(size: 17, weight: .medium)
                    .foregroundStyle(isBookmarked ? InkReader.accent : InkReader.text.opacity(0.88))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(InkReaderPressStyle())
            .accessibilityLabel(accessibilityLabel)
        } else {
            Button(action: action) {
                Image(isBookmarked ? "target_shoucang_hl" : "target_shoucang")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .frame(width: 44, height: ReadingChromeStyle.topBarHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ReaderAssetButtonStyle(highlightedAssetName: "target_shoucang_hl", imageSize: 34))
            .accessibilityLabel(accessibilityLabel)
        }
    }
}

struct ReaderToolbarProgressSlider: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let progress: Double
    let isEnabled: Bool
    let currentPage: Int
    let totalPages: Int
    let onChange: (Double) -> Void
    @State private var isDragging: Bool = false
    /// 拖动进度条时按分段触发选择触感，避免每个像素都震动。
    @State private var lastHapticBucket: Int?

    private func updateDragFeedback(isStarting: Bool, progress: Double) {
        let clamped = min(max(progress, 0), 1)
        let steps = totalPages > 1 ? min(totalPages, 24) : 12
        let bucket = Int((clamped * Double(steps)).rounded())
        if isStarting {
            lastHapticBucket = bucket
            AppHaptics.selection()
        } else if bucket != lastHapticBucket {
            lastHapticBucket = bucket
            AppHaptics.selection()
        }
    }

    private var isInk: Bool { AppSkinLayout.active.readerBars.isInk }
    /// 纸墨、经典共用同一套拖动状态过渡与触感。
    private var dragAnimation: Animation? { reduceMotion ? nil : InkReader.selectSpring }

    private func handleDragChanged(locationX: CGFloat, thumbSize: CGFloat, trackWidth: CGFloat) {
        guard isEnabled else { return }
        let isStarting = !isDragging
        if isStarting {
            withAnimation(dragAnimation) { isDragging = true }
        }
        let adjustedX = min(max(locationX - thumbSize / 2, 0), trackWidth)
        let newProgress = adjustedX / trackWidth
        updateDragFeedback(isStarting: isStarting, progress: newProgress)
        onChange(newProgress)
    }

    private func handleDragEnded() {
        lastHapticBucket = nil
        withAnimation(dragAnimation) { isDragging = false }
    }

    var body: some View {
        GeometryReader { proxy in
            let thumbSize: CGFloat = isInk ? 20 : 26
            let trackWidth = max(proxy.size.width - thumbSize, 1)
            let clampedProgress = min(max(progress, 0), 1)
            let thumbX = thumbSize / 2 + trackWidth * clampedProgress
            ZStack(alignment: .leading) {
                if isInk {
                    inkSliderContent(
                        proxyWidth: proxy.size.width,
                        height: proxy.size.height,
                        thumbSize: thumbSize,
                        trackWidth: trackWidth,
                        clampedProgress: clampedProgress,
                        thumbX: thumbX
                    )
                } else {
                    classicSliderContent(
                        proxyWidth: proxy.size.width,
                        height: proxy.size.height,
                        thumbSize: thumbSize,
                        trackWidth: trackWidth,
                        clampedProgress: clampedProgress,
                        thumbX: thumbX
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleDragChanged(locationX: value.location.x, thumbSize: thumbSize, trackWidth: trackWidth)
                    }
                    .onEnded { _ in
                        handleDragEnded()
                    }
            )
            .opacity(isEnabled ? 1 : 0.45)
        }
        .frame(height: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度")
        .accessibilityValue("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
        .accessibilityHint(isEnabled ? "上下轻扫调整阅读进度" : "当前章节尚未加载完成")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let step = 0.05
            switch direction {
            case .increment:
                onChange(min(1, progress + step))
            case .decrement:
                onChange(max(0, progress - step))
            @unknown default:
                break
            }
        }
    }

    /// 新版：4pt 细轨道 + 朱砂进度 + 白色圆钮；拖动时圆钮放大，上方浮出墨玻璃页码气泡。
    private func inkSliderContent(proxyWidth: CGFloat, height: CGFloat, thumbSize: CGFloat, trackWidth: CGFloat, clampedProgress: Double, thumbX: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if isDragging && totalPages > 0 {
                let pageNum = min(currentPage + 1, max(totalPages, 1))
                let percent = Int((clampedProgress * 100).rounded())
                HStack(spacing: 6) {
                    Text("\(pageNum) / \(max(totalPages, 1))")
                        .appChromeFont(size: 13, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(InkReader.text)
                    Text("\(percent)%")
                        .appChromeFont(size: 12, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(InkReader.accent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .inkGlass(Capsule(style: .continuous))
                .position(x: min(max(thumbX, 60), proxyWidth - 60), y: -26)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
            }

            Capsule()
                .fill(InkReader.fillStrong)
                .frame(height: 4)
                .padding(.horizontal, thumbSize / 2)

            Capsule()
                .fill(LinearGradient(colors: [InkReader.accent.opacity(0.85), InkReader.accent],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: max(trackWidth * clampedProgress, 0), height: 4)
                .padding(.leading, thumbSize / 2)

            Circle()
                .fill(Color.white)
                .frame(width: thumbSize, height: thumbSize)
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                .overlay(Circle().fill(InkReader.accent).frame(width: 6, height: 6).opacity(isDragging ? 1 : 0))
                .scaleEffect(isDragging && !reduceMotion ? 1.25 : 1)
                .position(x: thumbX, y: height / 2)
        }
    }

    private func classicSliderContent(proxyWidth: CGFloat, height: CGFloat, thumbSize: CGFloat, trackWidth: CGFloat, clampedProgress: Double, thumbX: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            // 拖拽浮动气泡提示 (香色闺阁 1:1 resetPageSliderTip 动效)
            if isDragging && totalPages > 0 {
                let pageNum = min(currentPage + 1, max(totalPages, 1))
                let percent = Int((clampedProgress * 100).rounded())
                Text("第 \(pageNum)/\(max(totalPages, 1)) 页  (\(percent)%)")
                    .appChromeFont(size: 13, weight: .semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.black.opacity(0.88))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                            )
                            .shadow(color: Color.black.opacity(0.55), radius: 5, x: 0, y: 2)
                    )
                    .position(x: min(max(thumbX, 55), proxyWidth - 55), y: -22)
                    .transition(.opacity)
            }

            Capsule()
                .fill(Color.black.opacity(0.36))
                .frame(height: 8)
                .overlay(
                    Capsule()
                        .stroke(ReadingChromeStyle.hairline, lineWidth: 1)
                )
                .shadow(color: ReadingChromeStyle.hairline, radius: 0, y: -1)
                .shadow(color: Color.black.opacity(0.46), radius: 0, y: 1)
                .padding(.horizontal, thumbSize / 2)

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.76, green: 0.22, blue: 0.15),
                            Color(red: 0.57, green: 0.13, blue: 0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: max(trackWidth * clampedProgress, 0), height: 6)
                .padding(.leading, thumbSize / 2)

            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.38, green: 0.38, blue: 0.38),
                            Color(red: 0.22, green: 0.22, blue: 0.22)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: thumbSize, height: thumbSize)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.13), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.58), radius: 3, x: 0, y: 2)
                .position(x: thumbX, y: height / 2)
        }
    }
}

/// 正文右侧的悬浮圆钮（香色：段评、夜间）。只在工具栏可见且没有面板时出现。
struct ReaderFloatingActionColumn: View {
    struct Item: Identifiable {
        let id: String
        let systemImage: String
        let accessibilityLabel: String
        let action: () -> Void
    }

    let items: [Item]

    var body: some View {
        VStack(spacing: AppSpacing.large) {
            ForEach(items) { item in
                ReaderFloatingCircleButton(
                    systemImage: item.systemImage,
                    accessibilityLabel: item.accessibilityLabel,
                    action: item.action
                )
                .accessibilityIdentifier("reader.floating.\(item.id)")
            }
        }
    }
}

extension View {
    /// 阅读器右下悬浮列：只在阅读菜单出现时从右侧弹入，卡片升起时向右灵动摇走并隐藏交互。
    func readerFloatingColumnTransition(isVisible: Bool, reduceMotion: Bool) -> some View {
        self
            .offset(x: isVisible || reduceMotion ? 0 : ReaderPanelMotion.floatingSlideDistance)
            .opacity(isVisible ? 1 : 0)
            .scaleEffect(isVisible || reduceMotion ? 1 : ReaderPanelMotion.floatingHiddenScale, anchor: .trailing)
            .animation(
                isVisible
                    ? ReaderPanelMotion.floatingShow(reduceMotion: reduceMotion)
                    : ReaderPanelMotion.floatingHide(reduceMotion: reduceMotion),
                value: isVisible
            )
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

/// 正文右侧悬浮圆钮：统一走 appGlass。灯下保留纸面（不透明纸色圆片），其余主题是原生玻璃。
private struct FloatingCircleFace: ViewModifier {
    let paper: Bool
    func body(content: Content) -> some View {
        content
            .foregroundStyle(InkReader.text)
            .frame(width: paper ? 48 : 52, height: paper ? 48 : 52)
            .appGlass(
                in: Circle(),
                fallback: InkReader.glassTint,
                interactive: true,
                opaqueFallback: InkReader.glassTint,
                forceOpaque: paper
            )
    }
}

struct ReaderFloatingCircleButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerChrome.isInk {
            // 新版（微信读书式）：深灰实心大圆钮、白色字形；听书直接写「听」。
            Button(action: action) {
                Group {
                    if systemImage == "headphones" {
                        Text("听").font(.system(size: 22, weight: .medium))
                    } else {
                        Image(systemName: systemImage).font(.system(size: 19, weight: .medium))
                    }
                }
                .modifier(FloatingCircleFace(paper: ReaderChromeAppearanceKind.active.usesPaperFloatingButtons))
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(InkReaderPressStyle())
            .accessibilityLabel(accessibilityLabel)
        } else {
            classicBody
        }
    }

    private var classicBody: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .appChromeFont(size: 18, weight: .regular)
                .foregroundStyle(Color.white.opacity(0.78))
                .frame(width: ReadingChromeStyle.floatingButtonSize, height: ReadingChromeStyle.floatingButtonSize)
                .background(ReadingChromeStyle.floatingButtonBackground, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(ReaderToolbarButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 对标香色原生 WKJBatteryView 的自绘电池小部件。
/// 精确规格：外框 19x9pt，边框 0.9pt，圆角 1.8pt；正极凸起 1.6x4.2pt；内部电量填充 16x6.2pt。
struct WKJBatteryView: View {
    let level: Double
    let tintColor: Color
    var scale: CGFloat = 1.0

    var body: some View {
        let s = scale.isFinite ? max(0.5, scale) : 1.0
        let clamped = max(0, min(1, level))
        let bodyWidth = 19 * s
        let bodyHeight = 9 * s
        let fillMaxWidth = 16 * s
        let fillHeight = 6.2 * s
        HStack(spacing: 1.2 * s) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.8 * s, style: .continuous)
                    .stroke(tintColor, lineWidth: max(0.8, 0.9 * s))
                    .frame(width: bodyWidth, height: bodyHeight)
                RoundedRectangle(cornerRadius: 0.9 * s, style: .continuous)
                    .fill(tintColor)
                    .frame(width: max(1.5 * s, fillMaxWidth * CGFloat(clamped)), height: fillHeight)
                    .padding(.leading, 1.4 * s)
            }
            RoundedRectangle(cornerRadius: 0.6 * s, style: .continuous)
                .fill(tintColor)
                .frame(width: 1.6 * s, height: 4.2 * s)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("电池电量")
        .accessibilityValue("\(Int((clamped * 100).rounded()))%")
    }
}
