import SwiftUI

/// 文字阅读器与漫画阅读器共用的底部「缓存」面板：预设档位按钮 + 进度条 + 停止 / 失败详情 / 重试。
struct ReaderChapterCachePanel: View {
    struct Preset: Identifiable {
        let id: String
        let title: String
        let accessibilityIdentifier: String
        let action: () -> Void
    }

    let presets: [Preset]
    let isRunning: Bool
    let progress: ReaderChapterCacheProgress?
    var detailStatusText: String? = nil
    let preparationError: String?
    let report: ReaderChapterCacheReport?
    var preparingText: String = "正在读取目录…"
    var progressAccessibilityIdentifier: String = "reader.cache.progress"
    let onStop: () -> Void
    let onShowFailures: () -> Void
    let onRetry: ([ReaderChapterCacheRequest]) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                    if index > 0 {
                        ReaderSettingsVerticalDivider()
                    }
                    presetButton(preset)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, AppSpacing.compact)

            ReaderSettingsDivider()

            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                if isRunning {
                    if let progress {
                        ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                            .accessibilityIdentifier(progressAccessibilityIdentifier)
                        Text("已处理 \(progress.completed) / \(progress.total) 章 · 已有 \(progress.alreadyCached) · 新增 \(progress.saved) · 失败 \(progress.failed)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let detailStatusText, !detailStatusText.isEmpty {
                            Text(detailStatusText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        ProgressView(preparingText)
                    }
                    Button("停止缓存", action: onStop)
                } else if let error = preparationError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                } else if let report {
                    Text(report.message).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        if !report.failures.isEmpty {
                            Button("查看失败章节", action: onShowFailures)
                        }
                        if !report.retryRequests.isEmpty {
                            Button(report.wasCancelled ? "继续缓存" : "重试失败章节") {
                                onRetry(report.retryRequests)
                            }
                        }
                    }
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, AppSpacing.compact)
        }
        .frame(maxWidth: .infinity)
        .background(ReaderSettingsStyle.panelBackground)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ReadingChromeStyle.wellFill)
                .frame(height: 1)
        }
    }

    private func presetButton(_ preset: Preset) -> some View {
        Button(action: preset.action) {
            VStack(spacing: AppSpacing.xSmall) {
                Image(systemName: "square.and.arrow.down")
                    .appChromeFont(size: 22, weight: .light)
                Text(preset.title)
                    .appChromeFont(size: 15, weight: .medium)
            }
            .foregroundStyle(ReadingChromeStyle.onChrome(0.64))
            .frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(ReaderToolbarButtonStyle())
        .disabled(isRunning)
        .accessibilityIdentifier(preset.accessibilityIdentifier)
    }
}

struct ReaderChapterCacheFailuresSheet: View {
    let failures: [ReaderChapterCacheReport.Failure]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatibleNavigationRoot {
            List(failures) { failure in
                VStack(alignment: .leading, spacing: 4) {
                    Text(failure.request.chapter.title)
                    Text(failure.reason).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("未缓存的章节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
