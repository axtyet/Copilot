import SwiftUI

struct TimelineSkeletonList: View {
    private static let contentPadding: CGFloat = 12
    private static let cornerRadius: CGFloat = 28
    private static let minHeight: CGFloat = 160
    private static let coverWidth: CGFloat = 92

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(0..<5, id: \.self) { index in
                    card
                        .opacity(1 - Double(index) * 0.12)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("时间表加载中")
        .task {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9)) { pulse = true }
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.9)) { pulse = false }
        }
    }

    private var card: some View {
        HStack(alignment: .top, spacing: 16) {
            block(width: Self.coverWidth, height: 118, radius: 18)
            VStack(alignment: .leading, spacing: 10) {
                block(width: 150, height: 17, radius: 6)
                block(width: 110, height: 12, radius: 5)
                HStack(spacing: 6) {
                    block(width: 54, height: 18, radius: 9)
                    block(width: 46, height: 18, radius: 9)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(Self.contentPadding)
        .frame(maxWidth: .infinity, minHeight: Self.minHeight, alignment: .top)
        .background(
            KazumiPalette.contentCardShape(
                cornerRadius: Self.cornerRadius,
                scheme: colorScheme
            )
        )
    }

    private func block(width: CGFloat, height: CGFloat, radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(KazumiPalette.secondaryText(for: colorScheme).opacity(pulse ? 0.16 : 0.09))
            .frame(width: width, height: height)
    }
}
