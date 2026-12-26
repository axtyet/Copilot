import SwiftUI

struct LibraryPosterCard: View {
    let entry: LibraryEntry
    let isPending: Bool
    var zoomNamespace: Namespace.ID?
    var cardWidth: CGFloat? = nil
    var onOpen: () -> Void
    var onChangeType: (CollectType) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private static let coverAspectRatio = BangumiPosterCard.coverAspectRatio
    private static let coverCornerRadius: CGFloat = PopularPosterTile.cornerRadius
    @ScaledMetric(relativeTo: .footnote) private var titleBlockHeight: CGFloat = 34

    var body: some View {
        ZStack(alignment: .topLeading) {
            NavigationLink(value: AppRoute.bangumiInfo(bangumiID: entry.id)) {
                VStack(alignment: .leading, spacing: 0) {
                    posterArtwork
                    footer
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Color.clear
                .aspectRatio(Self.coverAspectRatio, contentMode: .fit)
                .allowsHitTesting(false)
                .overlay(alignment: .bottomTrailing) {
                    statusMenu
                        .padding(6)
                }
        }
        .kazumiZoomSource(id: entry.id, namespace: zoomNamespace, cornerRadius: Self.coverCornerRadius)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityActions {
            ForEach(CollectType.enabledCases) { type in
                Button(type.buttonTitle) { onChangeType(type) }
            }
            Button("取消追番") { onChangeType(.none) }
        }
    }

    // MARK: - 封面

    private var posterArtwork: some View {
        let targetSize = cardWidth.map { CGSize(width: $0, height: $0 / Self.coverAspectRatio) }
        return Color.clear
            .aspectRatio(Self.coverAspectRatio, contentMode: .fit)
            .overlay {
                BangumiRemoteImage(url: entry.imageURL, targetSize: targetSize)
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.coverCornerRadius, style: .continuous))
    }

    private var statusMenu: some View {
        CollectStatusMenu(current: entry.collectType, onChange: onChangeType) {
            Image(systemName: entry.collectType.statusSymbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .frame(width: 32, height: 32)
                .kazumiGlassCapsule(interactive: true)
                .hitTarget44()
                .opacity(isPending ? 0.4 : 1)
        }
        .disabled(isPending)
    }

    // MARK: - 页脚

    private var footer: some View {
        Text(entry.displayName)
            .font(.caption)
            .foregroundStyle(.primary)
            .lineLimit(2)
            .lineSpacing(1.3 * 12 - 12)
            .multilineTextAlignment(.leading)
            .frame(height: titleBlockHeight, alignment: .top)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.top, 6)
    }

    private var accessibilityLabel: String {
        [entry.displayName, entry.collectType.title].joined(separator: "，")
    }
}
