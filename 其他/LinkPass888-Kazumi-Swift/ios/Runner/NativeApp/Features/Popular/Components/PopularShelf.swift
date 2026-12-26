import SwiftUI

struct PopularShelf: View {
    let row: PopularRow
    let tileWidth: CGFloat
    var viewportWidth: CGFloat? = nil
    var trailingBleed: CGFloat = 0
    var zoomNamespace: Namespace.ID?
    var suppressedZoomIDs: Set<Int> = []
    var onMore: (PopularListSource) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(row.items) { poster in
                        PopularPosterTile(
                            poster: poster,
                            tileWidth: tileWidth,
                            zoomNamespace: suppressedZoomIDs.contains(poster.id) ? nil : zoomNamespace
                        )
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .frame(width: viewportWidth.map { $0 + trailingBleed }, alignment: .leading)
            .clipped()
            .frame(width: viewportWidth, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(row.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(PopularColors.primary(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)

            if let list = row.list {
                Button {
                    onMore(list)
                } label: {
                    Text("更多")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多\(row.title)")
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .frame(width: viewportWidth, alignment: .leading)
    }
}
