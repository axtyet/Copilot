import SwiftUI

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
        .background(Color(.systemBackground), ignoresSafeAreaEdges: .bottom)
    }
}
