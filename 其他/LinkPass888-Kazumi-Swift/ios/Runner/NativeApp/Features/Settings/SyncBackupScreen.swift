import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SyncBackupScreen: View {
    private enum BackupScope {
        case clipboard
        case file
    }

    @Environment(SettingsStore.self) private var settings
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.settingsDetailPush) private var settingsDetailPush
    @Environment(\.colorScheme) private var colorScheme

    @State private var backupMessage: String?
    @State private var backupMessageIsError = false
    @State private var backupMessageScope: BackupScope?
    @State private var backupMessageDismissTask: Task<Void, Never>?
    @State private var pendingPayload: SettingsBackup.Payload?
    @State private var isShowingRestoreConfirm = false
    @State private var isPickingBackupFile = false

    var body: some View {
        Form {
            Section {
                Group {
                    if let settingsDetailPush {
                        Button {
                            settingsDetailPush.push(SettingsDetailPage.bangumiSync)
                        } label: {
                            HStack(spacing: 8) {
                                serviceRow(
                                    title: "追番同步",
                                    subtitle: String(localized: "与 Bangumi 保持相同的追番状态"),
                                    status: bangumiStatusText
                                )
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        NavigationLink {
                            BangumiSyncScreen()
                        } label: {
                            serviceRow(
                                title: "追番同步",
                                subtitle: String(localized: "与 Bangumi 保持相同的追番状态"),
                                status: bangumiStatusText
                            )
                        }
                    }

                    if let settingsDetailPush {
                        Button {
                            settingsDetailPush.push(SettingsDetailPage.webDAV)
                        } label: {
                            HStack(spacing: 8) {
                                serviceRow(
                                    title: "多设备同步",
                                    subtitle: String(localized: "通过自己的云盘，在其他设备接着看"),
                                    status: webDAVStatusText
                                )
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        NavigationLink {
                            WebDAVScreen()
                        } label: {
                            serviceRow(
                                title: "多设备同步",
                                subtitle: String(localized: "通过自己的云盘，在其他设备接着看"),
                                status: webDAVStatusText
                            )
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }

            Section {
                Group {
                    Toggle("不含账号与密码", isOn: backupOmitCredentialsBinding)
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("设置备份")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(omitExplanation)
                    Text("备份包含应用设置、已安装的规则和添加的规则仓库。追番、观看历史、下载与播放器日志不在备份里。")
                }
            }

            Section {
                Group {
                    actionRow(String(localized: "导出到剪贴板"), icon: "arrow.up.doc", accessibility: String(localized: "导出到剪贴板")) { exportBackup() }
                    actionRow(String(localized: "从剪贴板恢复"), icon: "square.and.arrow.down", accessibility: String(localized: "从剪贴板恢复")) {
                        importBackupFromClipboard()
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("剪贴板")
            }

            Section {
                Group {
                    actionRow(String(localized: "导出到文件"), icon: "folder", accessibility: String(localized: "导出到文件")) { exportBackupToFile() }
                    actionRow(String(localized: "从文件恢复"), icon: "doc.badge.plus", accessibility: String(localized: "从文件恢复")) {
                        pickBackupFile()
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } header: {
                Text("文件")
            }
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .settingsDetailNavigationTitle("同步设置", .large)
        .overlay(alignment: .bottom) {
            if let backupMessage {
                backupBanner(backupMessage, isError: backupMessageIsError)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        .scrollContentBackground(.hidden)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .alert("恢复这些设置？", isPresented: $isShowingRestoreConfirm) {
            Button("恢复设置") { applyPendingBackup() }
            Button("取消", role: .cancel) { pendingPayload = nil }
        } message: {
            Text(restoreConfirmMessage)
        }
    }

    // MARK: - 文件面板（导出、导入共用一条）

    // MARK: - 服务行

    private func serviceRow(title: String, subtitle: String, status: String? = nil) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let status {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .hitTarget44(alignment: .leading)
    }

    private var bangumiStatusText: String {
        let engine = environment.bangumiSync
        if engine.isConnecting { return String(localized: "正在连接") }
        if engine.lastError != nil { return String(localized: "连接异常") }
        if settings.bangumiAccessToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty { return String(localized: "未连接") }
        return settings.bangumiSyncEnable ? String(localized: "已开启") : "已关闭"
    }

    private var webDAVStatusText: String {
        guard !settings.webDAVURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty else { return String(localized: "未配置") }
        guard settings.webDavEnable else { return "已关闭" }
        guard !WebDAVSync.enabledContents(settings).isEmpty else { return String(localized: "未选择内容") }
        return String(localized: "已开启")
    }

    private var omitExplanation: String {
        settings.settingsBackupOmitCredentials
            ? String(localized: "跳过追番同步、WebDAV、代理和自定义弹幕接口的账号密钥，其余设置照常恢复")
            : String(localized: "把同步账号、WebDAV、代理与自定义弹幕接口密钥一起导出，请只存放在自己可信的地方")
    }

    private var backupOmitCredentialsBinding: Binding<Bool> {
        Binding(
            get: { settings.settingsBackupOmitCredentials },
            set: { settings.settingsBackupOmitCredentials = $0 }
        )
    }

    // MARK: - 设置备份

    private func actionRow(
        _ title: String,
        icon: String,
        accessibility: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private func backupBanner(_ text: String, isError: Bool) -> some View {
        let tint = isError ? Color.orange : KazumiPalette.accent(for: colorScheme)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(KazumiPalette.groupedRow(for: colorScheme))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.14), radius: 12, y: 4)
        )
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func setBackupResult(_ text: String, isError: Bool) {
        let cleaned = text.hasSuffix("。") ? String(text.dropLast()) : text
        backupMessageDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            backupMessage = cleaned.isEmpty ? nil : cleaned
            backupMessageIsError = isError
        }
        guard !cleaned.isEmpty else { return }
        backupMessageDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { backupMessage = nil }
        }
    }

    private func backupText() -> String? {
        let snapshot = settings.backupSnapshot(omitCredentials: settings.settingsBackupOmitCredentials)
        guard !snapshot.isEmpty else { return nil }
        return SettingsBackup.encode(
            snapshot,
            rules: environment.plugins.pluginList.map { $0.toJSON() },
            ruleSources: RulesRepositoryStore.backupJSON()
        )
    }

    private func exportBackup() {
        backupMessageScope = .clipboard
        guard let text = backupText() else {
            setBackupResult(String(localized: "没有可导出的设置"), isError: true)
            return
        }
        UIPasteboard.general.string = text
        setBackupResult(String(localized: "已复制到剪贴板"), isError: false)
    }

    private func importBackupFromClipboard() {
        backupMessageScope = .clipboard
        setBackupResult("", isError: false)
        KazumiLogBuffer.network("剪贴板恢复：已按下，准备读剪贴板")
        guard let raw = UIPasteboard.general.string else {
            KazumiLogBuffer.network("剪贴板恢复：读到空（无内容或未授权）")
            setBackupResult(Self.clipboardEmptyMessage, isError: true)
            return
        }
        KazumiLogBuffer.network("剪贴板恢复：读到 \(raw.count) 字")
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            setBackupResult(Self.clipboardEmptyMessage, isError: true)
            return
        }
        acceptClipboardBackup(text)
    }

    private func acceptClipboardBackup(_ raw: String) {
        do {
            let payload = try SettingsBackup.decode(raw)
            guard payload.count > 0 else {
                setBackupResult(Self.emptyBackupMessage, isError: true)
                return
            }
            pendingPayload = payload
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard pendingPayload != nil else { return }
                isShowingRestoreConfirm = true
            }
        } catch {
            setBackupResult(error.localizedDescription, isError: true)
        }
    }

    private static let clipboardEmptyMessage = String(localized: "剪贴板里没有设置备份。先复制一段备份文本，或者改用从文件恢复。")
    private static let emptyBackupMessage = String(localized: "备份里没有设置内容")

    private func applyPendingBackup() {
        guard let payload = pendingPayload else { return }
        pendingPayload = nil
        let count = settings.applyBackup(payload.settings)
        let rules = payload.rules
            .map { Plugin(json: $0) }
            .filter { !$0.name.isEmpty && !$0.requiresNewerClient }
        let sources = payload.ruleSources
        Task { @MainActor in
            var restoredRules = 0
            var ruleFailure: String?
            if !rules.isEmpty {
                do {
                    try await environment.plugins.updatePlugins(rules)
                    restoredRules = rules.count
                } catch {
                    ruleFailure = error.localizedDescription
                }
            }
            let addedSources = sources.isEmpty ? 0 : RulesRepositoryStore().restoreBackup(sources)
            if let ruleFailure {
                setBackupResult(ruleFailure, isError: true)
                return
            }
            let message = Self.restoreResultMessage(settings: count, rules: restoredRules, sources: addedSources)
            setBackupResult(message, isError: false)
        }
    }

    private static func restoreResultMessage(settings count: Int, rules: Int, sources: Int) -> String {
        if rules > 0, sources > 0 {
            return String(localized: "已恢复 \(count) 项设置、\(rules) 条规则、\(sources) 个规则仓库")
        }
        if rules > 0 {
            return String(localized: "已恢复 \(count) 项设置、\(rules) 条规则")
        }
        if sources > 0 {
            return String(localized: "已恢复 \(count) 项设置、\(sources) 个规则仓库")
        }
        return String(localized: "已恢复 \(count) 项设置")
    }

    private nonisolated static func writeBackupFile(
        snapshot: [String: JSONValue],
        rules: [JSONValue],
        ruleSources: [JSONValue],
        to tempURL: URL
    ) async -> Bool {
        let text = SettingsBackup.encode(snapshot, rules: rules, ruleSources: ruleSources)
        do {
            try Data(text.utf8).write(to: tempURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func exportBackupToFile() {
        backupMessageScope = .file
        let snapshot = settings.backupSnapshot(omitCredentials: settings.settingsBackupOmitCredentials)
        guard !snapshot.isEmpty else {
            setBackupResult(String(localized: "没有可导出的设置"), isError: true)
            return
        }
        guard !isPickingBackupFile else { return }
        let rules = environment.plugins.pluginList.map { $0.toJSON() }
        let ruleSources = RulesRepositoryStore.backupJSON()
        let name = "kazumi-settings-\(Self.fileStampText()).json"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        isPickingBackupFile = true
        Task {
            let writeSucceeded = await Self.writeBackupFile(
                snapshot: snapshot,
                rules: rules,
                ruleSources: ruleSources,
                to: tempURL
            )
            guard writeSucceeded else {
                isPickingBackupFile = false
                setBackupResult(String(localized: "存不到这个位置，可能是空间不够，或者没有写入权限"), isError: true)
                return
            }
            DocumentPickerBridge.export(url: tempURL) { result in
                try? FileManager.default.removeItem(at: tempURL)
                isPickingBackupFile = false
                switch result {
                case .success:
                    afterPickerDismissed { setBackupResult(String(localized: "已导出到文件"), isError: false) }
                case .failure(let error):
                    guard !Self.isCancelled(error) else { return }
                    afterPickerDismissed {
                        setBackupResult(String(localized: "存不到这个位置，可能是空间不够，或者没有写入权限"), isError: true)
                    }
                }
            }
        }
    }

    private func pickBackupFile() {
        backupMessageScope = .file
        guard !isPickingBackupFile else { return }
        isPickingBackupFile = true
        DocumentPickerBridge.open(types: [.json, .plainText, .data]) { result in
            isPickingBackupFile = false
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                afterPickerDismissed { importBackupFromFile(url) }
            case .failure(let error):
                guard !Self.isCancelled(error) else { return }
                afterPickerDismissed {
                    setBackupResult(String(localized: "读不到这个文件，可能已被移动，或者没有访问权限"), isError: true)
                }
            }
        }
    }

    private func afterPickerDismissed(_ work: @escaping () -> Void) {
        let box = MainQueueWork(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { box.run() }
    }

    private static func isCancelled(_ error: Error) -> Bool {
        if let picker = error as? DocumentPickerBridge.PickerError {
            if case .cancelled = picker { return true }
        }
        return (error as NSError).code == NSUserCancelledError
    }

    private func importBackupFromFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var coordinated: Data?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            coordinated = try? Data(contentsOf: readURL)
        }
        if let coordinated {
            acceptBackup(Self.text(from: coordinated))
            return
        }
        do {
            let data = try Data(contentsOf: url)
            acceptBackup(Self.text(from: data))
        } catch {
            setBackupResult(String(localized: "读不到这个文件，可能已被移动，或者没有访问权限"), isError: true)
        }
    }

    private func acceptBackup(_ raw: String) {
        do {
            let payload = try SettingsBackup.decode(raw)
            guard payload.count > 0 else {
                setBackupResult(Self.emptyBackupMessage, isError: true)
                return
            }
            pendingPayload = payload
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard pendingPayload != nil else { return }
                isShowingRestoreConfirm = true
            }
        } catch {
            setBackupResult(error.localizedDescription, isError: true)
        }
    }

    private static func text(from data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        return String(decoding: data, as: UTF8.self)
    }

    private static func fileStampText() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return formatter.string(from: Date())
    }

    private var restoreConfirmMessage: String {
        guard let payload = pendingPayload else { return "" }
        var blocks = [
            String(localized: "备份时间：\(Self.timestampText(payload.exportedAt))\n")
                + String(localized: "共 \(payload.count) 项设置，将覆盖当前设置。"),
        ]
        if payload.ruleCount > 0 {
            blocks.append(String(localized: "备份里还有 \(payload.ruleCount) 条规则，会一起合并进来，同名规则以备份为准。"))
        }
        if payload.ruleSourceCount > 0 {
            blocks.append(String(localized: "备份里还有 \(payload.ruleSourceCount) 个规则仓库，会一起加进来。"))
        }
        if payload.settings.keys.contains(where: SettingsBackup.credentialKeys.contains) {
            blocks.append(String(localized: "恢复后请检查追番同步、多设备同步和自定义弹幕接口的凭据。"))
        }
        blocks.append(String(localized: "引导步骤、通知权限、设备同步状态不会被改动。"))
        return blocks.joined(separator: "\n\n")
    }

    private static func timestampText(_ date: Date?) -> String {
        guard let date else { return String(localized: "时间未知") }
        return "\(SystemDateText.date(date, includeYear: true)) \(KazumiTimeText.clock(date))"
    }
}

private struct MainQueueWork: @unchecked Sendable {
    private let work: () -> Void

    init(_ work: @escaping () -> Void) {
        self.work = work
    }

    func run() {
        work()
    }
}
