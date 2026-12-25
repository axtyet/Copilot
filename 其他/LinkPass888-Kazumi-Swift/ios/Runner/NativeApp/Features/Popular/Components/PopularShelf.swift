import SwiftUI

struct PopularShelf: View {
    let row: PopularRow
    let tileWidth: CGFloat
    /// 安全区内的货架宽度；标题与「更多」只排到这里，不进竖栏。
    var viewportWidth: CGFloat? = nil
    /// 横向滚动区向右延伸穿过竖栏的量；封面穿过竖栏下方属正常行为，不在竖栏前截断。
    var trailingBleed: CGFloat = 0
    var zoomNamespace: Namespace.ID?
    /// 同一命名空间内，重复条目只在第一处货架登记缩放源。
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
            // 滚动视口向右延伸穿过竖栏，只在延伸后的右缘（原始宽度边缘）裁剪；
            // 外层布局宽仍是安全区宽，溢出绘制不改变货架在纵向堆栈中的占位，
            // 标题与轮播位置不受影响。无 viewportWidth 时按提议宽排布、不溢出。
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
