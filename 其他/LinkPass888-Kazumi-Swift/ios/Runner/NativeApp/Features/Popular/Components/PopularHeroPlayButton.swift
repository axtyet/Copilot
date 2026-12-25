import SwiftUI

/// 推荐卡的独立播放入口，与封面的详情按钮分开。
struct PopularHeroPlayButton: View {
    let poster: PopularPoster
    var expanded = false

    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let title: LocalizedStringKey = "开始观看"
        Self.styledButton(title: title, expanded: expanded, colorScheme: colorScheme, action: play)
            .accessibilityLabel(Text(title))
            .accessibilityValue(poster.displayName.isEmpty ? Text("未知番剧") : Text(verbatim: poster.displayName))
            .disabled(router == nil || poster.id <= 0)
    }

    /// 外观可以独立渲染，不需要加载播放或用户存储依赖。
    static func styledButton(
        title: LocalizedStringKey,
        expanded: Bool,
        colorScheme: ColorScheme,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                // 深色也用主题的 onPrimary 深色档（默认绿 0xFF0A390F），与胶囊底色成对。
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .frame(maxWidth: expanded ? .infinity : nil, minHeight: 40)
                .background(Capsule().fill(KazumiPalette.accent(for: colorScheme)))
                // 触控区比可见胶囊高，不把背景一起撑大。
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 与点轮播封面同样进详情页，区别是这一页进入后直接弹出选源面板。
    private func play() {
        guard let router, poster.id > 0,
              router.selectedDestination == .popular,
              router.popularPath.isEmpty,
              router.pendingExternalLink == nil else { return }
        router.push(.bangumiSources(bangumiID: poster.id))
    }
}
