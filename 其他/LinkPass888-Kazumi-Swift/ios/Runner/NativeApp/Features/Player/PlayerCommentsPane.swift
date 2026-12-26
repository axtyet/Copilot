import SwiftUI

struct PlayerCommentsPane: View {
    @Environment(\.colorScheme) private var colorScheme

    var model: PlayerCommentsModel
    var episodeCount: Int
    var onSelectEpisode: (Int) -> Void
    var onSortChanged: () -> Void
    var onReload: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SwiftSelectionMenuButton(
                    selection: episodeSelection(),
                    title: model.commentEpisode.map { String(localized: "第 \(String(describing: $0)) 集") } ?? String(localized: "第 — 集"),
                    accessibilityLabel: model.commentEpisode.map { String(localized: "当前查看第 \(String(describing: $0)) 集评论") } ?? String(localized: "当前查看集数评论")
                )
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 44)

                Text(model.commentTotal == 0 ? String(localized: "暂无评论") : String(localized: "\(String(describing: model.commentTotal)) 条"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())

                Spacer(minLength: 4)

                SwiftSelectionMenuButton(
                    selection: .init(options: [
                        SystemMenuButton.Selection.Option(
                            title: String(localized: "最新优先"),
                            isSelected: !model.isCommentsAscending
                        ) {
                            if model.isCommentsAscending { model.isCommentsAscending = false }
                            onSortChanged()
                        },
                        SystemMenuButton.Selection.Option(
                            title: String(localized: "最早优先"),
                            isSelected: model.isCommentsAscending
                        ) {
                            if !model.isCommentsAscending { model.isCommentsAscending = true }
                            onSortChanged()
                        },
                    ]),
                    title: model.isCommentsAscending ? "最早优先" : "最新优先",
                    accessibilityLabel: String(localized: "评论排序")
                )
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 44)

                Button {
                    onReload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 32)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(.secondarySystemBackground))
                        )
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(model.isLoadingComments)
                .accessibilityLabel(String(localized: "刷新评论"))
            }
            .padding(.horizontal, 16)
            .frame(height: 44)

            if model.isLoadingComments && model.comments.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载评论…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.comments.isEmpty {
                if model.commentLoadFailed {
                    VStack(spacing: 10) {
                        Text("评论暂时未能加载")
                            .font(.subheadline.weight(.medium))
                        Text("请检查网络后重试，或换一集看看。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("重新加载") { onReload() }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                            .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("还没有人评论")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.comments) { comment in
                                CommentRowView(
                                    comment: comment,
                                    score: comment.rate > 0 ? comment.rate : nil,
                                    onExpand: { proxy.scrollTo(comment.id, anchor: .center) }
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                                .id(comment.id)

                                Divider().padding(.leading, 16)
                            }
                            if model.commentTotal > model.comments.count {
                                Text(String(localized: "已显示 \(String(describing: model.comments.count)) / \(String(describing: model.commentTotal)) 条评论"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 10)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func episodeSelection() -> SystemMenuButton.Selection {
        let total = episodeCount
        guard total > 0 else { return .init(options: []) }
        return .init(options: (1 ... total).map { ep in
            .init(title: String(localized: "第 \(String(describing: ep)) 集"), isSelected: model.commentEpisode == ep) {
                onSelectEpisode(ep)
            }
        })
    }
}
