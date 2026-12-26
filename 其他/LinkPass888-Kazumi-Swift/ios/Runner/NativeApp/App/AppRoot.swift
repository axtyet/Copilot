import SwiftUI

struct AppRoot: View {
    var failure: AppEnvironment.StartupFailure?

    @Environment(AppEnvironment.self) private var environment
    @Environment(SettingsStore.self) private var settings
    @Environment(\.openURL) private var openURL

    @State private var isShowingAppUpdate = false
    @State private var isOnboardingActive = false

    private var accentColor: Color {
        _ = environment.settings.themeColor
        return KazumiPalette.accentTint
    }

    var body: some View {
        Group {
            if let failure {
                StorageErrorView(failure: failure)
            } else if !settings.onboardingCompleted || isOnboardingActive {
                OnboardingFlow(isActive: $isOnboardingActive)
            } else {
                KazumiTabShell()
            }
        }
        .tint(accentColor)
        .onAppear {
            environment.router.isRootMounted = failure == nil
            if let link = AppRouter.pendingFromIntent {
                AppRouter.pendingFromIntent = nil
                environment.router.open(link)
            }
            environment.router.onExternalNavigationRequested?()
        }
        .onChange(of: environment.router.externalNavigationDeferralCount) { _, count in
            if count == 0 { environment.router.onExternalNavigationRequested?() }
        }
        .onChange(of: environment.router.externalNavigationRevision) { _, _ in
            isShowingAppUpdate = false
        }
        .task {
            guard failure == nil else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await environment.updates.checkOnLaunch(
                settings: environment.settings,
                plugins: environment.plugins
            )
            if environment.updates.appUpdate != nil,
               environment.router.externalNavigationRevision == 0,
               environment.router.pendingExternalLink == nil {
                isShowingAppUpdate = true
            }
        }
        .sheet(isPresented: Binding(
            get: { SourceSheetCoordinator.shared.isPresented },
            set: { SourceSheetCoordinator.shared.isPresented = $0 }
        ), onDismiss: {
            SourceSheetCoordinator.shared.dismiss()
            SourceSheetCoordinator.shared.clearIfNeeded()
            environment.router.onExternalNavigationRequested?()
        }) {
            if let controller = SourceSheetCoordinator.shared.controller {
                SourceSheet(
                    controller: controller,
                    onPlay: { name, item in
                        SourceSheetCoordinator.shared.onPlay?(name, item)
                    },
                    onOpenRuleShop: {
                        SourceSheetCoordinator.shared.onOpenRuleShop?()
                    }
                )
            }
        }
        .sheet(isPresented: $isShowingAppUpdate, onDismiss: {
            environment.updates.appUpdate = nil
        }) {
            if let notice = environment.updates.appUpdate {
                AppUpdateSheet(
                    notice: notice,
                    onSkip: {
                        settings.skippedAppUpdateVersion = notice.version
                        isShowingAppUpdate = false
                    },
                    onDownload: {
                        openURL(KazumiAppInfo.releasesURL)
                        isShowingAppUpdate = false
                    },
                    onLater: {
                        isShowingAppUpdate = false
                    }
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { environment.router.pendingImportRule != nil },
            set: { if !$0 { environment.router.pendingImportRule = nil } }
        )) {
            if let rule = environment.router.pendingImportRule {
                PluginImportSheet(initialText: rule) { summary in
                    try? await environment.plugins.updatePlugins(summary.plugins)
                    environment.router.pendingImportRule = nil
                }
            }
        }
    }
}

private struct AppUpdateSheet: View {
    @Environment(\.colorScheme) private var colorScheme

    @ScaledMetric(relativeTo: .title2) private var iconSize: CGFloat = 20
    @ScaledMetric(relativeTo: .footnote) private var captionFontSize: CGFloat = 13
    @ScaledMetric(relativeTo: .body) private var notesFontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var buttonFontSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var downloadMinHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var rowButtonMinHeight: CGFloat = 44

    let notice: AppUpdateService.AppUpdateNotice
    let onSkip: () -> Void
    let onDownload: () -> Void
    let onLater: () -> Void

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Button(action: onDownload) {
                Text("前往下载")
                    .font(.system(size: buttonFontSize, weight: .semibold))
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: downloadMinHeight)
                    .background {
                        RoundedRectangle(cornerRadius: KazumiPalette.cardCornerRadius, style: .continuous)
                            .fill(KazumiPalette.accent(for: colorScheme))
                    }
                    .contentShape(RoundedRectangle(cornerRadius: KazumiPalette.cardCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 12) {
                Button(action: onSkip) {
                    Text("跳过此版本 \(notice.version)")
                        .font(.system(size: buttonFontSize))
                        .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: rowButtonMinHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("跳过此版本 \(notice.version) 的提醒"))

                Button(action: onLater) {
                    Text("稍后")
                        .font(.system(size: buttonFontSize))
                        .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: rowButtonMinHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private var trimmedNotes: String {
        notice.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: iconSize))
                        .foregroundStyle(KazumiPalette.accent(for: colorScheme))

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("发现新版本")
                        Text(notice.version)
                            .foregroundStyle(Color.primary)
                    }
                    .font(.title2)
                    .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                    .padding(.leading, 10)

                    Text("当前版本 \(KazumiAppInfo.version)")
                        .font(.system(size: captionFontSize))
                        .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                        .padding(.leading, 8)

                    Spacer(minLength: 0)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("发现新版本 \(notice.version)，当前版本 \(KazumiAppInfo.version)"))

                Group {
                    if trimmedNotes.isEmpty {
                        Text("这个版本没有写更新日志。")
                    } else {
                        Text(verbatim: trimmedNotes)
                    }
                }
                .font(.system(size: notesFontSize))
                .foregroundStyle(trimmedNotes.isEmpty ? KazumiPalette.secondaryText(for: colorScheme) : Color.primary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        bottomBar
        }
        .presentationDetents([.medium])
    }
}
