import SwiftUI
import UIKit

struct PlayerCastSheetView: View {
    var surface: PlayerSurfaceModel
    var mediaURL: String?
    var onGlass = false
    var onClose: () -> Void

    var body: some View {
        CastSheet(
            mediaURL: mediaURL,
            onPlay: { surface.play() },
            onPause: { surface.pause() },
            onSeek: { surface.seek(to: $0) },
            position: surface.currentTime,
            duration: surface.duration,
            onGlass: onGlass,
            onClose: onClose
        )
    }
}

struct PlayerVideoInfoSheet: View {
    var surface: PlayerSurfaceModel
    var menu: PlayerMenuModel
    var mediaURL: String?
    var superResolutionTitle: String
    var onGlass = false
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let info = surface.playbackInfo()
        let mediaURL = mediaURL
        let rows: [(title: String, value: String)] = [
            (String(localized: "视频编码"), info?.videoCodec ?? "—"),
            (String(localized: "分辨率"), info?.resolution ?? "—"),
            (String(localized: "帧率"), info?.frameRate ?? "—"),
            (String(localized: "码率"), info?.videoBitrate ?? "—"),
            (String(localized: "音频编码"), info?.audioCodec ?? "—"),
            (String(localized: "声道"), info?.audioChannels ?? "—"),
            (String(localized: "采样率"), info?.sampleRate ?? "—"),
            (String(localized: "容器"), info?.container ?? "—"),
            ("超分辨率", String(localized: "\(String(describing: superResolutionTitle)) · \(String(describing: surface.appliedShaderCount())) 颗着色器（已挂）")),
        ]
        return VStack(spacing: 0) {
                if onGlass {
                    PlayerDrawerHeader(
                        title: String(localized: "播放信息"),
                        onClose: onClose
                    )
                } else {
                    PlayerCenteredPanelHeader(
                        title: String(localized: "播放信息"),
                        onClose: onClose
                    )
                }
                ScrollView {
                VStack(spacing: 0) {
                    mediaURLRow(mediaURL)
                    Divider()
                        .background(onGlass ? Color.white.opacity(0.2) : Color.clear)
                        .padding(.leading, 16)
                    ForEach(rows.indices, id: \.self) { index in
                        if index > 0 {
                            Divider()
                                .background(onGlass ? Color.white.opacity(0.2) : Color.clear)
                                .padding(.leading, 16)
                        }
                        infoRow(rows[index])
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .background {
                if !onGlass {
                    KazumiPalette.groupedBackground(for: colorScheme)
                }
            }
            }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .playerPanelContentHeight(528)
        .task(id: menu.mediaURLCopiedSerial) {
            guard menu.mediaURLCopied else { return }
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            menu.mediaURLCopied = false
        }
        .onDisappear {
            menu.mediaURLCopied = false
        }
    }

    private var captionColor: Color {
        onGlass ? KazumiPalette.glassSecondaryText : KazumiPalette.secondaryText(for: colorScheme)
    }
    private var valueColor: Color {
        onGlass ? KazumiPalette.glassPrimaryText : Color.primary
    }

    private func infoRow(_ row: (title: String, value: String)) -> some View {
        HStack(spacing: 16) {
            Text(row.title)
                .font(.footnote)
                .foregroundStyle(captionColor)
            Spacer(minLength: 12)
            Text(row.value)
                .font(.system(size: 15).monospacedDigit())
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private func mediaURLRow(_ urlString: String?) -> some View {
        Button {
            guard let urlString else { return }
            UIPasteboard.general.string = urlString
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            menu.mediaURLCopied = true
            menu.mediaURLCopiedSerial &+= 1
        } label: {
            HStack(spacing: 16) {
                Text("媒体地址")
                    .font(.footnote)
                    .foregroundStyle(captionColor)
                Spacer(minLength: 12)
                Text(menu.mediaURLCopied ? "已复制" : (urlString ?? "—"))
                    .font(.system(size: 15).monospacedDigit())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(
                        menu.mediaURLCopied
                            ? KazumiPalette.accent(for: colorScheme)
                            : valueColor
                    )
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(urlString == nil)
        .accessibilityLabel("媒体地址")
        .accessibilityValue(menu.mediaURLCopied ? "已复制" : (urlString ?? String(localized: "不可用")))
        .accessibilityHint("点按复制完整地址")
    }
}
