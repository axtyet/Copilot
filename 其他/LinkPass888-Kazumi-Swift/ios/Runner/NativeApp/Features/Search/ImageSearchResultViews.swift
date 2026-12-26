import SwiftUI

struct ImageSearchLinkPreview: View {
    let image: CGImage?
    let height: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        KazumiPalette.cardShape(cornerRadius: 18, scheme: colorScheme)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay {
                if let image {
                    Image(image, scale: 1, label: Text("图片链接"))
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct ImageSearchStatusView: View {
    let status: ImageSearchController.Status
    let canRetry: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("重新识别", action: onRetry)
                .buttonStyle(.bordered)
                .disabled(!canRetry)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private var icon: String {
        switch status {
        case .noMatches: "photo.on.rectangle"
        case .invalidLink, .unreadableLink: "link"
        case .unreadablePhoto, .imageTooLarge: "photo"
        case .rateLimited: "clock"
        case .failed: "wifi.exclamationmark"
        }
    }

    private var title: LocalizedStringResource {
        status == .noMatches ? "没有找到匹配画面" : "这次识别未完成"
    }

    private var message: LocalizedStringResource? {
        switch status {
        case .noMatches: nil
        case .invalidLink: "请输入有效的 HTTP 或 HTTPS 图片链接"
        case .unreadableLink: LocalizedStringResource("链接里没有可读取的图片", table: "ImageSearch")
        case .unreadablePhoto: "无法读取这张图片，请换一张"
        case .imageTooLarge: LocalizedStringResource("图片超过 25 MB，请换一张。", table: "ImageSearch")
        case .rateLimited: LocalizedStringResource("识别请求已达上限，请稍后再试。", table: "ImageSearch")
        case .failed: "图片搜索失败，请稍后重试"
        }
    }
}

struct TraceFrame: View {
    let result: TraceResultItem
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(KazumiPalette.cardSurface(for: colorScheme))
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let url = result.frameURL {
                    BangumiRemoteImage(url: url.absoluteString, contentMode: .fit)
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityLabel(String(localized: "\(String(describing: result.displayTitle))的匹配画面"))
    }

    private var placeholder: some View {
        Image(systemName: "film")
            .font(.system(size: 30, weight: .light))
            .foregroundStyle(.tertiary)
    }
}

struct BestMatchCard: View {
    let result: TraceResultItem
    let onSelect: () -> Void
    let onPreview: (URL) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var cardWidth: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text("相似度最高")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "\(String(describing: result.similarityText)) 相似"))
                        .font(.subheadline.weight(.bold))
                    Spacer(minLength: 0)
                }
                Text(result.displayTitle)
                    .font(.title3.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            if cardWidth >= 600 {
                HStack(alignment: .top, spacing: 0) {
                    TraceFrame(result: result)
                        .frame(width: max(200, cardWidth * 0.45))
                        .padding(.leading, 12)
                        .padding(.bottom, 12)
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    TraceFrame(result: result)
                        .padding(.horizontal, 20)
                    details
                }
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: CardWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(CardWidthKey.self) { cardWidth = $0 }
        .background(
            KazumiPalette.cardShape(cornerRadius: 16, scheme: colorScheme)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                metadata(icon: "movieclapper", label: result.episodeText)
                metadata(icon: "clock", label: result.timeRangeText)
            }
            .padding(.top, 16)

            if result.isLowSimilarity {
                Text("相似度偏低，建议对照画面，或换一张截图。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
            }

            HStack(spacing: 10) {
                Button(action: onSelect) {
                    Label("搜索这部番", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                .tint(KazumiPalette.accent(for: colorScheme))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                if let video = result.previewURL {
                    Button {
                        onPreview(video)
                    } label: {
                        Label("预览片段", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.top, 16)
        }
        .padding(20)
    }

    private func metadata(icon: String, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
            Text(label)
                .font(.footnote)
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(Color.secondary.opacity(0.12))
        )
    }
}

struct OtherMatchRow: View {
    let result: TraceResultItem
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 14) {
                TraceFrame(result: result)
                    .frame(width: 120)

                VStack(alignment: .leading, spacing: 6) {
                    Text(result.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                    Text(String(localized: "\(String(describing: result.episodeText)) · \(String(describing: result.similarityText)) 相似"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(result.timeRangeText)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(
                KazumiPalette.cardShape(cornerRadius: 16, scheme: colorScheme)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "搜索 \(String(describing: result.displayTitle))"))
    }
}

private struct CardWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
