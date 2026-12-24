//
//  AudiobookCoverView.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/19.
//

import SwiftUI

/// 听书封面模式：微信读书标准 1:1 方形卡片 + 章节作者信息，支持点击翻转至正文。
struct AudiobookCoverView: View {
    @ObservedObject var session: ReadAloudSessionStore
    var onFlip: () -> Void = {}

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Spacer(minLength: 4)

                coverCard(in: geo.size)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onFlip()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("小说封面，点击翻转查看正文歌词")
                    .accessibilityAddTraits(.isButton)

                Spacer(minLength: 12)

                chapterAndAuthorSection
                    .padding(.horizontal, AppSpacing.extraLarge)

                Spacer(minLength: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Cover Card (微信读书 1:1 正方形卡片比例)

    @ViewBuilder
    private func coverCard(in size: CGSize) -> some View {
        // 微信读书标准：1:1 正方形卡片，按宽度约 65%~68% 缩放（最大 260pt，高度受限时等比缩小）
        let availableHeight = max(size.height - 70, 0)
        let maxSide = min(min(size.width * 0.68, 260), availableHeight)
        let cardSide = max(maxSide, 150)

        ZStack {
            coverImageContent(width: cardSide, height: cardSide)
                .frame(width: cardSide, height: cardSide)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(AudiobookTheme.divider.opacity(0.35), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 16, x: 0, y: 8)

            // 右上角“正文”切换微标（视觉示意，整张卡片统一响应点击，无手势竞争）
            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: AppSpacing.xSmall) {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 11, weight: .semibold))
                        Text("正文")
                            .appChromeFont(size: 11, weight: .medium)
                    }
                    .foregroundStyle(Color.white.opacity(0.95))
                    .padding(.horizontal, AppSpacing.small)
                    .padding(.vertical, 5)
                    .appBlurBackground(in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.20), lineWidth: 0.5)
                    )
                    .padding(10)
                    .accessibilityHidden(true)
                }
                Spacer()
            }
            .frame(width: cardSide, height: cardSide)
        }
    }

    @ViewBuilder
    private func coverImageContent(width: CGFloat, height: CGFloat) -> some View {
        if let uiImage = session.coverImage {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else if (!session.coverURL.isEmpty && !Self.isPlaceholderCoverURL(session.coverURL))
            || session.coverLocalPath?.isEmpty == false {
            // 复用项目已有解码封面组件：完整支持 Legado 书源解密、缓存、自定义 script 与本地路径
            DecodedCoverImageView(
                sourceID: session.coverSourceID ?? "",
                coverURL: session.coverURL,
                localPath: session.coverLocalPath,
                width: width,
                height: height,
                cornerRadius: 20
            ) {
                generativeDefaultCover
            }
        } else {
            generativeDefaultCover
        }
    }

    // MARK: - 智能占位图过滤（识别网络书源常见的粗糙“暂无封面”位图）

    static func isPlaceholderCoverURL(_ urlString: String?) -> Bool {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return true
        }
        let lower = raw.replacingOccurrences(of: "\\", with: "/")
        let placeholderKeywords = [
            "nocover",
            "no_cover",
            "no-cover",
            "defaultcover",
            "default_cover",
            "default-cover",
            "zanwu",
            "zan_wu",
            "nopic",
            "no_pic",
            "noimg",
            "no_img",
            "fengmian_default",
            "default.jpg",
            "default.png",
            "default.jpeg",
            "none.jpg",
            "none.png",
            "0_nocover"
        ]
        return placeholderKeywords.contains { lower.contains($0) }
    }

    // MARK: - 微信读书风格生成式艺术书封（纯 SwiftUI，宣纸/墨石装帧书名排版）

    private var generativeDefaultCover: some View {
        GenerativeCoverView(
            title: session.bookTitle.isEmpty ? "有声小说" : session.bookTitle,
            author: session.author
        )
    }

    // MARK: - Chapter & Author

    private var chapterAndAuthorSection: some View {
        VStack(spacing: 5) {
            Text(session.currentChapterTitle.isEmpty ? "正文" : session.currentChapterTitle)
                .appChromeFont(size: 18, weight: .bold)
                .foregroundStyle(AudiobookTheme.primaryText)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            HStack(spacing: 6) {
                let author = session.author.trimmingCharacters(in: .whitespacesAndNewlines)
                if !author.isEmpty {
                    Text(author)
                }
                let title = session.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty && !author.isEmpty {
                    Text("·")
                }
                if !title.isEmpty {
                    Text(title)
                }
            }
            .appChromeFont(size: 13)
            .foregroundStyle(AudiobookTheme.secondaryText)
            .multilineTextAlignment(.center)
            .lineLimit(1)
        }
    }
}

/// 微信读书风格的纯 SwiftUI 艺术书名封面：
/// - 依据书名稳定渲染典雅宣纸（浅色）/ 玄墨墨石（深色）背景
/// - 双层细线装帧内框
/// - 衬线宋体（Serif）大字标题排版 + 印章装饰微标 + 作者署名
/// - 彻底告别空白占位框或粗糙“暂无封面”位图，具备典藏实体书封艺术质感
struct GenerativeCoverView: View {
    let title: String
    let author: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = (colorScheme == .dark)

        ZStack {
            // 背景质感渐变（浅色为温润宣纸色，深色为玄墨墨石色）
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.145, green: 0.153, blue: 0.176), Color(red: 0.098, green: 0.106, blue: 0.125)]
                    : [Color(red: 0.984, green: 0.976, blue: 0.945), Color(red: 0.953, green: 0.941, blue: 0.898)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // 双层细线装帧内框（典藏书籍装帧质感）
            RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                .stroke(
                    isDark
                        ? Color.white.opacity(0.10)
                        : Color(red: 0.45, green: 0.40, blue: 0.32).opacity(0.20),
                    lineWidth: 0.8
                )
                .padding(10)

            VStack(spacing: 0) {
                // 顶端微标：MTSK 听书典藏
                Text("MTSK · AUDIO")
                    .tracking(2.5)
                    .appChromeFont(size: 8.5, weight: .semibold)
                    .foregroundStyle(
                        isDark ? Color.white.opacity(0.35) : Color(red: 0.45, green: 0.40, blue: 0.32).opacity(0.60)
                    )
                    .padding(.top, 22)

                Spacer(minLength: 8)

                // 书名核心排版（精致中文宋体/衬线，自适应字号）
                let displayTitle = title.isEmpty ? "有声小说" : title
                Text(displayTitle)
                    .font(.system(size: titleFontSize(for: displayTitle), weight: .bold, design: .serif))
                    .lineSpacing(5)
                    .foregroundStyle(
                        isDark ? Color(red: 0.94, green: 0.93, blue: 0.90) : Color(red: 0.16, green: 0.15, blue: 0.14)
                    )
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, AppSpacing.large)

                // 雅致细线装饰分隔符 + 听书印章微标
                HStack(spacing: 6) {
                    Rectangle()
                        .fill(
                            isDark ? Color.white.opacity(0.15) : Color(red: 0.45, green: 0.40, blue: 0.32).opacity(0.30)
                        )
                        .frame(width: 14, height: 0.6)

                    Text("有声书")
                        .tracking(1.5)
                        .appChromeFont(size: 8.5, weight: .medium, design: .serif)
                        .foregroundStyle(
                            isDark ? Color.white.opacity(0.45) : Color(red: 0.45, green: 0.40, blue: 0.32).opacity(0.70)
                        )

                    Rectangle()
                        .fill(
                            isDark ? Color.white.opacity(0.15) : Color(red: 0.45, green: 0.40, blue: 0.32).opacity(0.30)
                        )
                        .frame(width: 14, height: 0.6)
                }
                .padding(.vertical, AppSpacing.small)

                // 作者信息
                if !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(author)
                        .appChromeFont(size: 12, weight: .regular, design: .serif)
                        .foregroundStyle(
                            isDark ? Color.white.opacity(0.55) : Color(red: 0.38, green: 0.35, blue: 0.30)
                        )
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                }

                Spacer(minLength: 8)

                // 底部轻量留白平衡
                Color.clear
                    .frame(height: 14)
            }
        }
    }

    private func titleFontSize(for text: String) -> CGFloat {
        let count = text.count
        if count <= 5 { return 25 }
        if count <= 8 { return 22 }
        if count <= 12 { return 19 }
        return 17
    }
}

