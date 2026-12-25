//
//  WelcomeStep.swift
//  Kazumi
//
//  引导第一屏：照苹果自家欢迎屏排版——左对齐大标题、图标功能行、
//  底部同意文案加继续按钮，白底不用分组灰底和卡片。
//

import SwiftUI

struct WelcomeStep: View {
    let onContinue: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    @State private var agreement: UsageAgreement.LoadState = .loading
    @State private var isShowingAgreement = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Image("OnboardingIcon")
                    .resizable()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
                    .accessibilityHidden(true)

                Text("欢迎使用 Kazumi")
                    .font(.largeTitle.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)

                Text("一款开源、可自定义番剧来源的追番客户端。")
                    .font(.body)
                    .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)

                VStack(alignment: .leading, spacing: 28) {
                    featureRow(
                        symbol: "doc.text",
                        title: "规则决定来源",
                        detail: "添加规则后，才能搜索和播放番剧"
                    )
                    featureRow(
                        symbol: "calendar",
                        title: "时间表",
                        detail: "按周几查看当天更新的番剧"
                    )
                    featureRow(
                        symbol: "arrow.triangle.2.circlepath",
                        title: "进度与备份",
                        detail: "Bangumi 同步、WebDAV 备份"
                    )
                }
                .padding(.top, 40)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 48)
            .padding(.bottom, 24)
        }
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                agreementLine
                    .padding(.horizontal, 32)
                OnboardingPrimaryButton(title: "继续", isEnabled: agreement.isLoaded) {
                    settings.onboardingAgreementVersion = UsageAgreement.version
                    onContinue()
                }
                .accessibilityLabel("继续设置 Kazumi")
                .padding(.horizontal, 32)
                .padding(.bottom, 8)
            }
            .background(KazumiPalette.background(for: colorScheme))
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            agreement = await UsageAgreement.load()
        }
        .sheet(isPresented: $isShowingAgreement) {
            UsageAgreementSheet(loadState: agreement)
        }
    }

    /// 同意文案：整行可点，只有「使用约定」四个字用强调色。
    private var agreementLine: some View {
        Button {
            isShowingAgreement = true
        } label: {
            Text(
                "\(Text("继续即表示你已阅读并同意《"))\(Text("使用约定").foregroundStyle(KazumiPalette.accent(for: colorScheme)))\(Text("》"))"
            )
            .font(.footnote)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("继续即表示你已阅读并同意《使用约定》")
        .accessibilityHint("打开使用约定")
    }

    private func featureRow(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
