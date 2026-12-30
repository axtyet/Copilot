//
//  VoicePackLoginSheet.swift
//  mtsk
//
//  Dynamic Keychain-backed login/credential form for imported Legado HttpTTS voice packs.
//

import SwiftUI

struct VoicePackLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: DependencyContainer

    let profile: TTSProviderProfile
    let service: LegadoAccessActionService
    @ObservedObject var store: TTSProfileStore
    @State private var actionURL: URL?
    @State private var fieldValues: [String: String] = [:]
    @State private var isExecuting = false
    @State private var feedbackMessage: String?
    @State private var isError = false

    @MainActor
    init(
        profile: TTSProviderProfile,
        service: LegadoAccessActionService,
        store: TTSProfileStore = .shared
    ) {
        self.profile = profile
        self.service = service
        self.store = store
    }

    private var rule: LegadoHTTPTTSRule? {
        profile.voicePackConfig?.httpRule
    }

    private var fields: [LegadoLoginUIRow] {
        rule?.parseLoginUIFields() ?? []
    }

    private var webLoginURL: URL? {
        guard let raw = rule?.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !HTTPTTSProvider.looksLikeJavaScriptLogin(raw),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    var body: some View {
        NavigationView {
            Form {
                Section("语音包") {
                    HStack {
                        Text("名称")
                        Spacer()
                        Text(profile.name)
                            .foregroundStyle(.secondary)
                    }
                    if !profile.endpoint.isEmpty {
                        HStack {
                            Text("服务器")
                            Spacer()
                            Text(profile.endpoint)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                        }
                    }
                }

                if !fields.isEmpty {
                    Section {
                        ForEach(fields) { field in
                            let kind = field.type.lowercased()
                            if field.isButton {
                                Button(field.name) { submitLogin(field) }
                            } else if field.isSelect {
                                Picker(field.name, selection: selection(for: field)) {
                                    if let current = fieldValues[field.name],
                                       !current.isEmpty,
                                       !field.chars.contains(current) {
                                        Text(current).tag(current)
                                    }
                                    ForEach(field.chars, id: \.self) { Text($0).tag($0) }
                                }
                                .pickerStyle(.menu)
                            } else if kind == "password" {
                                SecureField(field.name, text: binding(for: field.name))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .onSubmit { submitFieldActionIfNeeded(field) }
                            } else {
                                TextField(field.name, text: binding(for: field.name))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .onSubmit { submitFieldActionIfNeeded(field) }
                            }
                        }
                    } header: {
                        Text("账号 / 鉴权字段")
                    } footer: {
                        Text("所有账号凭据仅保存在本机系统钥匙串中，导出分享语音包时会自动剔除。")
                    }
                } else if let webLoginURL {
                    Section("网页登录入口") {
                        Text(webLoginURL.absoluteString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Link("在系统浏览器中打开登录页", destination: webLoginURL)
                    }
                } else if let loginScript = rule?.loginUrl, !loginScript.isEmpty {
                    Section("脚本鉴权") {
                        Text("该规则使用内置登录脚本获取鉴权 Token，无需填写表单字段。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("立即执行登录脚本") {
                            submitLogin()
                        }
                    }
                }

                if let actionURL {
                    Link("打开操作返回的网页", destination: actionURL)
                }
                if let feedbackMessage {
                    Section {
                        Text(feedbackMessage)
                            .font(.footnote)
                            .foregroundStyle(isError ? .red : .green)
                    }
                }

                Section {
                    Button {
                        submitLogin()
                    } label: {
                        if isExecuting {
                            HStack {
                                ProgressView()
                                Text("正在验证并保存…")
                            }
                        } else {
                            Text("保存并执行登录")
                        }
                    }
                    .disabled(isExecuting)

                    Button("清除已保存凭据", role: .destructive) {
                        clearSavedCredentials()
                    }
                    .disabled(isExecuting)
                }
            }
            .appSettingsSurface()
            .disabled(isExecuting)
            .navigationTitle("语音包登录配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { loadExistingLoginInfo() }
        }
        .navigationViewStyle(.stack)
    }

    private func binding(for fieldName: String) -> Binding<String> {
        Binding(
            get: { fieldValues[fieldName] ?? "" },
            set: { fieldValues[fieldName] = $0 }
        )
    }

    private func selection(for row: LegadoLoginUIRow) -> Binding<String> {
        Binding(get: { fieldValues[row.name] ?? "" }, set: { value in
            guard fieldValues[row.name] != value else { return }
            fieldValues[row.name] = value
            if trimmedNonEmptyString(row.action) != nil { submitLogin(row) }
        })
    }

    private func loadExistingLoginInfo() {
        let stored = try? JSONDecoder().decode([String: String].self, from: Data(profile.loadCredential("loginInfo").utf8))
        let rows = fields
        fieldValues = LegadoLoginUIRow.valuesApplyingDefaults(rows: rows, stored: stored ?? [:])
        for row in rows where ["select", "toggle"].contains(row.type.lowercased()) && fieldValues[row.name] == nil {
            fieldValues[row.name] = row.chars.first
        }
    }

    /// 输入框回车时执行行上声明的 action（如 API Key 的 `savekey()`），与 Legado 一致。
    private func submitFieldActionIfNeeded(_ row: LegadoLoginUIRow) {
        guard trimmedNonEmptyString(row.action) != nil else { return }
        submitLogin(row)
    }

    /// 把 loginUi 选中的音色写回语音包配置：界面显示"音色: xxx"，缓存键随 voice 变化，
    /// 正在朗读的会话也会 force 重配以用新音色。
    private func applySelectedVoice(_ label: String) {
        let current = store.profiles.first(where: { $0.id == profile.id }) ?? profile
        guard current.voice != label else { return }
        var updated = current
        updated.voice = label
        store.updateVoicePackProfile(updated)
    }

    private func submitLogin(_ row: LegadoLoginUIRow? = nil) {
        guard !isExecuting else { return }
        // 纯展示按钮（如 MiMo 的"当前搭配"，action 为空）：不执行登录、不关闭页面。
        if let row, trimmedNonEmptyString(row.action) == nil {
            isError = false
            feedbackMessage = String(localized: "「\(row.name)」")
            return
        }
        isExecuting = true
        actionURL = nil
        feedbackMessage = nil
        isError = false
        let values = fieldValues
        let environment = container.environment
        Task { @MainActor in
            defer { isExecuting = false }
            do {
                let provider = HTTPTTSProvider(profile: profile, environment: environment)
                if let row, trimmedNonEmptyString(row.action) != nil {
                    let before = profile.loadCredential("loginInfo")
                    let url = try await provider.performFormAction(row, values: values, using: service)
                    if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { actionURL = url }
                    if profile.loadCredential("loginInfo") != before { loadExistingLoginInfo() }
                    // loginUi 动作（选角色/风格等）写进源级变量后已由 Provider 落盘；
                    // 这里把它同步成语音包的 voice。
                    if row.isButton || row.isSelect,
                       let label = HTTPTTSProvider.selectedVoiceLabel(
                           fromSourceVariables: provider.currentSourceVariables()
                       ) {
                        applySelectedVoice(label)
                    }
                    feedbackMessage = String(localized: "已执行「\(row.name)」")
                } else {
                    try await provider.executeLoginAsync(formValues: values)
                    // 保存后登录页保持打开，可继续点选音色 / 风格；不会自动关闭。
                    feedbackMessage = String(localized: "登录信息已安全保存到钥匙串，可继续在本页点选音色。")
                }
            } catch {
                isError = true
                feedbackMessage = error.localizedDescription
            }
        }
    }

    private func clearSavedCredentials() {
        profile.deleteCredentials()
        actionURL = nil
        loadExistingLoginInfo()
        isError = false
        feedbackMessage = String(localized: "已清除该语音包的本地登录凭据与 Token。")
    }
}
