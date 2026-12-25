//
//  PlayerCenteredPanel.swift
//  Kazumi
//
//  「更多」菜单弹窗的外壳：非全屏居中面板、全屏右侧抽屉。
//  两种形态都挂播放页 ZStack 同级 overlay，与选集抽屉同一
//  呈现方式（LP 2026-12-11 定：五弹窗已不是设置页照搬，
//  用 overlay 重做，不再走透明 cover）。当年 overlay 失败的
//  症状是点菜单项直接退出播放页、重进叠出双播放页：五个
//  内容全自带 NavigationStack，嵌进外层 NavigationStack(path:)
//  的 destination 里，内层导航容器一出现就与外层栈冲突把
//  播放页 pop 掉，路由 path 却没同步，退出重进又压一个。
//  这次结构上杜绝：面板内容一律不带 NavigationStack（标题行
//  自绘、子页状态切换、返回走回调不用 dismiss），外壳再给
//  死固定 frame 并 clip 约束布局；overlay 同级兄弟不 inset
//  舞台安全区，舞台尺寸与安全区快照不受面板开合影响。
//  关闭统一走
//  onClose（PlayerScreen 把 menu.activeSheet 置 nil，控制层
//  计时在那边的 onChange 里等价处理）。
//

import SwiftUI
import UIKit

/// 面板自己跟踪键盘高度做避让：播放舞台在面板开着时忽略
/// 键盘安全区（见 PlayerScreen scaffoldChrome），overlay 同页
/// 的面板也吃不到键盘 inset，所以高度只能自己量。只认贴底
/// 的键盘，浮动键盘不避让。
struct PlayerPanelKeyboardHeight: ViewModifier {
    @Binding var height: CGFloat

    func body(content: Content) -> some View {
        content
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillChangeFrameNotification
                )
            ) { note in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return }
                // 贴底键盘的 frame 高就是避让量（横竖屏同口径）；
                // 浮动键盘底边不贴屏底，不避让。
                height = frame.maxY >= UIScreen.main.bounds.height - 1
                    ? frame.height
                    : 0
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillHideNotification
                )
            ) { _ in
                height = 0
            }
    }
}

/// 面板内恢复主题色 tint：播放页整页 `.tint(.primary)`（菜单
/// 符号保持黑白，见 PlayerScreen scaffoldChrome）会顺着环境
/// 把面板里的开关打开填充、滑杆、prominent 按钮全压成黑白
/// （深色抽屉里开关打开是白色，LP 2026-12-11 真机反馈）。
/// 面板外壳这一层把 tint 换回主题色，只影响面板内部；明暗
/// 读当前环境——居中面板跟 App 外观走，全屏抽屉恒深色
/// （抽屉外壳直接钉深色档 tint，见 PlayerSheetDrawer）。
private struct PlayerPanelAccentTint: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.tint(KazumiPalette.accent(for: colorScheme))
    }
}

/// 居中面板内容期望高度：内容是 Form/List/ScrollView 这类
/// 纵向贪吃容器，自身量不出贴合高度，只能按各自状态估算
/// （行数×行高）经 preference 报给外壳。抽屉形态没人读，
/// 报了也无妨。
struct PlayerPanelContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    /// 报居中面板期望高度（含标题行）。nil 表示不报，
    /// 外壳退回初始高度/上限。
    func playerPanelContentHeight(_ height: CGFloat?) -> some View {
        preference(key: PlayerPanelContentHeightKey.self, value: height ?? 0)
    }
}

/// 居中面板：宽约屏幕六成（竖屏手机六成太窄装不下表单，下限
/// 300pt；上限 640pt 免得大屏铺太开）。高度贴合内容
/// （LP 2026-12-11 真机反馈：竖屏弹窗太长根本用不到）：
/// 内容按状态报期望高度，面板取期望与上限的较小者，内容
/// 少就短、超过上限才在内部滚动。上限竖屏可用高 66%
/// （封顶 600pt），横屏可用高本就矮、放宽到 88%。
/// 横竖屏都居中且不贴安全区。点面板外关闭，外面透明无变暗
/// 遮罩（LP 2026-12-11 定：遮罩没必要）。键盘弹起时可用高
/// 扣掉键盘高、面板上移半个键盘高居中，上限放宽到可用高
/// 减 32（键盘上方那块地方用满，但不超过内容期望高度，
/// 不会弹键盘反而撑长），输入框不被遮住，面板内列表照常
/// 滚动。面板自己淡入缩放，关闭直接消失。内容给死固定
/// frame 并 clip，且不带 NavigationStack：不与外层导航栈
/// 冲突，也不向播放页传播布局与安全区。
struct PlayerCenteredPanel<Content: View>: View {
    /// 窗口宽（六成按它算，不按扣掉刘海安全区后的可用宽）。
    var screenWidth: CGFloat
    /// 内容 preference 到达前的初始期望高度（按弹窗种类估），
    /// 免得第一帧先撑到上限再缩。
    var initialContentHeight: CGFloat
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var contentHeight: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let panelWidth = min(
                max(screenWidth * 0.6, 300),
                min(640, max(0, proxy.size.width - 32))
            )
            let availableHeight = max(0, proxy.size.height - keyboardHeight)
            let heightCap: CGFloat = if keyboardHeight > 0 {
                max(0, availableHeight - 32)
            } else if proxy.size.height >= proxy.size.width {
                min(availableHeight * 0.66, 600)
            } else {
                min(availableHeight * 0.88, 600)
            }
            let desiredHeight = contentHeight ?? initialContentHeight
            // 下限 180pt 免得空内容面板缩成一条；上限比下限还
            // 矮时（横屏弹键盘）以上限为准。
            let panelHeight = min(max(desiredHeight, 180), max(heightCap, 0))

            ZStack {
                Button {
                    onClose()
                } label: {
                    Color.clear
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "关闭面板"))

                content()
                    .modifier(PlayerPanelAccentTint())
                    .frame(width: panelWidth, height: panelHeight)
                    .background(KazumiPalette.groupedBackground(for: colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: KazumiPalette.cardCornerRadius, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
                    .scaleEffect(appeared ? 1 : 0.96)
                    .offset(y: -keyboardHeight / 2)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .opacity(appeared ? 1 : 0)
            .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            // 内容量变（检索出结果、设备搜到、成员增减）时
            // 面板高度跟着平滑伸缩，不跳。
            .animation(.easeOut(duration: 0.25), value: contentHeight)
            .onPreferenceChange(PlayerPanelContentHeightKey.self) { height in
                contentHeight = height > 0 ? height : nil
            }
        }
        .modifier(PlayerPanelKeyboardHeight(height: $keyboardHeight))
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) {
                appeared = true
            }
        }
    }
}


/// 居中面板标题行：复刻原导航栏 inline 标题 + 右上 X 的外观
/// （标题居中、行高 44、X 44×44 热区），但不走导航栏——
/// 面板内容不带 NavigationStack，标题行只能自绘（LP
/// 2026-12-11 overlay 重做）。子页面返回时标题左侧加返回
/// 箭头，标题仍居中。
struct PlayerCenteredPanelHeader: View {
    var title: String
    var onClose: () -> Void
    var onBack: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 56)
            HStack(spacing: 0) {
                if let onBack {
                    Button {
                        onBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
                Spacer(minLength: 0)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 44)
    }
}

/// 全屏抽屉标题行：标题居左、关闭居右，与选集抽屉顶行同一套
/// 尺寸——行高 44、左右边距 16、右侧按钮 44×44 热区
/// （LP 2026-12-11）。抽屉形态下内容自带的导航栏藏掉，
/// 滚动时不再浮出与玻璃不同色的材质底；关闭走 onClose，
/// 与黑幕点按同一条滑出路径。
struct PlayerDrawerHeader: View {
    var title: String
    var onClose: () -> Void
    /// 子页面返回（关键词屏蔽）：有值时标题左侧加返回箭头。
    var onBack: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let onBack {
                Button {
                    onBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(KazumiPalette.glassPrimaryText)
                        .frame(width: 28, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(KazumiPalette.glassPrimaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(KazumiPalette.glassPrimaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }
}

/// 全屏弹窗外壳：与选集抽屉同一呈现方式——播放页 ZStack 同级
/// overlay（LP 2026-12-11 定：用 overlay 重做）。位置、宽度、
/// 圆角、阴影、边距与进出方式逐项照 `PlayerEpisodesDrawer`
/// 及其呈现处：右侧贴边、宽 `min(可用宽×0.9, clamp(可用宽/3, 320, 420))`、
/// 四角 28pt 连续圆角、上下边距 `fullscreenBottomPadding`、右边距
/// `controlTrailingPadding`、右侧滑入 0.12 秒、左侧 0.28 黑幕点按关闭。
/// 背景与选集抽屉同一块深色玻璃（GlassBackdrop，不要底色，
/// 玻璃统一深色、和原生播放器一样）；内容与选集抽屉一样
/// 全部强制深色、不跟 App 外观走（LP 2026-12-11 定案）。
/// 各面板 onGlass 分支去掉自带页面实底，行/卡片表面色
/// 半透（glassSurface），直接压玻璃的文字用白色系。内容给死
/// 固定 frame（宽高都算死）并 clip，且
/// 不带 NavigationStack——当年点菜单项直接退播放页就是内层
/// 导航容器与外层栈冲突，这次结构上没有内层栈。开合动画
/// 与选集菜单一致：0.12 秒 easeOut 右侧滑入、滑出，黑幕同步
/// 淡入淡出；关闭先滑出，PlayerScreen 等动画完再置空
/// activeSheet（isClosing 驱动）。键盘弹起时抽屉底沿抬到键盘
/// 上方 8pt（高度自己量，见 PlayerPanelKeyboardHeight），
/// 舞台与控制层不动。
struct PlayerSheetDrawer<Content: View>: View {
    var surfaceWidth: CGFloat
    var fullscreenBottomPadding: CGFloat
    var controlTrailingPadding: CGFloat
    /// 关闭动画进行中（PlayerScreen 的 closeSheet 置位）：抽屉滑回
    /// 右侧、黑幕淡出，动画完那边才把 activeSheet 置 nil。
    var isClosing: Bool
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var appeared = false
    @State private var keyboardHeight: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let available = max(surfaceWidth, 360)
            let panelWidth = min(available * 0.9, min(max(available / 3, 320), 420))
            let panelShape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            // 底沿总偏移与选集抽屉对齐（fullscreenBottomPadding）；
            // 键盘弹起时底沿抬到键盘上方留 8pt，抽屉高度随之收。
            let bottomPadding = keyboardHeight > 0
                ? keyboardHeight + 8
                : fullscreenBottomPadding
            let panelHeight = max(
                0,
                proxy.size.height - fullscreenBottomPadding - bottomPadding
            )

            // 与选集抽屉呈现处逐项同构（PlayerScreen playbackScaffold）：
            // 黑幕独立一层只做 opacity 转场渐显，抽屉 HStack 只做
            // move(edge: .trailing) 水平滑入滑出，动画统一挂在
            // ZStack 上 easeOut 0.12 秒。不要用 offset+opacity 自创
            // 一套：黑幕会跟面板一起位移、深度也对不上（LP
            // 2026-12-11 真机反馈）。
            ZStack {
                if appeared {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .onTapGesture { onClose() }
                        .accessibilityLabel(String(localized: "关闭面板"))

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        content()
                        // 内容全部强制深色、和选集抽屉一样（LP
                        // 2026-12-11 定案）：语义色恒深色档，主题色
                        // 恒浅主题色填充 + 深主题色字，App 浅色与
                        // 深色开抽屉完全一致。tint 直接钉深色档主题
                        // 色，免得播放页整页 tint(.primary) 把抽屉内
                        // tint 驱动的控件压成黑白。
                        // scrollContentBackground 去掉 Form/List 自带
                        // 实底，玻璃才透得出来（行底色各面板 onGlass
                        // 分支给半透表面色）。
                        .tint(KazumiPalette.accent(for: .dark))
                        .environment(\.colorScheme, .dark)
                        .preferredColorScheme(.dark)
                        .scrollContentBackground(.hidden)
                        // 宽高都给死并 clip：内容被约束在抽屉 bounds
                        // 内，内部导航容器不向外传播布局与安全区。
                        .frame(width: panelWidth, height: panelHeight)
                        .background {
                            GlassBackdrop()
                                .clipShape(panelShape)
                        }
                        .clipShape(panelShape)
                        .shadow(color: .black.opacity(0.32), radius: 18, y: 6)
                        .padding(.top, fullscreenBottomPadding)
                        .padding(.bottom, bottomPadding)
                        .padding(.trailing, controlTrailingPadding)
                    }
                    .ignoresSafeArea(.container, edges: .all)
                    .transition(.move(edge: .trailing))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            // 与选集抽屉同一句：动画挂容器、value 是开关状态，
            // 黑幕 opacity 与抽屉 move 同步（LP 2026-12-11）。
            .animation(.easeOut(duration: 0.12), value: appeared)
            .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            // 滑出途中不再接点击，免得重复触发关闭或点到半截面板。
            .allowsHitTesting(!isClosing)
        }
        .ignoresSafeArea(.container, edges: .all)
        .modifier(PlayerPanelKeyboardHeight(height: $keyboardHeight))
        .onAppear {
            appeared = true
        }
        .onChange(of: isClosing) { _, closing in
            guard closing else { return }
            appeared = false
        }
    }
}
