//
//  PlayerWideInfoCard.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：宽屏非全屏左栏下方番剧信息卡。
//  PlayerScreen 只传标题、番剧 ID、信息缓存与集数；库条目、设置和
//  主题色仍从同一 SwiftUI 环境读取，布局与文案不变。
//

import SwiftUI

/// 宽屏非全屏（Duo 展开 / iPad / 手机横屏 / 桌面窗口）左栏视频下方的番剧信息区：
/// 专注承载完整标题、评分、集数/开播信息、标签与可滚动简介；换源/追番/缓存操作统一置于右栏选集顶部就近操作。
struct PlayerWideInfoCard: View {
    var title: String
    var bangumiID: Int
    var bangumiInfo: PlayerBangumiInfoModel
    var currentEpisode: Int
    var totalEpisodes: Int

    @Environment(AppEnvironment.self) private var environment
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let episodeNumber = max(1, currentEpisode)
        let accent = KazumiPalette.accent(for: colorScheme)
        let entry = environment.library.entry(for: bangumiID)
        let rating = entry?.rating ?? bangumiInfo.item?.ratingScore ?? 0
        let airDate = !(entry?.airDate.isEmpty ?? true)
            ? (entry?.airDate ?? "")
            : (bangumiInfo.item?.airDate ?? "")
        let summary = !(entry?.summary.isEmpty ?? true)
            ? (entry?.summary ?? "")
            : (bangumiInfo.item?.summary ?? "")
        let tags: [String] = if let entry, !entry.tags.isEmpty {
            entry.tags
        } else if let info = bangumiInfo.item {
            info.tags.map(\.name).filter { !$0.isEmpty }
        } else {
            []
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if settings.showRating, rating > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(String(format: "%.1f", rating))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(accent)
                    .fixedSize()
                }
            }

            HStack(spacing: 6) {
                Text(String(localized: "正在播放 第 \(String(describing: episodeNumber)) 集"))
                    .font(.footnote.weight(.medium).monospacedDigit())
                    .foregroundStyle(accent)
                if totalEpisodes > 0 {
                    Text("·")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(String(localized: "共 \(String(describing: totalEpisodes)) 集"))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !airDate.isEmpty {
                    Text("·")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(airDate)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if !tags.isEmpty || !summary.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !tags.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(Array(tags.prefix(8)), id: \.self) { tag in
                                        Text(tag)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(
                                                Capsule(style: .continuous)
                                                    .fill(Color(.secondarySystemBackground))
                                            )
                                    }
                                }
                            }
                        }
                        if !summary.isEmpty {
                            Text(summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.bottom, 8)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 仅向下延伸至底部安全区，禁止向左侧（.leading）安全区外溢浅色背景，
        // 保证手机横屏非全屏时左侧灵动岛安全区从顶到底保持完整纯黑，不会上黑下白漏出半截灵动岛。
        .background(Color(.systemBackground), ignoresSafeAreaEdges: .bottom)
    }
}
