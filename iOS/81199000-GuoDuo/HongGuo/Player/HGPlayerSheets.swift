import SwiftUI

enum HGCommentPolicy {
    /// 以前走官网公开页只有前 5 集有评论；现在走 App 分集评论接口（同绿果TV），每一集都能看
    static let publicEpisodes = Int.max
}

struct HGEpisodeSheet: View {
    let session: HGPlaybackSession
    let close: () -> Void
    /// 书本半折叠常驻：铺满右半屏、深色、让开右侧系统栏
    var fillsPane = false
    var trailingInset: CGFloat = 0
    /// 推荐流：点集不在本会话里换集，而是打开整部剧
    var onPick: ((Int) -> Void)? = nil
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.series.series_title).font(.headline).lineLimit(1)
                Spacer()
                Text("共 \(session.episodes.count) 集").font(.caption).foregroundStyle(HGTheme.textSecondary)
            }
            .padding(.horizontal, 18).padding(.trailing, trailingInset).padding(.top, 20).padding(.bottom, 12)
            let watched = HGLibrary.shared.watchedEpisodes(session.series.id)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 8)], spacing: 8) {
                        ForEach(Array(session.episodes.enumerated()), id: \.element.id) { i, ep in
                            Button { if let onPick { onPick(i) } else { session.go(to: i) }; close() } label: {
                                Text("\(ep.number)").font(.subheadline.monospacedDigit())
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(i == session.index ? HGTheme.accent : watched.contains(i) ? HGTheme.watchedFill : HGTheme.surfaceHigh,
                                                in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                                    .foregroundStyle(i == session.index ? Color.white : ep.locked == true ? HGTheme.textTertiary : watched.contains(i) ? HGTheme.watchedText : HGTheme.textPrimary)
                                    .overlay(alignment: .topTrailing) {
                                        if ep.locked == true { Image(systemName: "lock.fill").font(.system(size: 8)).padding(4).foregroundStyle(HGTheme.textTertiary) }
                                    }
                            }
                            .id(i)
                            .accessibilityIdentifier("hg.ep.\(ep.number)")
                        }
                    }
                    .padding(.horizontal, 16).padding(.trailing, trailingInset).padding(.bottom, 24)
                }
                .onAppear { proxy.scrollTo(session.index, anchor: .center) }
                .onChange(of: session.index) { _, i in withAnimation(.snappy) { proxy.scrollTo(i, anchor: .center) } }
            }
        }
        .padding(.trailing, 0)
        .background(fillsPane ? Color(uiColor: .secondarySystemBackground) : Color.clear)
        .environment(\.colorScheme, .dark)
    }
}
