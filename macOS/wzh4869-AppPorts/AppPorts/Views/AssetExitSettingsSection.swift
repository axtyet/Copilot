import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AssetExitSettingsSection: View {
    @State private var presented = false

    var body: some View {
        AppSettingsCard {
            AppSettingsRow(title: "资产清单与全部撤回检查".localized) {
                Button("检查".localized) { presented = true }
            }
        }
        .sheet(isPresented: $presented) { AssetExitSheet() }
    }
}

private struct AssetExitSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var operations = AppOperationState.shared
    @State private var report: AssetExitReport?
    @State private var scanning = false
    @State private var progress: String?
    @State private var error: String?
    @State private var confirmation = false
    @State private var disabledAgents = false
    @State private var reload = UUID()
    private let service = AssetExitService()
    private var busy: Bool { operations.isBusy || scanning || progress != nil }
    private var title: String { "资产清单与全部撤回检查".localized }
    private var actionTitle: String { report?.canDisable == true ? "停用后台代理".localized : "全部还原".localized }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSettingsStyle.sectionGap) {
            HStack {
                Text(title).font(AppSettingsStyle.sectionFont)
                Spacer()
                Button("刷新".localized) { refresh() }.disabled(busy)
                Menu("导出".localized) {
                    Button("导出 Markdown".localized) { save(.markdown) }
                    Button("导出 JSON".localized) { save(.json) }
                }.fixedSize().disabled(busy || report == nil)
            }
            if let report {
                summary(report)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppSettingsStyle.rowGap) {
                        ForEach(report.rows.indices, id: \.self) { index in
                            Divider()
                            entry(report.rows[index])
                        }
                    }
                }
            } else { Spacer() }
            if let error {
                Text(verbatim: error).foregroundStyle(AppSettingsStyle.error).textSelection(.enabled)
                    .lineLimit(5).help(error)
            }
            HStack(spacing: AppSettingsStyle.rowGap) {
                if scanning || progress != nil {
                    ProgressView().controlSize(.small)
                    Text(progress ?? "正在检查…".localized).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("关闭".localized) { dismiss() }.keyboardShortcut(.cancelAction).disabled(progress != nil)
                if let report, !report.rows.isEmpty || report.canDisable && !disabledAgents {
                    Button(actionTitle) { confirmation = true }
                        .disabled(busy || !(report.canRestore || report.canDisable))
                }
            }
        }
        .font(AppSettingsStyle.bodyFont)
        .padding(AppSettingsStyle.contentInset)
        .frame(minWidth: 570, idealWidth: 660, minHeight: 225,
               idealHeight: report?.rows.isEmpty == false ? 500 : 225)
        .background(AppSettingsStyle.background)
        .interactiveDismissDisabled(progress != nil)
        .task(id: reload) { await inspect() }
        .onChange(of: operations.recordsRevision) { _ in
            confirmation = false
            if progress == nil { reload = UUID() }
        }
        .alert(actionTitle, isPresented: $confirmation) {
            Button("取消".localized, role: .cancel) {}
            Button(actionTitle, role: .destructive) { execute() }
        } message: {
            Text(report?.canDisable == true
                ? "停用磁盘维护和应用更新守护？".localized
                : "请先退出相关应用。按顺序还原到本机，校验后清理外置副本。遇到问题会停止，已还原的项目保持不变。".localized)
        }
    }

    @ViewBuilder private func summary(_ report: AssetExitReport) -> some View {
        HStack {
            Text("已迁移资产".localized + " · \(report.rows.count) · " + AssetExitReport.size(report.total))
            Spacer()
            Text("本机磁盘".localized + " · " + String(format: "可用 %@".localized, AssetExitReport.size(report.available)))
        }.font(AppSettingsStyle.rowFont).monospacedDigit()
        if let shortage = report.shortage, shortage > 0 {
            Text(String(format: "本机还差 %@".localized, AssetExitReport.size(shortage)))
                .foregroundStyle(AppSettingsStyle.warning)
        }
        if report.pending > 0 || report.total == nil || report.available == nil && !report.rows.isEmpty {
            Text(AssetError.incomplete.localizedDescription).foregroundStyle(.secondary)
            if report.pending > 0 {
                Text("待完成".localized + " · \(report.pending)").foregroundStyle(.secondary)
            }
        } else if report.rows.isEmpty {
            if report.agentRequired {
                Text("后台代理仍有依赖，请先检查磁盘和更新任务。".localized).foregroundStyle(.secondary)
            } else if disabledAgents {
                Text("停用后台代理".localized + " · " + "已完成".localized).foregroundStyle(.secondary)
            }
        } else if report.canRestore {
            Text("空间足够，可按顺序还原。".localized).foregroundStyle(.secondary)
        }
    }

    private func entry(_ row: AssetExitReport.Row) -> some View {
        VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
            HStack {
                Text(verbatim: row.asset.name).font(AppSettingsStyle.rowFont).lineLimit(1)
                Spacer()
                Text(AssetExitReport.size(row.bytes)).monospacedDigit()
            }
            Text(verbatim: row.asset.local.path + " → " + row.asset.external.path)
                .font(AppSettingsStyle.secondaryFont).lineLimit(2).truncationMode(.middle)
                .foregroundStyle(.secondary).textSelection(.enabled)
                .help(row.asset.local.path + "\n" + row.asset.external.path)
            if row.backup == .excluded {
                Text("不在 Time Machine 默认备份范围内".localized)
                    .font(AppSettingsStyle.secondaryFont).foregroundStyle(AppSettingsStyle.warning)
            } else if row.backup == .unknown {
                Text(verbatim: "Time Machine · " + "未知".localized)
                    .font(AppSettingsStyle.secondaryFont).foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() {
        error = nil
        reload = UUID()
    }

    private func inspect() async {
        let request = reload
        scanning = true
        defer { if request == reload { scanning = false } }
        do {
            let result = try await service.inspect()
            guard !Task.isCancelled, request == reload else { return }
            report = result
        } catch {
            guard !Task.isCancelled, request == reload else { return }
            report = nil
            self.error = error.localizedDescription
        }
    }

    private func execute() {
        guard let report, !busy, report.canRestore || report.canDisable, let token = operations.begin() else { return }
        error = nil
        progress = actionTitle
        operations.startTask(for: token) {
            defer {
                progress = nil
                operations.finish(token, publishRecordsChange: report.canRestore)
                reload = UUID()
            }
            do {
                if report.canDisable {
                    try await service.disableAgents()
                    disabledAgents = true
                } else {
                    try await service.restore(report) { progress = $0 }
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ format: AssetExitReport.Format) {
        guard let report, !busy else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "AppPorts-\(Date.now.formatted(.iso8601.year().month().day())).\(format.rawValue)"
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url, let token = operations.begin() else { return }
        error = nil
        progress = "导出".localized
        operations.startTask(for: token) {
            defer {
                progress = nil
                operations.finish(token, publishRecordsChange: false)
            }
            do {
                try await Task.detached(priority: .utility) { try report.export(format).write(to: url, options: .atomic) }.value
            } catch { self.error = error.localizedDescription }
        }
    }
}
