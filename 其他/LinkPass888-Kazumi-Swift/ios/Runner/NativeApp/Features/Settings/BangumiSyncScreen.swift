import SwiftUI

struct BangumiSyncScreen: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    private enum Action {
        case verify
        case connect
        case sync
    }

    @State private var tokenText = ""
    @State private var isTokenVisible = false
    @State private var isTokenExpanded = false
    @State private var action: Action?
    @State private var tokenError: String?
    @FocusState private var tokenFocused: Bool
    @State private var message: String?
    @State private var failed = false
    @State private var progress: Double?
    @State private var syncDialogFailure: String?
    @State private var banner: KazumiBannerState?

    @AppStorage("bangumiLastSyncAt") private var lastSyncAt: Double = 0
    @AppStorage("bangumiLastSyncSummary") private var lastSyncSummary = ""
    @AppStorage("bangumiLastSyncError") private var lastSyncError = ""

    private var engine: BangumiSyncEngine { environment.bangumiSync }
    private var settings: SettingsStore { environment.settings }

    private var savedToken: String {
        settings.bangumiAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var configured: Bool { !savedToken.isEmpty }

    private var busy: Bool { action != nil || engine.isConnecting }

    var body: some View {
        Form {
            accountSection
            syncSection
            resultSection
            preferenceSection
        }
        .overlay {
            if action == .sync || syncDialogFailure != nil {
                SyncProgressDialog(
                    stage: progressText,
                    value: progress,
                    failure: syncDialogFailure,
                    onClose: { syncDialogFailure = nil }
                )
            }
        }
        .overlay(alignment: .top) {
            if let banner {
                KazumiBanner(
                    token: banner.id,
                    title: banner.title,
                    detail: banner.detail,
                    variant: banner.variant,
                    mode: banner.mode,
                    onDismiss: { withAnimation(.snappy) { self.banner = nil } }
                )
            }
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: banner != nil)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle("追番同步")
        .navigationBarTitleDisplayMode(.large)
        .scrollContentBackground(.hidden)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .interactiveDismissDisabled(busy)
        .onAppear {
            if tokenText.isEmpty { tokenText = savedToken }
            isTokenExpanded = savedToken.isEmpty
        }
        .onChange(of: tokenFocused) { _, focused in
            if !focused, tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tokenError = String(localized: "请填写 Access Token")
            }
        }
        .onChange(of: tokenError) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
    }

    // MARK: - 段一 Bangumi 账号

    private var accountSection: some View {
        Section {
            Group {
                Button {
                    isTokenExpanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text("Access Token")
                            .foregroundStyle(Color.primary)
                        Spacer(minLength: 8)
                        Text(tokenSummary)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.secondary)
                            .rotationEffect(.degrees(isTokenExpanded ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel("Access Token")
                .accessibilityValue(tokenSummary)
                .accessibilityHint(isTokenExpanded ? "收起令牌" : "展开令牌")

                if isTokenExpanded {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Group {
                                if isTokenVisible {
                                    TextField("Access Token", text: $tokenText)
                                } else {
                                    SecureField("Access Token", text: $tokenText)
                                }
                            }
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disabled(busy)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focused($tokenFocused)
                            .onChange(of: tokenText) {
                                tokenError = nil
                            }

                            if let tokenError {
                                Text(tokenError)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Button {
                            isTokenVisible.toggle()
                        } label: {
                            Image(systemName: isTokenVisible ? "eye.slash" : "eye")
                                .frame(width: 44)
                        }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                        .accessibilityLabel(isTokenVisible ? "隐藏访问令牌" : "显示访问令牌")
                    }

                    HStack(spacing: 12) {
                        Button {
                            openTokenPage()
                        } label: {
                            HStack(spacing: 4) {
                                Text("获取授权码")
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button {
                            saveToken()
                        } label: {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                    .opacity(action == .verify ? 1 : 0)
                                Text(action == .verify ? "正在测试…" : "保存并测试")
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    }
                    .disabled(busy)
                }
            }
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("Bangumi 账号")
        } footer: {
            Text(accountHint)
                .foregroundStyle(Color.secondary)
        }
    }

    private var tokenSummary: String {
        if engine.initialized || engine.hasSavedAccount { return engine.username }
        if configured { return String(localized: "已保存") }
        return String(localized: "未填写")
    }

    private var accountHint: String {
        if engine.initialized { return String(localized: "已连接 · \(engine.username)") }
        if engine.hasSavedAccount { return String(localized: "已登录 · \(engine.username)") }
        if configured { return String(localized: "令牌已保存，尚未验证") }
        return String(localized: "使用 Access Token 授权，令牌只存在本机")
    }

    // MARK: - 段二 同步

    private var syncSection: some View {
        Section {
            Group {
                Toggle("自动同步追番", isOn: Binding(
                    get: { settings.bangumiSyncEnable },
                    set: { toggleAutoSync($0) }
                ))
                .disabled(busy)

                Button {
                    startSync()
                } label: {
                    Text(action == .sync ? "正在同步…" : "立即同步追番")
                        .frame(maxWidth: .infinity)
                }
                .disabled(busy || !configured || needsVerify)
            }
            .disabled(!configured)
            .opacity(configured ? 1 : 0.45)
            .accessibilityValue(configured ? "" : "需要先连接")
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("同步")
        } footer: {
            Text("改追番状态时同步到 Bangumi；只同步追番状态，不动观看进度。")
        }
    }

    private var needsVerify: Bool {
        savedToken != tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 段三 同步结果

    private var resultSection: some View {
        Section {
            Group {
                Text(lastSyncLine)
                    .frame(minHeight: 24, alignment: .leading)

                if !lastSyncError.isEmpty {
                    Text(lastSyncError)
                        .font(.footnote)
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !lastSyncSummary.isEmpty {
                    Text(lastSyncSummary)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("同步结果")
        }
    }

    private var progressText: String {
        message ?? String(localized: "正在连接 Bangumi…")
    }

    private var lastSyncLine: String {
        guard lastSyncAt > 0 else { return String(localized: "还没同步过") }
        let date = Date(timeIntervalSince1970: lastSyncAt)
        let time = KazumiTimeText.clock(date)
        if Calendar.current.isDateInToday(date) { return String(localized: "上次同步 今天 \(time)") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "上次同步 昨天 \(time)") }
        return String(localized: "上次同步 \(SystemDateText.date(date, includeYear: false)) \(time)")
    }

    // MARK: - 段四 同步偏好

    private var preferenceSection: some View {
        Section {
            Group {
                Picker("冲突时以谁为准", selection: Binding(
                    get: { settings.bangumiSyncPriority },
                    set: { settings.bangumiSyncPriority = $0 }
                )) {
                    ForEach(BangumiSyncPriority.allCases) { option in
                        Text(option.optionTitle).tag(option.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .disabled(busy)

                Toggle("同步结果提示", isOn: Binding(
                    get: { settings.bangumiImmediateSyncToastEnable },
                    set: { settings.bangumiImmediateSyncToastEnable = $0 }
                ))
                .disabled(busy)

                Toggle("自动标记看过", isOn: Binding(
                    get: { settings.bangumiAutoMarkWatched },
                    set: { settings.bangumiAutoMarkWatched = $0 }
                ))
                .disabled(busy)
            }
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("同步偏好")
        } footer: {
            Text("播放到 90% 时在 Bangumi 标记该集为看过；默认关闭。")
        }
    }

    // MARK: - 动作

    private func saveToken() {
        guard !busy else { return }
        let trimmed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            tokenError = String(localized: "请填写 Access Token")
            return
        }
        action = .verify
        tokenError = nil
        syncDialogFailure = nil
        Task {
            defer { action = nil }
            do {
                try await engine.saveToken(trimmed)
                tokenText = trimmed
                withAnimation(.snappy) {
                    banner = KazumiBannerState(
                        title: String(localized: "已连接 · \(engine.username)"),
                        variant: .success,
                        mode: .automatic
                    )
                }
            } catch {
                let reason = BangumiSyncEngine.describeError(error)
                withAnimation(.snappy) {
                    banner = KazumiBannerState(
                        title: String(localized: "验证失败"),
                        detail: reason,
                        variant: .failure,
                        mode: .automatic
                    )
                }
            }
        }
    }

    private func openTokenPage() {
        guard let url = URL(string: "https://next.bgm.tv/demo/access-token") else { return }
        openURL(url) { accepted in
            if !accepted {
                withAnimation(.snappy) {
                    banner = KazumiBannerState(
                        title: String(localized: "无法打开浏览器"),
                        detail: String(localized: "请稍后重试"),
                        variant: .failure,
                        mode: .automatic
                    )
                }
            }
        }
    }

    private func toggleAutoSync(_ enabled: Bool) {
        guard !busy else { return }
        action = .connect
        Task {
            defer { action = nil }
            await engine.setEnabled(enabled)
            if enabled, let lastError = engine.lastError {
                lastSyncError = lastError
                failed = true
            }
        }
    }

    private func startSync() {
        guard !busy else { return }
        guard !needsVerify else {
            lastSyncError = String(localized: "账号信息已修改，请先保存并测试。")
            return
        }
        action = .sync
        failed = false
        progress = nil
        message = String(localized: "正在连接 Bangumi…")
        Task {
            defer { action = nil }
            do {
                try await engine.syncCollectibles(allowWhenAutoSyncDisabled: true) { text, current, total in
                    message = total > 0 ? "\(text) · \(current) / \(total)" : text
                    progress = total > 0 ? min(max(Double(current) / Double(total), 0), 1) : nil
                }
                let summary = String(localized: "追番状态已同步")
                lastSyncAt = Date().timeIntervalSince1970
                lastSyncError = ""
                lastSyncSummary = summary
                message = nil
                progress = 1
                try? await Task.sleep(nanoseconds: 500_000_000)
                progress = nil
            } catch {
                lastSyncAt = Date().timeIntervalSince1970
                lastSyncError = BangumiSyncEngine.describeError(error)
                lastSyncSummary = ""
                message = nil
                progress = nil
                failed = true
                syncDialogFailure = BangumiSyncEngine.describeError(error)
            }
        }
    }
}
