import SwiftUI

/// 让底部卡片支持上下拖拽收起与展开。
///
/// 向下拖动收起，仅保留顶部一小条；向上拖动或点按收起的卡片可重新展开。
/// 行为参考系统地图应用，便于在查看地图时临时让出空间。
struct CollapsibleCard: ViewModifier {
    @Binding var isCollapsed: Bool
    /// 收起后仍然露出的高度。
    var peekHeight: CGFloat = 92

    @State private var contentHeight: CGFloat = 0
    @State private var dragTranslation: CGFloat = 0

    private var offset: CGFloat {
        let resting = isCollapsed ? max(contentHeight - peekHeight, 0) : 0
        return max(resting + dragTranslation, 0)
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                contentHeight = newHeight
            }
            .offset(y: offset)
            .gesture(dragGesture)
            .simultaneousGesture(expandTapGesture)
            .accessibilityAction(named: isCollapsed ? "展开卡片" : "收起卡片") {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    isCollapsed.toggle()
                }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // 展开状态下不允许向上拖出屏幕
                let proposed = value.translation.height
                dragTranslation = isCollapsed ? proposed : max(proposed, 0)
            }
            .onEnded { value in
                let predicted = value.predictedEndTranslation.height
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    if predicted > 60 {
                        isCollapsed = true
                    } else if predicted < -60 {
                        isCollapsed = false
                    }
                    dragTranslation = 0
                }
            }
    }

    private var expandTapGesture: some Gesture {
        TapGesture()
            .onEnded {
                guard isCollapsed else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    isCollapsed = false
                }
            }
    }
}

extension View {
    /// 使卡片可以上下拖拽收起与展开。
    func collapsibleCard(
        isCollapsed: Binding<Bool>,
        peekHeight: CGFloat = 92
    ) -> some View {
        modifier(CollapsibleCard(isCollapsed: isCollapsed, peekHeight: peekHeight))
    }
}
