import SwiftUI

struct CommentRowView: View {
    let comment: BangumiCommentItem

    var showsDate = false
    var score: Int?

    var onExpand: (() -> Void)?

    @State private var expanded = false

    @ScaledMetric(relativeTo: .footnote) private var starSize: CGFloat = 13

    private let avatarSize: CGFloat = 32
    private let gap: CGFloat = 10

    var body: some View {
        HStack(alignment: .top, spacing: gap) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                header
                content
                if !comment.replies.isEmpty { replies }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 主楼

    private var avatar: some View {
        KazumiAvatar(url: comment.userAvatar, size: avatarSize, focus: 0.2)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(comment.userName.isEmpty ? "匿名用户" : comment.userName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .lineLimit(1)
            if let score, score > 0 {
                ratingStars(score)
            }
            if showsDate {
                Spacer(minLength: 0)
                Text(Self.dateText(comment.updatedAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func ratingStars(_ score: Int) -> some View {
        HStack(spacing: 1) {
            ForEach(0 ..< 5, id: \.self) { index in
                let filled = score - index * 2
                Image(systemName: filled >= 2 ? "star.fill" : (filled == 1 ? "star.leadinghalf.filled" : "star"))
                    .font(.system(size: starSize, weight: .semibold))
                    .foregroundStyle(filled > 0
                                     ? AnyShapeStyle(KazumiPalette.accent(for: colorScheme))
                                     : AnyShapeStyle(Color.secondary.opacity(0.35)))
            }
        }
        .frame(width: starSize * 5 + 4, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(String(describing: score)) 分，满分 10 分"))
    }

    @ViewBuilder
    private var content: some View {
        if comment.isDeleted {
            Text("该评论已被删除")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            CommentBodyView(text: comment.comment)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 回复

    private var replies: some View {
        VStack(alignment: .leading, spacing: 10) {
            if expanded {
                ForEach(comment.replies) { reply in
                    replyRow(reply)
                }
                Button {
                    expanded = false
                } label: {
                    Text("收起")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    expanded = true
                    onExpand?()
                } label: {
                    Text(String(localized: "展开显示 \(String(describing: comment.replies.count)) 个回复"))
                        .font(.caption)
                        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func replyRow(_ reply: BangumiCommentReply) -> some View {
        HStack(alignment: .top, spacing: gap) {
            KazumiAvatar(url: reply.userAvatar, size: avatarSize, focus: 0.2)
            VStack(alignment: .leading, spacing: 2) {
                Text(reply.userName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                    .lineLimit(1)
                if reply.isDeleted {
                    Text("该评论已被删除")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    CommentBodyView(text: reply.content)
                }
            }
        }
    }

    private static func dateText(_ epoch: Int) -> String {
        guard epoch > 0 else { return "" }
        return SystemDateText.date(
            Date(timeIntervalSince1970: TimeInterval(epoch)),
            includeYear: true
        )
    }

    @Environment(\.colorScheme) private var colorScheme
}
