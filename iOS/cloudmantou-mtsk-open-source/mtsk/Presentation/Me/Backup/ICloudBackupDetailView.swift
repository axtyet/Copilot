//
//  ICloudBackupDetailView.swift
//  mtsk
//
//  「备份与同步 → iCloud 备份」二级详情页。
//  保留 ICloudBackupController 的开关默认值、调度、账户切换、忙碌互斥与独立快照逻辑。
//  区分连接失败与“暂无备份”；记录级显示上传状态与是否含本地书原件；恢复前展示校验预览。
//

import SwiftUI

struct ICloudBackupDetailView: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var controller: ICloudBackupController
    @ObservedObject private var store: ICloudBackupStore
    @AppStorage(ICloudBackupController.automaticKey) private var automatic = false
    @AppStorage(ICloudBackupController.includeBooksKey) private var includeBooks = true
    @AppStorage(ICloudBackupController.intervalKey) private var intervalHours = 24
    @State private var isLoadingPreview = false
    @State private var preparedRestore: ICloudBackupPreparedPreview?
    @State private var deleteCandidate: ICloudBackupRecord?
    @State private var paywall: PremiumFeature?
    @State private var connectionError: String?

    init(controller: ICloudBackupController) {
        self.controller = controller
        _store = ObservedObject(wrappedValue: controller.store)
    }

    private var showsProBadge: Bool {
        !container.entitlementStore.isUnlocked(.iCloudBackup)
    }

    var body: some View {
        List {
            connectionSection
            optionsSection
            recordsSection
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .tint(XiangseStyle.accent)
        .navigationTitle("iCloud 备份")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(controller.isWorking || isLoadingPreview)
        .task {
            await refreshStore()
        }
        .onChangeCompat(of: store.accountID) { _ in
            Task { await refreshStore() }
        }
        .onChangeCompat(of: automatic) { enabled in
            ICloudBackupScheduler.shared.schedule()
            if enabled {
                Task { _ = await controller.automaticBackupIfNeeded() }
            }
        }
        .onChangeCompat(of: intervalHours) { _ in
            ICloudBackupScheduler.shared.schedule()
        }
        .premiumPaywallSheet(feature: $paywall)
        .sheet(item: $preparedRestore) { preview in
            ICloudBackupRecordPreviewSheet(
                preview: preview,
                onConfirm: {
                    let target = preview.record
                    preparedRestore = nil
                    Task {
                        do {
                            try await controller.restore(target)
                        } catch {
                            handle(error)
                        }
                    }
                },
                onCancel: {
                    preparedRestore = nil
                }
            )
        }
        .alert(
            "删除这份 iCloud 备份？",
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            presenting: deleteCandidate
        ) { record in
            Button("取消", role: .cancel) { deleteCandidate = nil }
            Button("删除", role: .destructive) {
                deleteCandidate = nil
                Task {
                    do {
                        try await controller.delete(record)
                    } catch {
                        handle(error)
                    }
                }
            }
        } message: { record in
            Text("将从同一 Apple 账户的所有设备移除 \(record.modifiedAt.formatted(date: .abbreviated, time: .shortened)) 的备份快照。本机书籍不会被删除。")
        }
        .overlay {
            if controller.isWorking || isLoadingPreview {
                ProgressView(isLoadingPreview ? "正在读取备份信息…" : "正在处理 iCloud 备份…")
                    .padding(AppSpacing.standard)
                    .appBlurBackground(in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .pageLifecycleLog("ICloudBackupDetailView") {
            "records=\(store.records.count) automatic=\(automatic) includeBooks=\(includeBooks)"
        }
    }

    // MARK: - 分组

    private var connectionSection: some View {
        Section {
            HStack {
                Text("iCloud Drive")
                    .foregroundStyle(Color.skin(.primaryText))
                Spacer()
                Text(connectionStatusText)
                    .foregroundStyle(connectionStatusColor)
            }
            if let connectionError {
                Text(connectionError)
                    .font(.footnote)
                    .foregroundStyle(Color.skin(.secondaryText))
            }
            if let message = controller.message, message != connectionError {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Color.skin(.secondaryText))
                    .accessibilityIdentifier("icloud.backup.message")
            }
            if let lastPreparedAt = controller.lastPreparedAt {
                HStack {
                    Text("最近生成")
                        .foregroundStyle(Color.skin(.primaryText))
                    Spacer()
                    Text(lastPreparedAt.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(Color.skin(.secondaryText))
                        .monospacedDigit()
                }
            }
        } header: {
            Text("连接")
        } footer: {
            Text("最近生成时间仅表示本机已完成打包并交给 iCloud，各份备份的实际上传状态请查看下方「备份记录」。")
        }
    }

    private var optionsSection: some View {
        Section {
            Button {
                Task {
                    do {
                        try await controller.backup()
                        connectionError = nil
                    } catch {
                        handle(error)
                    }
                }
            } label: {
                HStack(spacing: AppSpacing.compact) {
                    Label("立即备份", systemImage: "icloud.and.arrow.up")
                    if showsProBadge {
                        Spacer()
                        PremiumFeatureBadge()
                    }
                }
            }
            .accessibilityIdentifier("icloud.backup.now")

            Toggle(isOn: Binding(
                get: { automatic },
                set: { enabled in
                    if !enabled {
                        automatic = false
                        return
                    }
                    Task {
                        do {
                            try await container.premiumGate.requireResolved(.iCloudBackup)
                            automatic = true
                        } catch {
                            handle(error)
                        }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("自动备份")
                        if showsProBadge {
                            PremiumFeatureBadge()
                        }
                    }
                    if automatic {
                        Text("\(intervalLabel(for: intervalHours)) · 由系统安排")
                            .font(.footnote)
                            .foregroundStyle(Color.skin(.secondaryText))
                    }
                }
            }
            .accessibilityIdentifier("icloud.backup.automatic")

            if automatic {
                Picker("备份间隔", selection: $intervalHours) {
                    Text("6 小时").tag(6)
                    Text("每天").tag(24)
                    Text("每 3 天").tag(72)
                }
                .pickerStyle(.menu)
            }

            Toggle("包含本地书原件", isOn: $includeBooks)
                .accessibilityIdentifier("icloud.backup.includeBooks")
        } header: {
            Text("备份选项")
        } footer: {
            Text("包含书源、书架、阅读进度、书签、划线、笔记与阅读设置；开启「包含本地书原件」会一并打包 EPUB、PDF 和 TXT 原件。关闭原件开关时，恢复本地书笔记仍需本机已有对应书籍。")
        }
    }

    private var recordsSection: some View {
        Section {
            Button {
                Task { await refreshStore() }
            } label: {
                HStack {
                    Label("刷新备份列表", systemImage: "arrow.clockwise.icloud")
                    Spacer()
                    if store.isSearching {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .accessibilityIdentifier("icloud.backup.refresh")

            if let connectionError, store.records.isEmpty {
                Text("无法读取 iCloud 备份列表：\(connectionError)")
                    .font(.footnote)
                    .foregroundStyle(Color.skin(.secondaryText))
            } else if store.isSearching && store.records.isEmpty {
                Text("正在读取 iCloud 备份列表…")
                    .font(.footnote)
                    .foregroundStyle(Color.skin(.secondaryText))
            } else if store.records.isEmpty {
                Text("暂无可显示的 iCloud 备份。")
                    .font(.footnote)
                    .foregroundStyle(Color.skin(.secondaryText))
            } else {
                ForEach(store.records) { record in
                    recordRow(record)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteCandidate = record
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
        } header: {
            Text("备份记录")
        } footer: {
            Text("每次备份单独保留快照，不会自动覆盖或删除旧备份，请留意 iCloud 空间。")
        }
    }

    private func recordRow(_ record: ICloudBackupRecord) -> some View {
        let includesBooks = !record.id.hasPrefix("mtsk-data-")
        let uploadStatus: String = {
            if let error = record.uploadError {
                return String(localized: "上传失败：\(error)")
            }
            return record.isUploaded ? String(localized: "已上传") : String(localized: "等待上传")
        }()
        let scopeText = includesBooks ? String(localized: "含本地书原件") : String(localized: "不含本地书原件")

        return BackupRecordActionRow(
            title: record.modifiedAt.formatted(date: .abbreviated, time: .shortened),
            subtitle: "\(uploadStatus) · \(scopeText)",
            subtitleIsError: record.uploadError != nil,
            previewLabel: String(localized: "预览并恢复"),
            previewIcon: "arrow.down.doc",
            deleteLabel: String(localized: "删除备份"),
            onPreview: { Task { await openPreview(for: record) } },
            onDelete: { deleteCandidate = record }
        )
    }

    // MARK: - 状态与动作

    private var connectionStatusText: String {
        if connectionError != nil {
            return String(localized: "不可用")
        }
        if store.accountID != nil {
            return String(localized: "已连接")
        }
        return String(localized: "待检查")
    }

    private var connectionStatusColor: Color {
        if connectionError != nil {
            return AppPalette.warning
        }
        if store.accountID != nil {
            return Color.skin(.secondaryText)
        }
        return Color.skin(.tertiaryText)
    }

    private func intervalLabel(for hours: Int) -> String {
        BackupIntervalFormatter.iCloudLabel(forHours: hours)
    }

    private func refreshStore() async {
        await controller.refresh()
        if store.accountID == nil {
            connectionError = controller.message ?? ICloudBackupError.unavailable.localizedDescription
        } else {
            connectionError = nil
        }
    }

    private func openPreview(for record: ICloudBackupRecord) async {
        guard !isLoadingPreview else { return }
        isLoadingPreview = true
        defer { isLoadingPreview = false }
        let includesBooks = !record.id.hasPrefix("mtsk-data-")
        preparedRestore = ICloudBackupPreparedPreview(
            record: record,
            includesLocalBooks: includesBooks
        )
    }

    private func handle(_ error: Error) {
        if let premium = error as? PremiumRequiredError {
            paywall = premium.feature
        } else {
            let text = error.localizedDescription
            controller.message = text
            if store.accountID == nil {
                connectionError = text
            }
        }
    }
}

private struct ICloudBackupPreparedPreview: Identifiable {
    let record: ICloudBackupRecord
    let includesLocalBooks: Bool
    var id: String { record.id }
}

private struct ICloudBackupRecordPreviewSheet: View {
    let preview: ICloudBackupPreparedPreview
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    BackupKeyValueRow(title: String(localized: "备份时间"), value: preview.record.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                    BackupKeyValueRow(title: String(localized: "上传状态"), value: preview.record.uploadError ?? (preview.record.isUploaded ? String(localized: "已上传") : String(localized: "等待上传")))
                    BackupKeyValueRow(title: String(localized: "本地书原件"), value: preview.includesLocalBooks ? String(localized: "包含") : String(localized: "未包含"))
                } header: {
                    Text("快照信息")
                }

                Section {
                    Text("将下载并校验备份包，按稳定 ID 合并书源、书架与阅读进度，默认保留本机较新的记录。")
                        .font(.footnote)
                        .foregroundStyle(Color.skin(.secondaryText))
                    Text("划线与笔记按各自更新时间合并；已存在的本地书籍不会被覆盖；阅读设置按备份恢复。")
                        .font(.footnote)
                        .foregroundStyle(Color.skin(.secondaryText))
                    if !preview.includesLocalBooks {
                        Text("此快照不含本地书籍原件，本地书笔记仅恢复到本机已有的对应书籍。")
                            .font(.footnote)
                            .foregroundStyle(Color.skin(.secondaryText))
                    }
                } header: {
                    Text("恢复时的变化")
                }
            }
            .appReadableListWidth()
            .inkScrollBackground()
            .tint(XiangseStyle.accent)
            .navigationTitle("恢复预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onConfirm) {
                        Text("恢复").fontWeight(.semibold)
                    }
                }
            }
        }
    }
}
