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
    /// 阅读器字体管理内仍以弹窗呈现；功能页与书架走标准导航推入。
    var presentsAsSheet: Bool = false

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
        Group {
            if presentsAsSheet {
                CompatibleNavigationRoot {
                    contentList
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") {
                                    stopServer()
                                    dismiss()
                                }
                                .accessibilityIdentifier("wifiTransfer.done")
                            }
                        }
                }
            } else {
                contentList
                    .hidesNavigationBarCompat(false)
            }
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

    private var contentList: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: statusIcon)
                            .font(.system(size: 20))
                            .foregroundStyle(statusColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(statusTitle)
                                .font(.headline)
                            Text("确保电脑与本设备连接同一 Wi-Fi，在浏览器中打开以下地址：")
                                .font(.footnote)
                                .foregroundStyle(InkPaper.secondaryText)
                        }
                    }

                    switch state {
                    case .running(_, let urlString):
                        HStack {
                            Text(urlString)
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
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
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(XiangseStyle.accent)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(InkPaper.fieldFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(InkPaper.separator, lineWidth: 0.6)
                                )
                        )
                    case .starting:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在启动局域网服务…")
                                .font(.subheadline)
                                .foregroundStyle(InkPaper.secondaryText)
                        }
                    case .failed(let message):
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message)
                                .font(.subheadline)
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
                .padding(.vertical, 4)
            } footer: {
                Text(footerDescription)
                    .foregroundStyle(InkPaper.secondaryText)
            }
            .inkListRowSurface()

            Section {
                if events.isEmpty {
                    Text("等待接收文件…")
                        .font(.subheadline)
                        .foregroundStyle(InkPaper.secondaryText)
                } else {
                    ForEach(events) { event in
                        HStack(spacing: 10) {
                            Image(systemName: event.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(event.succeeded ? Color.green : Color.red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.fileName)
                                    .lineLimit(1)
                                Text(event.message)
                                    .font(.footnote)
                                    .foregroundStyle(event.succeeded ? InkPaper.secondaryText : Color.red)
                            }
                            Spacer()
                            Text(event.kind == .book ? "书籍" : "字体")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(InkPaper.fieldFill))
                        }
                    }
                }
            } header: {
                Text("本次传输记录")
                    .foregroundStyle(InkPaper.secondaryText)
            }
            .inkListRowSurface()
        }
        .listStyle(.insetGrouped)
        .appSettingsSurface()
        .tint(XiangseStyle.accent)
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .immersiveNavigationBarCompat()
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
