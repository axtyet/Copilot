//
//  DiagnosticPreviewSheet.swift
//  mtsk
//
//  发送日志前的确认页：展示将要导出的条数/分类统计与前 100 行原文
//  （敏感行标黄），用户可按分类剔除或一键剔除敏感行后再分享。
//  不做全文编辑，删减 = 过滤维度。
//

import SwiftUI

struct DiagnosticPreviewSheet: View {
    let preview: AppLogger.DiagnosticExportPreview
    @Binding var excludedCategories: Set<LogCategory>
    @Binding var excludingSensitive: Bool
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.4))
                .frame(width: 36, height: 5)
                .padding(.top, 10)

            Text("发送前确认")
                .appFont(size: 17, weight: .semibold)
                .padding(.top, AppSpacing.small)

            Text(summaryLine)
                .appFont(size: 13)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppSpacing.large)
                .padding(.top, AppSpacing.xSmall)

            List {
                Section("级别统计") {
                    ForEach(preview.levelCounts, id: \.level) { item in
                        HStack {
                            Text(item.level)
                                .appFont(size: 14, weight: .medium)
                            Spacer()
                            Text("\(item.count) 条")
                                .appFont(size: 14)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .inkListRowSurface()

                Section("按分类剔除") {
                    ForEach(preview.categoryCounts, id: \.category) { item in
                        if let category = LogCategory(rawValue: item.category) {
                            Toggle(isOn: exclusionBinding(for: category)) {
                                HStack {
                                    Text(item.category)
                                        .appFont(size: 14)
                                    Spacer()
                                    Text("\(item.count) 条")
                                        .appFont(size: 13)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .inkListRowSurface()

                Section {
                    Toggle(isOn: $excludingSensitive) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("剔除敏感行")
                                .appFont(size: 14)
                            Text("同时不附带书源回放记录")
                                .appFont(size: 12)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("敏感内容（\(preview.sensitiveCount) 行）")
                }
                .inkListRowSurface()

                if preview.systemCrashReportCount > 0 {
                    Section("系统崩溃诊断") {
                        HStack {
                            Text("附带 \(preview.systemCrashReportCount) 份系统崩溃/卡死记录（仅调用栈，不含阅读内容）")
                                .appFont(size: 14)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    .inkListRowSurface()
                }

                if preview.hasReplayReport {
                    Section("回放记录") {
                        HStack {
                            Text(excludingSensitive ? "不附带（已随敏感内容剔除）" : "附带最近一次书源回放记录")
                                .appFont(size: 14)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    .inkListRowSurface()
                }

                Section("原文前 \(min(preview.sample.count, 100)) 行") {
                    ForEach(preview.sample) { line in
                        VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                            HStack(spacing: 6) {
                                Text("[\(line.level)]")
                                    .appFont(size: 11, weight: .semibold)
                                    .foregroundStyle(.secondary)
                                Text(line.category)
                                    .appFont(size: 11)
                                    .foregroundStyle(.secondary)
                                if line.isSensitive {
                                    Text("敏感")
                                        .appFont(size: 11, weight: .semibold)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.orange)
                                        .clipShape(Capsule())
                                }
                                Spacer()
                                Text(shortTime(line.timestamp))
                                    .appFont(size: 11)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(line.message)
                                .appFont(size: 13)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 2)
                        .listRowBackground(line.isSensitive ? Color.yellow.opacity(0.12) : InkPaper.cardSurface)
                    }
                }

                Section {
                    Text("将通过系统分享发送。日志包含书源地址与阅读记录，请勿发到公开群聊。")
                        .appFont(size: 12)
                        .foregroundStyle(.secondary)
                }
                .inkListRowSurface()
            }
            .listStyle(.insetGrouped)
            .appSettingsSurface()

            HStack(spacing: AppSpacing.compact) {
                Button("取消", action: onCancel)
                    .buttonStyle(AppSecondaryButtonStyle())
                    .frame(maxWidth: .infinity)

                Button("确认发送", action: onConfirm)
                    .buttonStyle(AppPrimaryButtonStyle())
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, AppSpacing.standard)
            .padding(.vertical, AppSpacing.compact)
            .background(InkPaper.groupedCanvas)
        }
        .appCanvasBackgroundCompat(InkPaper.groupedCanvas)
    }

    private var summaryLine: String {
        var parts = ["共 \(preview.totalCount) 条日志"]
        if preview.sensitiveCount > 0 {
            parts.append("\(preview.sensitiveCount) 条敏感")
        }
        if preview.hasReplayReport {
            parts.append("含回放记录")
        }
        if preview.systemCrashReportCount > 0 {
            parts.append("含 \(preview.systemCrashReportCount) 份崩溃诊断")
        }
        return parts.joined(separator: " · ")
    }

    private func exclusionBinding(for category: LogCategory) -> Binding<Bool> {
        Binding(
            get: { excludedCategories.contains(category) },
            set: { isExcluded in
                if isExcluded {
                    excludedCategories.insert(category)
                } else {
                    excludedCategories.remove(category)
                }
            }
        )
    }

    private func shortTime(_ isoTimestamp: String) -> String {
        // "2026-09-15T16:00:01Z" -> "16:00:01"
        if let range = isoTimestamp.range(of: "T") {
            let tail = String(isoTimestamp[range.upperBound...])
            return String(tail.prefix(8))
        }
        return isoTimestamp
    }
}
