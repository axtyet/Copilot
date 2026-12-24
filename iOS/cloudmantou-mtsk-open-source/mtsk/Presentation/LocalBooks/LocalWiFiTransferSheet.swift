//
//  LocalWiFiTransferSheet.swift
//  mtsk
//
//  SwiftUI sheet hosting the LAN Wi-Fi transfer server for local books and custom fonts.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct LocalWiFiTransferSheet: View {
    let initialTab: LocalWiFiTransferKind
    var localLibrary: LocalBookLibrary? = nil
    var onImportedFont: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var server: LocalWiFiTransferServer?
    @State private var sessionID: UUID?
    @State private var state: LocalWiFiTransferServer.State = .stopped
    @State private var events: [LocalWiFiTransferEvent] = []
    @State private var copiedToast = false
    @State private var previousIdleTimer = false

    private var allowBook: Bool { localLibrary != nil }
    private var allowFont: Bool { true }

    private var titleText: String {
        switch (allowBook, allowFont, initialTab) {
        case (true, true, _): return "WiFi 传书与字体"
        case (false, true, _): return "WiFi 传字体"
        default: return "WiFi 传书"
        }
    }

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(
                    title: titleText,
                    leading: { Color.clear.frame(width: AppControlMetrics.minimumTouchTarget, height: AppControlMetrics.minimumTouchTarget) },
                    trailing: {
                        Button("完成") {
                            stopServer()
                            dismiss()
                        }
                        .buttonStyle(AppPressableButtonStyle())
                        .appChromeFont(size: 16, weight: .medium)
                        .foregroundStyle(XiangseStyle.accent)
                        .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                        .accessibilityIdentifier("wifiTransfer.done")
                    }
                )

                List {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                Image(systemName: statusIcon)
                                    .font(.system(size: 20))
                                    .foregroundStyle(statusColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(statusTitle)
                                        .appFont(size: 15, weight: .semibold)
                                    Text("确保电脑与本设备连接同一 Wi-Fi，在浏览器中打开以下地址：")
                                        .appFont(size: 12)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            switch state {
                            case .running(_, let urlString):
                                HStack {
                                    Text(urlString)
                                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(XiangseStyle.accent)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button {
                                        #if canImport(UIKit)
                                        UIPasteboard.general.string = urlString
                                        #endif
                                        copiedToast = true
                                        Task {
                                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                                            copiedToast = false
                                        }
                                    } label: {
                                        Label(copiedToast ? "已复制" : "复制", systemImage: copiedToast ? "checkmark" : "doc.on.doc")
                                            .appFont(size: 13, weight: .medium)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(XiangseStyle.accent)
                                }
                                .padding(12)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(Color(.secondarySystemBackground))
                                )
                            case .starting:
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在启动局域网服务…")
                                        .appFont(size: 13)
                                        .foregroundStyle(.secondary)
                                }
                            case .failed(let message):
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(message)
                                        .appFont(size: 13)
                                        .foregroundStyle(.red)
                                    Button("重新启动服务") { startServer() }
                                        .buttonStyle(.borderedProminent)
                                        .tint(XiangseStyle.accent)
                                }
                            case .stopped:
                                Button("启动局域网服务") { startServer() }
                                    .buttonStyle(.borderedProminent)
                                    .tint(XiangseStyle.accent)
                            }
                        }
                        .padding(.vertical, 6)
                    } footer: {
                        Text(footerDescription)
                            .appChromeFont(size: 12)
                            .foregroundStyle(.secondary)
                    }

                    Section {
                        if events.isEmpty {
                            Text("等待接收文件…")
                                .appFont(size: 14)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(events) { event in
                                HStack(spacing: 10) {
                                    Image(systemName: event.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(event.succeeded ? Color.green : Color.red)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.fileName)
                                            .appFont(size: 14, weight: .medium)
                                            .lineLimit(1)
                                        Text(event.message)
                                            .appFont(size: 12)
                                            .foregroundStyle(event.succeeded ? Color.secondary : Color.red)
                                    }
                                    Spacer()
                                    Text(event.kind == .book ? "书籍" : "字体")
                                        .appFont(size: 11, weight: .medium)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                                }
                            }
                        }
                    } header: {
                        Text("本次传输记录")
                            .appChromeFont(size: 13, weight: .medium)
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                    }
                }
                .listStyle(.insetGrouped)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .hidesNavigationBarCompat(isNavigationRoot: true)
        }
        .onAppear {
            #if canImport(UIKit)
            previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
            startServer()
        }
        .onDisappear {
            stopServer()
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            #endif
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .background {
                stopServer()
            } else if phase == .active, server == nil {
                startServer()
            }
        }
    }

    private var statusIcon: String {
        switch state {
        case .running: return "wifi"
        case .starting: return "antenna.radiowaves.left.and.right"
        case .failed: return "wifi.exclamationmark"
        case .stopped: return "wifi.slash"
        }
    }

    private var statusColor: Color {
        switch state {
        case .running: return .green
        case .starting: return XiangseStyle.accent
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    private var statusTitle: String {
        switch state {
        case .running: return "局域网服务已就绪"
        case .starting: return "正在启动…"
        case .failed: return "服务启动失败"
        case .stopped: return "服务已停止"
        }
    }

    private var footerDescription: String {
        if allowBook && allowFont {
            return "支持上传 EPUB / PDF / TXT 本地书籍与 TTF / OTF / TTC 自定义字体。离开页面或退到后台时服务会自动关闭。"
        }
        return "支持上传 TTF / OTF / TTC 自定义字体，导入成功后立即生效。离开页面或退到后台时服务会自动关闭。"
    }

    private func startServer() {
        stopServer()
        let id = UUID()
        sessionID = id
        let library = localLibrary
        let onImportedFont = self.onImportedFont
        let config = LocalWiFiTransferServer.Configuration(
            initialTab: initialTab,
            preferredPort: 8080,
            allowBookUpload: allowBook,
            allowFontUpload: allowFont
        )
        let newServer = LocalWiFiTransferServer(
            configuration: config,
            uploadHandler: { kind, tempURL, _ in
                switch kind {
                case .book:
                    guard let library else {
                        throw LocalWiFiTransferUploadError(statusCode: 403, message: "当前页面未开放传书。")
                    }
                    try await library.importFile(tempURL, consumeTemporaryFile: true)
                    return "书籍已在书架中"
                case .font:
                    do {
                        let imported = try await ReaderAppearanceLibrary.shared.importFont(tempURL, reusingExisting: true)
                        await MainActor.run {
                            if sessionID == id { onImportedFont?(imported.postScriptName) }
                        }
                        return "已导入字体：\(imported.title)"
                    } catch let required as PremiumRequiredError {
                        throw LocalWiFiTransferUploadError(statusCode: 403, message: "自定义字体需解锁 \(required.feature.title) 后使用。")
                    }
                }
            },
            onStateChange: { newState in
                Task { @MainActor in
                    if sessionID == id { state = newState }
                }
            },
            onEvent: { event in
                Task { @MainActor in
                    if sessionID == id { events.insert(event, at: 0) }
                }
            }
        )
        server = newServer
        newServer.start()
    }

    private func stopServer() {
        sessionID = nil
        server?.stop()
        server = nil
        state = .stopped
    }
}
