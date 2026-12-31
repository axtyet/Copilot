import SwiftUI

struct SpaceSuggestion: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case application(inactiveDays: Int?)
        case toolDirectory
    }

    let id: String
    let name: String
    let bytes: Int64
    let source: Source

    var detail: String {
        switch source {
        case .application(let days?): return "%lld 天未打开".localizedFormat(Int64(days))
        case .application(nil): return "应用迁移".localized
        case .toolDirectory: return "工具目录".localized
        }
    }

    static func largest(apps: [AppItem], tools: [DataDirItem]) -> [Self] {
        let applications = apps.compactMap { app -> Self? in
            guard app.status == AppStatus.local, app.sizeBytes > 0, app.showsAppData,
                  !app.isRunning, !app.isMASExternal, !app.isSystemApp, !app.needsSignatureAttention else { return nil }
            return Self(id: app.id, name: app.displayName, bytes: app.sizeBytes,
                        source: .application(inactiveDays: app.inactiveDays()))
        }
        let directories = tools.compactMap { item -> Self? in
            guard canSuggest(item), !item.sizeIsIncomplete, item.sizeBytes > 0 else { return nil }
            return Self(id: item.id, name: item.name, bytes: item.sizeBytes, source: .toolDirectory)
        }
        return Array((applications + directories).sorted {
            $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes
        }.prefix(5))
    }

    private static func canSuggest(_ item: DataDirItem) -> Bool {
        item.type == .dotFolder && item.status == DataDirStatus.local && item.isMigratable
            && !item.hasManagedLinkRecord && !item.hasMountTransferRecord && item.recoveryOperationID == nil
    }

    static func localTools(scanner: DataDirScanner = DataDirScanner(),
                           cache: ToolDirectorySizeCacheStore = .shared) async -> [DataDirItem] {
        let tools = await scanner.scanKnownDotFolders()
        let paused = await scanner.pausedMountDirectoriesSnapshot()
        let snapshot = cache.load()
        var results: [DataDirItem] = []
        for var item in tools where canSuggest(item) {
            guard !Task.isCancelled else { return [] }
            guard !directoryIncludesPausedMount(at: item.path, pausedMountDirectories: paused) else { continue }
            if let hit = snapshot.entries[item.id], hit.identity == ToolDirectorySizeCacheStore.identity(for: item) {
                item.applySize(DirectorySizeResult(bytes: hit.bytes, allocatedBytes: hit.allocatedBytes))
            } else {
                let target = item
                let size = await DiskScanScheduler.run(at: target.path) { cancelled in
                    measureDataDirectorySize(for: target, useCache: true, pausedMountDirectories: paused,
                                             allowWriteToCache: false, shouldCancel: cancelled)
                }
                item.applySize(size)
            }
            results.append(item)
        }
        return results
    }
}

struct SpaceSuggestionsCard: View {
    let apps: [AppItem]
    let isLow: Bool
    let canScan: Bool
    var onSelect: ((SpaceSuggestion) -> Void)? = nil
    @State private var expansion: Bool?
    @State private var tools: [DataDirItem]?
    @State private var hoveredID: String?

    private var expanded: Bool { expansion ?? isLow }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { expansion = !expanded } label: {
                HStack {
                    Text("可释放空间建议".localized).font(.headline)
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressButtonStyle())
            .accessibilityValue(expanded ? "已展开".localized : "已折叠".localized)
            if expanded {
                let rows = SpaceSuggestion.largest(apps: apps, tools: canScan ? tools ?? [] : [])
                if rows.isEmpty, tools != nil || !canScan {
                    Text("暂无可推荐的本机项目".localized).foregroundColor(.secondary)
                }
                ForEach(rows) { row in
                    Divider()
                    suggestionRow(row)
                }
                if tools == nil && canScan {
                    ProgressView("正在扫描...".localized).controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .modifier(AppListPanelStyle())
        .task(id: expanded && canScan) {
            tools = nil
            guard expanded && canScan else { return }
            let results = await SpaceSuggestion.localTools()
            guard !Task.isCancelled else { return }
            tools = results
        }
    }

    @ViewBuilder
    private func suggestionRow(_ row: SpaceSuggestion) -> some View {
        let content = HStack(spacing: 12) {
            Text(row.name).lineLimit(1).truncationMode(.middle).help(row.id)
            Spacer(minLength: 0)
            Text(row.detail).foregroundColor(.secondary)
            Text(LocalizedByteCountFormatter.string(fromByteCount: row.bytes))
                .monospacedDigit().frame(minWidth: 72, alignment: .trailing)
            if onSelect != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary.opacity(hoveredID == row.id ? 0.9 : 0.45))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(onSelect != nil && hoveredID == row.id ? Color.primary.opacity(0.05) : Color.clear)
        )
        .contentShape(Rectangle())

        if let onSelect {
            Button {
                onSelect(row)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoveredID = hovering ? row.id : (hoveredID == row.id ? nil : hoveredID)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(row.detail)
        } else {
            content
                .accessibilityElement(children: .combine)
        }
    }
}
