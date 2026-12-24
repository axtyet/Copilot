import SwiftUI

/// The caller only activates/saves a cloud profile after this explicit action.
struct CloudTTSConsentView: View {
    let profile: TTSProviderProfile
    let onAllow: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var endpointResolution: CloudTTSConsentEndpointResolution {
        profile.cloudConsentEndpointResolution
    }

    private var recipient: String {
        if profile.isOfficial { return String(localized: "小米 MiMo") }
        switch endpointResolution {
        case .staticHost(let host):
            return host
        case .dynamicHTTPRule:
            return String(localized: "由 HTTP TTS 脚本在请求时动态决定")
        case .invalid:
            return String(localized: "未设置有效服务地址")
        }
    }

    var body: some View {
        CompatibleNavigationRoot {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("允许发送朗读文字吗？")
                        .font(.title2.bold())
                    Text(profile.isOfficial ? String(localized: "官方听书使用小米 MiMo 云端语音服务。") : String(localized: "你正在使用自行配置的云端语音服务。"))
                    Text("接收方：\(recipient)")
                        .font(.headline)
                        .textSelection(.enabled)
                    Text("使用此服务时，需要朗读的文字、音色、语速和模型参数会发送到上述地址，用于生成语音。启用预取时，接下来的部分文字也会提前发送。连接测试会发送固定的测试文字。")
                    Text("请求还会包含服务所需凭据；服务商可能处理 IP 地址和请求日志。文字可能包含你导入的个人信息，请勿发送不希望与服务商共享的内容。服务商的数据保留和删除规则见其政策。")
                    Link("阅读红笺墨语隐私政策", destination: AppAnnouncements.privacyPolicyURL)
                    if profile.isOfficial || recipient == "api.xiaomimimo.com" {
                        Link("小米 MiMo 隐私政策", destination: URL(string: "https://privacy.mi.com/XiaomiMiMoPlatform/zh_CN")!)
                    }
                    Text("你可以拒绝并继续使用系统语音，也可在听书设置中撤回授权。撤回会停止后续云端请求，但不能收回此前已发送的数据。")
                    Button {
                        CloudTTSConsentStore.shared.grant(for: profile)
                        onAllow()
                        dismiss()
                    } label: {
                        Text("同意并继续").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("tts.consent.allow")
                    .disabled(!endpointResolution.canGrantConsent)
                    Button("暂不允许", role: .cancel) { dismiss() }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("tts.consent.cancel")
                }
                .padding(24)
            }
            .navigationTitle("云端听书隐私")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
