import SwiftUI

/// 第一次读书架时的占位：和真实书架同样的行高/书封网格，画成淡色块并扫过一道柔光。
/// 读完之前还不知道书架是不是空的，所以不显示「书架还是空的」，也不留一块空白。
struct BookshelfLoadingPlaceholder: View {
    let displayMode: BookshelfDisplayMode

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if displayMode == .cover {
                coverGrid
            } else {
                listRows
            }
        }
        .modifier(PlaceholderShimmer(isAnimated: !reduceMotion))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在载入书架")
        .allowsHitTesting(false)
    }

    private var listRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<6, id: \.self) { index in
                HStack(alignment: .top, spacing: 16) {
                    block(cornerRadius: AppSkinLayout.active.shelfPlaceholder.isInk ? 6 : 4)
                        .frame(width: 60, height: 84)
                    VStack(alignment: .leading, spacing: 0) {
                        block(cornerRadius: 4)
                            .frame(width: Self.titleWidths[index % Self.titleWidths.count], height: 17)
                            .padding(.top, 5)
                        Spacer(minLength: 0)
                        block(cornerRadius: 3)
                            .frame(width: 150, height: 13)
                        block(cornerRadius: 3)
                            .frame(width: 112, height: 13)
                            .padding(.top, 9)
                            .padding(.bottom, 4)
                    }
                    .frame(height: 84, alignment: .topLeading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                // 越往下越淡，像内容从顶上开始浮现。
                .opacity(1 - Double(index) * 0.13)
            }
        }
        .padding(.top, AppSpacing.xSmall)
    }

    private var coverGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 16)], spacing: 16) {
            ForEach(0..<9, id: \.self) { index in
                VStack(alignment: .leading, spacing: 6) {
                    block(cornerRadius: AppSkinLayout.active.shelfPlaceholder.isInk ? AppRadius.small + 2 : AppRadius.small)
                        .aspectRatio(96.0 / 134.0, contentMode: .fit)
                    block(cornerRadius: 3)
                        .frame(height: 12)
                        .padding(.trailing, 14)
                    block(cornerRadius: 3)
                        .frame(width: 44, height: 10)
                }
                .opacity(1 - Double(index / 3) * 0.2)
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, 10)
    }

    private func block(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.skin(.tertiaryFill))
    }

    private static let titleWidths: [CGFloat] = [132, 168, 116, 150, 124, 158]
}

/// 一道斜向柔光从左扫到右，循环播放；减弱动态效果时保持静止。
/// 书架占位与推荐页骨架共用，骨架块本身用主题色填充（`Color.skin(.tertiaryFill)`）。
struct PlaceholderShimmer: ViewModifier {
    let isAnimated: Bool
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { proxy in
                    let width = proxy.size.width
                    LinearGradient(
                        colors: [.clear, highlight, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: width * 0.6)
                    .offset(x: phase * width * 1.6)
                    .blendMode(.plusLighter)
                }
                .mask(content)
                .allowsHitTesting(false)
                .opacity(isAnimated ? 1 : 0)
            )
            .onAppear {
                guard isAnimated else { return }
                phase = -0.6
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }

    private var highlight: Color {
        Color.skin(.placeholderShimmer)
    }
}
