//
//  CloudReadingSyncSection.swift
//  mtsk
//
//  CloudKit 多端同步 PR7：独立于 iCloud 压缩包备份的「多设备实时同步」开关——
//  只同步阅读进度和划线/笔记这两类轻量元数据（不含正文缓存、封面大图），
//  默认关闭，和 iCloud 备份一样需要 Pro（同一个「iCloud 相关」权益桶）。
//

import SwiftUI

struct CloudReadingSyncSection: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject private var engine = CloudKitReadingSyncEngine.shared
    @State private var paywall: PremiumFeature?
    @State private var accessError: String?

    private var showsProBadge: Bool {
        !container.entitlementStore.isUnlocked(.iCloudBackup)
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { engine.isEnabled },
                set: { newValue in
                    accessError = nil
                    if !newValue {
                        engine.isEnabled = false
                        return
                    }
                    Task {
                        do {
                            try await container.premiumGate.requireResolved(.iCloudBackup)
                            engine.enable()
                        } catch is PremiumRequiredError {
                            paywall = .iCloudBackup
                        } catch {
                            accessError = error.localizedDescription
                        }
                    }
                }
            )) {
                BackupHubNavigationRow(
                    systemImage: "arrow.triangle.2.circlepath",
                    title: String(localized: "iCloud 阅读同步"),
                    subtitle: String(localized: "阅读进度、划线与笔记"),
                    showsProBadge: showsProBadge,
                    showsDisclosureIndicator: false
                )
            }
            .disabled(engine.unavailableReason != nil)
            .accessibilityIdentifier("cloudSync.reading.toggle")

            if engine.isEnabled {
                Button {
                    Task { await engine.syncNow() }
                } label: {
                    HStack(spacing: AppSpacing.compact) {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                            .foregroundStyle(XiangseStyle.accent)
                        Spacer()
                        if case .syncing = engine.status {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .accessibilityIdentifier("cloudSync.reading.now")
            }

            if let unavailableReason = engine.unavailableReason {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(AppPalette.warning)
                    Text(unavailableReason)
                        .font(.footnote)
                        .foregroundStyle(Color.skin(.secondaryText))
                }
                .padding(.vertical, 2)
                .accessibilityIdentifier("cloudSync.reading.unavailable")
            } else if let accessError {
                Text(accessError)
                    .font(.footnote)
                    .foregroundStyle(AppPalette.error)
            } else {
                statusLine
            }
        } header: {
            Text("多设备同步")
        } footer: {
            Text("备份可留存多个版本，恢复前可查看内容。\n阅读同步不传本地书原件，也不同步删除。")
        }
        .premiumPaywallSheet(feature: $paywall)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch engine.status {
        case .idle:
            EmptyView()
        case .syncing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在同步…")
            }
            .font(.footnote)
            .foregroundStyle(Color.skin(.secondaryText))
        case .succeeded(let date):
            Text("上次同步：\(date.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(Color.skin(.secondaryText))
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text("同步失败：\(message)")
                    .font(.footnote)
                    .foregroundStyle(AppPalette.error)
                if engine.isEnabled {
                    Text("请检查网络与 iCloud 账户后点击「立即同步」重试。")
                        .font(.caption)
                        .foregroundStyle(Color.skin(.secondaryText))
                }
            }
            .padding(.vertical, 2)
        }
    }
}
