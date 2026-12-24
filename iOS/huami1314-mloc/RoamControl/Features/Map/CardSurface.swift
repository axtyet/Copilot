import SwiftUI

/// 底部浮层的统一底：系统玻璃。
///
/// 照 Scripting 版底部面板的做法：圆角 24，投影朝上。
/// 选点卡片与路线卡片共用，免得两张卡的质感对不上。
struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 20, y: -5)
    }
}

extension View {
    func cardSurface() -> some View {
        modifier(CardSurface())
    }
}
