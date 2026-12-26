import SwiftUI

struct BangumiTimelineCard: View {
    let item: BangumiItem
    var showRating: Bool = true
    var isWatching: Bool = false
    var compact: Bool = false
    var updateText: String?
    var currentEpisode: Int?
    var cardMinHeight: CGFloat?
    var onTap: (() -> Void)?
    var zoomNamespace: Namespace.ID?

    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme

    private static let contentPadding: CGFloat = 12
    private static let cornerRadius: CGFloat = 28
    private static let titleFontSize: CGFloat = 17
    private static let labelFontSize: CGFloat = 12

    var body: some View {
        Group {
            if let onTap {
                Button(action: onTap) {
                    cardSurface
                }
            } else {
                NavigationLink(value: AppRoute.bangumiInfo(bangumiID: item.id)) {
                    cardSurface
                }
            }
        }
        .buttonStyle(.plain)
        .kazumiZoomSource(id: item.id, namespace: zoomNamespace, cornerRadius: Self.cornerRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.displayName)
    }

    private var cardSurface: some View {
        HStack(alignment: .top, spacing: compact ? 12 : 16) {
            cover
            details
        }
        .padding(Self.contentPadding)
        .frame(
            maxWidth: .infinity,
            minHeight: cardMinHeight ?? (compact ? 144 : 160),
            alignment: .top
        )
        .background(
            KazumiPalette.contentCardShape(cornerRadius: Self.cornerRadius, scheme: colorScheme)
        )
    }

    // MARK: - 封面

    private var cover: some View {
        let width: CGFloat = compact ? 80 : 88
        let height = width / BangumiPosterCard.coverAspectRatio
        return BangumiRemoteImage(
            url: item.largeImage,
            targetSize: CGSize(width: width, height: height)
        )
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius - Self.contentPadding, style: .continuous))
    }

    // MARK: - 右侧详情

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.displayName)
                .font(.system(size: Self.titleFontSize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8).frame(height: 8)

            HStack(spacing: 8) {
                if showRating {
                    ratingInline
                }
                let supporting = item.supportingText
                if !supporting.isEmpty {
                    Text(supporting)
                        .font(.system(size: Self.labelFontSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                if let updateText {
                    pill(symbol: "clock", text: updateText)
                }
                if let currentEpisode {
                    pill(symbol: "list.number", text: String(localized: "第 \(String(describing: currentEpisode)) 集"))
                }
                if isWatching {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        .accessibilityLabel("正在追")
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var ratingInline: some View {
        Group {
            if item.ratingScore <= 0 {
                Text("暂无评分")
                    .font(.system(size: Self.labelFontSize))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                    Text(String(format: "%.1f", item.ratingScore))
                        .font(.system(size: Self.labelFontSize, weight: .bold))
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel(Text("评分 \(String(format: "%.1f", item.ratingScore))"))
            }
        }
    }

    private func pill(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: Self.labelFontSize, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule(style: .continuous).fill(KazumiPalette.accent(for: colorScheme).opacity(0.14)))
    }
}
