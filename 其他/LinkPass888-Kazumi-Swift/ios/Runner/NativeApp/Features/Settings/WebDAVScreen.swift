import SwiftUI

struct WebDAVScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(\.colorScheme) private var colorScheme

    @State private var isBusy = false
    @State private var isTesting = false
    @State private var isSyncing = false
    @State private var progress: SyncProgress?
    @State private var syncDialogFailure: String?
    @State private var banner: KazumiBannerState?
    @State private var isCredentialsExpanded = false

    @AppStorage("webDavLastSyncAt") private var lastSyncAt: Double = 0
    @AppStorage("webDavLastSyncSummary") private var lastSyncSummary = ""
    @AppStorage("webDavLastSyncError") private var lastSyncError = ""
    @AppStorage("webDavDidAutoEnableOnce") private var didAutoEnableOnce = false

    private struct SyncProgress {
        var text: String
        var value: Double?
    }

    var body: some View {
        Form {
            connectionSection
            enableSection
            contentSection
            runSection
            resultSection
        }
        .overlay {
            if isSyncing || syncDialogFailure != nil {
                SyncProgressDialog(
                    stage: progress?.text ?? String(localized: "正在连接云盘…"),
                    value: progress?.value,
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
        .navigationTitle("多设备同步")
        .navigationBarTitleDisplayMode(.large)
        .scrollContentBackground(.hidden)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .onAppear {
            if settings.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isCredentialsExpanded = true
            }
        }
    }

    // MARK: - 段一 连接你的云盘

    private var connectionSection: some View {
        Section {
            credentialsRow

            if isCredentialsExpanded {
                HStack(spacing: 8) {
                    Text("服务器地址")
                        .frame(width: 88, alignment: .leading)
                    Spacer(minLength: 8)
                    TextField("", text: webDAVURLBinding)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    Text("用户名")
                        .frame(width: 88, alignment: .leading)
                    Spacer(minLength: 8)
                    TextField("", text: webDAVUserBinding)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    Text("密码")
                        .frame(width: 88, alignment: .leading)
                    Spacer(minLength: 8)
                    Group {
                        if isPasswordVisible {
                            TextField("", text: webDAVPasswordBinding)
                        } else {
                            SecureField("", text: webDAVPasswordBinding)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(maxWidth: .infinity, alignment: .trailing)

                    Button {
                        isPasswordVisible.toggle()
                    } label: {
                        Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                            .frame(width: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isPasswordVisible ? "隐藏密码" : "显示密码")
                }

                Button {
                    Task { await saveAndTest() }
                } label: {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .opacity(isTesting ? 1 : 0)
                        Text(isTesting ? "正在测试…" : "保存并测试")
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                .disabled(isBusy || !hasCredentials)
            }
        } header: {
            Text("连接你的云盘")
        } footer: {
            Text("地址、账号和密码只存在这台设备上，同步时直连你自己的云盘。")
        }
        .animation(nil, value: isCredentialsExpanded)
    }

    private var enableSection: some View {
        Section {
            Toggle("启用 WebDAV", isOn: enableBinding)
                .disabled(!hasCredentials)
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        }
    }

    private var credentialsRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isCredentialsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text("WebDAV")
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    Text(serverSummary)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                        .rotationEffect(.degrees(isCredentialsExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("WebDAV")
            .accessibilityValue(serverSummary)
            .accessibilityHint(isCredentialsExpanded ? "收起地址与账号" : "展开地址与账号")

        }
    }

    @State private var isPasswordVisible = false

    private var serverSummary: String {
        let raw = settings.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "未填写" }
        let withScheme = raw.contains("://") ? raw : "https://" + raw
        let host = URL(string: withScheme)?.host ?? raw
        let user = settings.webDAVUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return host }
        return "\(user)@\(host)"
    }

    // MARK: - 段二 要同步什么

    private var contentSection: some View {
        Section {
            Group {
                Toggle("观看记录", isOn: historyBinding)
                Toggle("收藏", isOn: collectBinding)
                Toggle("弹幕屏蔽词", isOn: shieldBinding)
            }
            .disabled(!canSync)
            .opacity(canSync ? 1 : 0.45)
            .accessibilityValue(canSync ? "" : "需要先连接")
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("要同步什么")
        }
    }

    // MARK: - 段三 立即同步

    private var runSection: some View {
        Section {
            Group {
                Button {
                    Task { await runSync(WebDAVSync.enabledContents(settings)) }
                } label: {
                    Text(isSyncing ? "正在同步…" : "立即同步")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!canSync || isBusy || WebDAVSync.enabledContents(settings).isEmpty)

            }
            .disabled(!canSync)
            .opacity(canSync ? 1 : 0.45)
            .accessibilityValue(canSync ? "" : "需要先连接")
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("立即同步")
        }
    }

    // MARK: - 段四 同步结果

    private var resultSection: some View {
        Section {
            Group {
                VStack(alignment: .leading, spacing: 4) {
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
            }
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            Text("同步结果")
        } footer: {
            if !lastSyncError.isEmpty {
                Text("下一次同步成功后会换回正常字样。")
            }
        }
    }

    private var lastSyncLine: String {
        guard lastSyncAt > 0 else { return String(localized: "还没同步过") }
        let date = Date(timeIntervalSince1970: lastSyncAt)
        let calendar = Calendar.current
        let time = KazumiTimeText.clock(date)
        if calendar.isDateInToday(date) { return String(localized: "上次同步 今天 \(String(describing: time))") }
        if calendar.isDateInYesterday(date) { return String(localized: "上次同步 昨天 \(String(describing: time))") }
        return String(localized: "上次同步 \(String(describing: SystemDateText.date(date, includeYear: false))) \(String(describing: time))")
    }

    // MARK: - 绑定

    private var webDAVURLBinding: Binding<String> {
        Binding(get: { settings.webDAVURL }, set: { settings.webDAVURL = $0 })
    }

    private var webDAVUserBinding: Binding<String> {
        Binding(get: { settings.webDAVUser }, set: { settings.webDAVUser = $0 })
    }

    private var webDAVPasswordBinding: Binding<String> {
        Binding(get: { settings.webDAVPassword }, set: { settings.webDAVPassword = $0 })
    }

    private var enableBinding: Binding<Bool> {
        Binding(
            get: { settings.webDavEnable },
            set: { settings.webDavEnable = $0 }
        )
    }

    private var historyBinding: Binding<Bool> {
        Binding(
            get: { settings.webDavEnableHistory },
            set: { settings.webDavEnableHistory = $0 }
        )
    }

    private var collectBinding: Binding<Bool> {
        Binding(
            get: { settings.webDavEnableCollect },
            set: { settings.webDavEnableCollect = $0 }
        )
    }

    private var shieldBinding: Binding<Bool> {
        Binding(
            get: { settings.webDavEnableDanmakuShield },
            set: { settings.webDavEnableDanmakuShield = $0 }
        )
    }

    private var hasCredentials: Bool {
        !settings.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !settings.webDAVUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !settings.webDAVPassword.isEmpty
    }

    private var canSync: Bool {
        hasCredentials && settings.webDavEnable
    }

    // MARK: - 同步

    private func runSync(_ contents: [WebDAVSync.Content]) async {
        guard !isBusy else { return }
        isBusy = true
        isSyncing = true
        progress = nil
        syncDialogFailure = nil
        defer {
            isBusy = false
            isSyncing = false
            progress = nil
        }
        let outcome = await WebDAVSync.sync(
            contents,
            settings: settings,
            library: library
        ) { event in
            progress = SyncProgress(
                text: event.text,
                value: event.total > 0 ? min(max(Double(event.current) / Double(event.total), 0), 1) : nil
            )
        }

        let now = Date().timeIntervalSince1970
        lastSyncAt = now
        if outcome.ok {
            lastSyncError = ""
            lastSyncSummary = outcome.summary
            progress = SyncProgress(text: outcome.summary, value: 1)
            try? await Task.sleep(nanoseconds: 500_000_000)
        } else {
            lastSyncError = outcome.message
            lastSyncSummary = ""
            syncDialogFailure = outcome.message
        }
        KazumiLogBuffer.network(outcome.log)
    }

    // MARK: - 连接

    private func saveAndTest() async {
        settings.webDAVURL = settings.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
        isBusy = true
        isTesting = true
        defer {
            isBusy = false
            isTesting = false
        }
        do {
            try await WebDAVClient(settings: settings).ping()
            if !didAutoEnableOnce
                && !settings.webDavEnable
                && !settings.webDavEnableHistory
                && !settings.webDavEnableCollect
                && !settings.webDavEnableDanmakuShield {
                didAutoEnableOnce = true
                settings.webDavEnable = true
                settings.webDavEnableHistory = true
                settings.webDavEnableCollect = true
                settings.webDavEnableDanmakuShield = true
            }
            withAnimation(.snappy) {
                banner = KazumiBannerState(title: "连接正常", variant: .success, mode: .automatic)
            }
            KazumiLogBuffer.network("WebDAV 保存并测试：连接通过")
        } catch {
            let reason = WebDAVSync.friendlyText(error)
            withAnimation(.snappy) {
                banner = KazumiBannerState(
                    title: String(localized: "无法连接 WebDAV"),
                    detail: reason,
                    variant: .failure,
                    mode: .automatic
                )
            }
            KazumiLogBuffer.network("WebDAV 保存并测试失败：\(WebDAVSync.technicalText(error))")
        }
    }
}
