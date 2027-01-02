import SwiftUI

struct StorageScreen: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.settingsDetailPush) private var settingsDetailPush
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var cacheBytes: Int?
    @State private var offlineBytes: Int64 = 0
    @State private var offlineEpisodes: Int = 0
    @State private var airTimeCache: (directory: String, fileCount: Int, bytes: Int) = ("", 0, 0)
    @State private var isClearing = false
    @State private var isConfirmingClear = false
    @State private var isConfirmingClearOffline = false
    @State private var legacyBytes: Int64?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Group {
                    Button {
                        isConfirmingClear = true
                    } label: {
                        labelValueRow("清除图片缓存", symbol: "photo.on.rectangle.angled", value: cacheDescription)
                    }
                    .disabled(isClearing)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("图片缓存")
            } footer: {
                Text("图片会在下次加载时重新下载。视频、记录与设置不会删除。")
            }

            Section {
                Group {
                    Button(role: .destructive) {
                        isConfirmingClearOffline = true
                    } label: {
                        labelValueRow("清除所有离线下载", symbol: "trash", value: offlineDescription, tint: .red)
                    }
                    .disabled(offlineEpisodes == 0)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("离线下载")
            } footer: {
                Text("删掉下载记录和已经下好的视频文件，不能恢复。")
            }

            if let legacyBytes {
                Section {
                    Group {
                        Button(role: .destructive) {
                            Task { await clearLegacy() }
                        } label: {
                            labelValueRow("清除旧版本离线下载", symbol: "trash", value: formattedSize(legacyBytes), tint: .red)
                        }
                        .disabled(isClearing)
                    }
                    .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                } header: {
                    Text("旧版本")
                } footer: {
                    Text("旧版本下载的格式无法兼容。")
                }
            }

            Section {
                Group {
                    labelValueRow("更新时间缓存", symbol: "clock.arrow.circlepath", value: airTimeCacheDescription)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("更新时间")
            } footer: {
                Text("放送时刻按季度缓存 7 天，离线时用旧数据。")
            }

            Section {
                Group {
                    Button {
                        openLogs()
                    } label: {
                        HStack {
                            Label("运行日志", systemImage: "doc.text.magnifyingglass")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("诊断")
            }

            if let message {
                Section {
                    Group {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                }
            }
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .settingsDetailNavigationTitle("存储与日志", .large)
        .scrollContentBackground(.hidden)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .task { await refreshSize() }
        .confirmationDialog("清除图片缓存？", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("清除图片缓存", role: .destructive) {
                Task { await clear() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("图片会在下次加载时重新下载。视频、记录和设置不会删除。")
        }
        .confirmationDialog(
            "清除所有离线下载？",
            isPresented: $isConfirmingClearOffline,
            titleVisibility: .visible
        ) {
            Button("清除所有离线下载", role: .destructive) {
                Task { await clearOffline() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已经下好的视频文件和下载记录会一起删掉，不能恢复。")
        }
    }

    @ViewBuilder
    private func labelValueRow(
        _ title: LocalizedStringKey,
        symbol: String,
        value: String,
        tint: Color? = nil
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: symbol)
                    .foregroundStyle(tint ?? Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(value)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 12) {
                Label(title, systemImage: symbol)
                    .foregroundStyle(tint ?? Color.primary)
                Spacer()
                Text(value)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var cacheDescription: String {
        if isClearing { return String(localized: "正在清除…") }
        guard let cacheBytes else { return String(localized: "正在统计…") }
        return String(format: "%.2f MB", Double(cacheBytes) / (1024 * 1024))
    }

    private var offlineDescription: String {
        guard offlineEpisodes > 0 else { return formattedSize(offlineBytes) }
        return String(localized: "\(String(describing: formattedSize(offlineBytes))) · \(String(describing: offlineEpisodes)) 集")
    }


    private func formattedSize(_ raw: Int64) -> String {
        let bytes = Double(raw)
        if bytes >= 1024 * 1024 * 1024 {
            return String(format: "%.2f GB", bytes / (1024 * 1024 * 1024))
        }
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB", bytes / (1024 * 1024))
        }
        if bytes > 0 {
            return String(format: "%.0f KB", bytes / 1024)
        }
        return "—"
    }

    private var airTimeCacheDescription: String {
        guard airTimeCache.bytes > 0 else { return "—" }
        let bytes = Double(airTimeCache.bytes)
        if bytes >= 1024 * 1024 * 1024 {
            return String(format: "%.2f GB", bytes / (1024 * 1024 * 1024))
        }
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB", bytes / (1024 * 1024))
        }
        return String(format: "%.0f KB", max(1, bytes / 1024))
    }

    private func openLogs() {
        if let settingsDetailPush {
            settingsDetailPush.push(.logs)
        } else {
            router.push(.logs)
        }
    }

    private func refreshSize() async {
        cacheBytes = await KazumiImageLoader.shared.diskSizeInBytes()
        airTimeCache = BangumiAirTimeService.shared.cacheDiagnostics()
        offlineBytes = await environment.downloads.totalBytes()
        offlineEpisodes = environment.downloads.records.reduce(0) {
            $0 + $1.episodes.filter(\.isPlayableOffline).count
        }
        legacyBytes = await AppEnvironment.legacyDownloadUsage()
    }

    private func clearLegacy() async {
        isClearing = true
        defer { isClearing = false }
        await AppEnvironment.clearLegacyDownloads()
        await refreshSize()
        message = String(localized: "已清除旧版本离线下载。")
    }

    private func clearOffline() async {
        isClearing = true
        defer { isClearing = false }
        await MainActor.run {
            environment.downloads.removeAllRecords()
        }
        try? await Task.sleep(for: .milliseconds(300))
        await refreshSize()
        message = String(localized: "已清除全部离线下载。")
    }

    private func clear() async {
        isClearing = true
        defer { isClearing = false }
        KazumiImageLoader.shared.clear()
        try? await Task.sleep(for: .milliseconds(300))
        await refreshSize()
        message = String(localized: "图片缓存已清除")
    }
}
