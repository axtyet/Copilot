import SwiftUI

struct BangumiPosterCard: View {
    let item: BangumiItem
    var width: CGFloat?
    var titleAreaHeight: CGFloat?
    var canTap: Bool = true
    var onTap: ((BangumiItem) -> Void)?
    var zoomNamespace: Namespace.ID?

    @Environment(AppRouter.self) private var router
    @ScaledMetric(relativeTo: .footnote) private var titleBlockHeight: CGFloat = 34

    private static let cornerRadius: CGFloat = 12
    static let coverAspectRatio: CGFloat = 0.65

    var body: some View {
        Group {
            if canTap, onTap == nil {
                NavigationLink(value: AppRoute.bangumiInfo(bangumiID: item.id)) {
                    posterContent
                }
            } else {
                Button {
                    guard canTap else { return }
                    if let onTap {
                        onTap(item)
                    } else {
                        router.push(.bangumiInfo(bangumiID: item.id))
                    }
                } label: {
                    posterContent
                }
            }
        }
        .buttonStyle(.plain)
        .kazumiZoomSource(id: item.id, namespace: zoomNamespace, cornerRadius: Self.cornerRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.displayName)
    }

    private var posterContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            Text(item.displayName)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .lineSpacing(1.3 * 12 - 12)
                .multilineTextAlignment(.leading)
                .frame(height: titleAreaHeight ?? titleBlockHeight, alignment: .top)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.top, 6)
        }
        .frame(width: width)
    }

    @ViewBuilder
    private var cover: some View {
        let targetSize = width.map { CGSize(width: $0, height: $0 / Self.coverAspectRatio) }
        let image = BangumiRemoteImage(url: item.largeImage, targetSize: targetSize)
        if let width {
            image
                .frame(width: width, height: width / Self.coverAspectRatio)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        } else {
            image
                .aspectRatio(Self.coverAspectRatio, contentMode: .fill)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
    }
}
