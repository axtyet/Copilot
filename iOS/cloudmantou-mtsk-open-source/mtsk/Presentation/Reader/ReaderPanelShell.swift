import SwiftUI

/// 在线与本地阅读器共用的底部面板外壳：标题栏 + 滚动内容区 + 高度预算 + 进出场滑移。
///
/// 高度走 `ReaderPanelLayoutPolicy`：内容区按理想高度截断，装不下时内部滚动，
/// 标题栏（44pt）永远留位且不被内容盖住。面板打开期间整块外壳留在视图树里，
/// 靠偏移滑出而不是直接摘除，保证退出过渡有对象可演。
struct ReaderPanelShell<Content: View>: View {
    let title: String
    var backTitle: String? = nil
    var onBack: (() -> Void)? = nil
    let onClose: () -> Void
    var trailingAccessory: AnyView? = nil
    /// 内容区理想高度（不含 44pt 标题栏）。
    let idealContentHeight: CGFloat
    /// 为 true 时按实际内容高度分配面板高度（阅读设置用），刚好露出底部最后一项，不留大片空白。
    var fitsContentHeight: Bool = false
    let isVisible: Bool
    let reduceMotion: Bool
    var horizontalInsets: EdgeInsets = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
    var safeBottomInset: CGFloat = 0
    /// 底部主工具栏高度：面板需要停在工具栏上方时传它，贴屏幕底部时传 0。
    var toolbarHeight: CGFloat = 0
    /// 卡片底边再上抬的距离。
    var bottomOffset: CGFloat = 0
    /// 是否显示标准 44pt 顶部标题栏；设为 false 时仅保留可下拉收起的顶部抓手条（新中式阅读设置首层用）。
    var showsHeader: Bool = true
    /// 贴底单层抽屉模式：把底部安全区留白包进抽屉背景内部，左右与底边零缝隙贴合，杜绝漏光。
    var includesSafeBottomPadding: Bool = false
    var cardAccessibilityIdentifier: String? = nil
    var contentAccessibilityIdentifier: String? = "reader.panel.content"
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat = 0
    @State private var measuredContentHeight: CGFloat = 0

    private static var grabberOnlyHeight: CGFloat { 18 }

    var body: some View {
        GeometryReader { proxy in
            let headerReserve: CGFloat = showsHeader ? AppControlMetrics.minimumTouchTarget : Self.grabberOnlyHeight
            let resolvedIdeal = fitsContentHeight && measuredContentHeight > 0
                ? measuredContentHeight
                : idealContentHeight
            let effectiveSafeBottom: CGFloat = includesSafeBottomPadding ? max(safeBottomInset, 14) : safeBottomInset
            let allocation = ReaderPanelLayoutPolicy.allocate(
                idealContentHeight: resolvedIdeal,
                containerHeight: proxy.size.height,
                safeBottom: effectiveSafeBottom,
                toolbarHeight: toolbarHeight,
                chromeReserve: headerReserve
            )
            let internalBottomPadding: CGFloat = includesSafeBottomPadding ? effectiveSafeBottom : ReaderPanelMotion.seamOverlap
            let outerFrameHeight = allocation.outerHeight
            movingPanel(height: outerFrameHeight) {
                VStack(spacing: 0) {
                    if showsHeader {
                        ReaderToolbarPanelHeader(
                            title: title,
                            backTitle: backTitle,
                            onBack: onBack,
                            trailingAccessory: trailingAccessory,
                            onClose: onClose
                        )
                        .appReadableWidth()
                        .contentShape(Rectangle())
                        .simultaneousGesture(panelDismissGesture)
                    } else {
                        grabberDismissHandle
                    }
                    ScrollView(.vertical, showsIndicators: !fitsContentHeight) {
                        content()
                            .appReadableWidth()
                            .background(
                                GeometryReader { contentProxy in
                                    Color.clear.preference(
                                        key: ReaderPanelContentHeightKey.self,
                                        value: contentProxy.size.height
                                    )
                                }
                            )
                    }
                    .frame(height: allocation.contentHeight, alignment: .top)
                    .clipped()
                    .optionalAccessibilityIdentifier(contentAccessibilityIdentifier)
                }
                .padding(.bottom, internalBottomPadding)
                .modifier(InkPanelCardShell())
                .offset(y: dragOffset)
                .optionalAccessibilityIdentifier(cardAccessibilityIdentifier)
                .padding(.leading, horizontalInsets.leading)
                .padding(.trailing, horizontalInsets.trailing)
                .padding(.bottom, bottomOffset)
            }
            .clipped()
        }
        .ignoresSafeArea(edges: .bottom)
        .onPreferenceChange(ReaderPanelContentHeightKey.self) { height in
            guard fitsContentHeight, height > 0, abs(height - measuredContentHeight) > 0.5 else { return }
            measuredContentHeight = height
        }
        // 下拉关闭时保留拖拽位移直到面板滑出屏幕，重新打开前再复位，避免消失前先弹回原位造成“抽搐”。
        .onChangeCompat(of: isVisible) { visible in
            if visible { dragOffset = 0 }
        }
        .transition(reduceMotion ? .opacity : .offset(y: idealContentHeight + AppControlMetrics.minimumTouchTarget + bottomOffset + safeBottomInset + 32))
    }

    private var grabberDismissHandle: some View {
        ZStack {
            Capsule()
                .fill(ReadingChromeStyle.onChrome(0.24))
                .frame(width: 36, height: 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.grabberOnlyHeight)
        .contentShape(Rectangle())
        .simultaneousGesture(panelDismissGesture)
        .accessibilityHidden(true)
    }

    private var panelDismissGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                guard isVisible else { return }
                let downward = max(0, value.translation.height)
                dragOffset = downward
            }
            .onEnded { value in
                guard isVisible else {
                    dragOffset = 0
                    return
                }
                if shouldDismissPanel(value) {
                    AppHaptics.light()
                    // 不立刻清零 dragOffset：面板从当前手指位置继续滑出，关闭动画结束后保持隐藏，下次打开再复位。
                    onClose()
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)) {
                        dragOffset = 0
                    }
                }
            }
    }

    /// 下拉关闭判定：拖过足够距离，或向下甩动（结合位移与系统按松手速度预测的惯性终点距离）。
    private func shouldDismissPanel(_ value: DragGesture.Value) -> Bool {
        let downward = max(0, value.translation.height)
        let predictedDownward = max(0, value.predictedEndTranslation.height)
        let flingDistance = max(0, predictedDownward - downward)
        // 拖拽距离足够：直接关闭
        if downward >= 64 { return true }
        // 快速向下甩动：位移不大但惯性预测足够远，也给关闭
        if downward >= 12 && flingDistance >= 90 { return true }
        // 兜底：预测终点已经滑出较远距离
        return predictedDownward >= 150
    }

    private func movingPanel<PanelContent: View>(height: CGFloat, @ViewBuilder content: () -> PanelContent) -> some View {
        content()
            .frame(height: height, alignment: .top)
            .offset(y: isVisible || reduceMotion ? 0 : height + safeBottomInset)
            .opacity(reduceMotion && !isVisible ? 0 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

private struct ReaderPanelContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
