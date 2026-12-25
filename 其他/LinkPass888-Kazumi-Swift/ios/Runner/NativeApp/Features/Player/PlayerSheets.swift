//
//  PlayerSheets.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：投屏与播放信息两个弹窗
//  （居中面板呈现）。
//  PlayerScreen 只传 surface、菜单状态、媒体地址与方向结果；
//  弹窗内的版面、文案、复制提示与关闭行为一行未改。
//

import SwiftUI
import UIKit

struct PlayerCastSheetView: View {
    var surface: PlayerSurfaceModel
    var mediaURL: String?
    /// 全屏抽屉的深色玻璃上（见 CastSheet.onGlass）。
    var onGlass = false
    var onClose: () -> Void

    /// 远程投屏：AirPlay / DLNA 二选一，版面见 `CastSheet`（design-cast.md）。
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
    /// 全屏抽屉的深色玻璃上：不要页面实底（LP 2026-12-11）。
    var onGlass = false
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// 播放信息：这一集文件的实际编码规格 + 媒体地址，只读。
    /// 值从 mpv 现读，拿不到的项写「—」；深浅色跟着主题走。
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
            // 超分到底有没有喂进 mpv：这里显示真正找到的着色器文件数
            // （Colo 2026-10-28：是 0 就是没挂上，是 6 但画面没变才是着色器本身的问题）。
            ("超分辨率", String(localized: "\(String(describing: superResolutionTitle)) · \(String(describing: surface.appliedShaderCount())) 颗着色器（已挂）")),
        ]
        // 不带 NavigationStack：面板挂播放页 overlay，内层导航
        // 容器会与外层栈冲突把播放页 pop 掉（LP 2026-12-11）。
        // 标题行自绘：抽屉居左、居中面板居中，关闭统一 X。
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
                    // 媒体地址放最上面（LP 2026-12-11），点按复制不变；
                    // 其余信息行顺序不变。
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
        // 居中面板期望高度：标题行 44 + 媒体地址行 44 +
        // 9 行信息各 44 + 底边距，值长折行留一点余量；
        // 超过外壳上限内部滚动（LP 2026-12-11：竖屏弹窗
        // 太长）。抽屉不读。
        .playerPanelContentHeight(528)
        // 「已复制」1.2 秒后收回；面板关掉时 .task 自动取消，
        // onDisappear 再把状态清干净，下次打开不带着上一次的。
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

    /// 信息行直接压在玻璃上（抽屉恒深色）：用白色系；
    /// 居中面板照旧语义色。
    private var captionColor: Color {
        onGlass ? KazumiPalette.glassSecondaryText : KazumiPalette.secondaryText(for: colorScheme)
    }
    private var valueColor: Color {
        onGlass ? KazumiPalette.glassPrimaryText : Color.primary
    }

    /// 播放信息里的一条：左标题、右值。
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

    /// 媒体地址：点一下复制完整地址；复制后右侧闪一下「已复制」并震一下。
    /// 屏上只显示一行、中间截断，长地址不会把排版撑破。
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
