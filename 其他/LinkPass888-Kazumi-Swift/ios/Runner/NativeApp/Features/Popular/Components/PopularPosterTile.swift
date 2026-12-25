import SwiftUI

/// 推荐页货架：保留原有详情路由及番剧 ID 缩放源。
struct PopularPosterTile: View {
    let poster: PopularPoster
    let tileWidth: CGFloat
    var zoomNamespace: Namespace.ID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let width: CGFloat = 96
    static let cornerRadius: CGFloat = 12
    static let titleHeight: CGFloat = 34

    var body: some View {
        NavigationLink(value: AppRoute.bangumiInfo(bangumiID: poster.id)) {
            VStack(spacing: 6) {
                BangumiRemoteImage(url: poster.imageURL, targetSize: CGSize(width: tileWidth, height: tileWidth * 1.5))
                    .frame(width: tileWidth, height: tileWidth * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                    .transaction { transaction in
                        if reduceMotion {
                            transaction.animation = nil
                            transaction.disablesAnimations = true
                        }
                    }
                    .accessibilityHidden(true)

                Text(poster.displayName)
                    .font(.caption)
                    .lineSpacing(3.6)
                    .foregroundStyle(PopularColors.primary(for: colorScheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Self.titleHeight, alignment: .top)
            }
            .frame(width: tileWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .kazumiZoomSource(id: poster.id, namespace: zoomNamespace, cornerRadius: Self.cornerRadius)
        .accessibilityLabel(poster.displayName)
        .accessibilityHint("打开详情")
    }
}
