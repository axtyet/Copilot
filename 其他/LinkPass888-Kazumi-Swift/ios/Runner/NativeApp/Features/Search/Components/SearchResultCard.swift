import SwiftUI

struct SearchResultCard: View {
    let item: BangumiItem
    let width: CGFloat
    var zoomNamespace: Namespace.ID?

    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var metaSpacing: CGFloat = 4

    private static let coverAspectRatio: CGFloat = 0.7
    private static let cornerRadius: CGFloat = 12
    private static let titleLineSpacing: CGFloat = 5.6

    private var year: String {
        String(item.airDate.prefix(4))
    }

    private static let compactCoverWidth: CGFloat = 96

    var body: some View {
        NavigationLink(value: AppRoute.bangumiInfo(bangumiID: item.id)) {
            VStack(alignment: .leading, spacing: 0) {
                cover(dynamicTypeSize.isAccessibilitySize ? Self.compactCoverWidth : width)
                title
                    .padding(.top, 10)
                metaRow
                    .padding(.top, 4)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .kazumiZoomSource(id: item.id, namespace: zoomNamespace, cornerRadius: Self.cornerRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.displayName)
        .accessibilityHint("打开详情")
    }

    private func cover(_ coverWidth: CGFloat) -> some View {
        BangumiRemoteImage(url: item.largeImage)
            .frame(width: coverWidth, height: coverWidth / Self.coverAspectRatio)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    }

    private var title: some View {
        Text(item.displayName)
            .font(.subheadline.weight(.semibold))
            .lineSpacing(Self.titleLineSpacing)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metaRow: some View {
        HStack(spacing: metaSpacing) {
            Image(systemName: "star.fill")
                .font(.footnote)
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            if item.ratingScore > 0 {
                Text(String(format: "%.1f", item.ratingScore))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !year.isEmpty, year.count == 4 {
                Text(year)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
