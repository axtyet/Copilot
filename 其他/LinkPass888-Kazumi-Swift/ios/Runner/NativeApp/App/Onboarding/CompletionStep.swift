//
//  CompletionStep.swift
//  Kazumi
//
//  引导最后一屏，与欢迎屏同排版：左对齐大标题、白底、底部主按钮。
//  装了规则说「可以开始追番了」，没装说「进去后随时可以添加」。
//

import SwiftUI

struct CompletionStep: View {
    let onStart: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(PluginsController.self) private var plugins
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var iconScale: CGFloat = 0.86

    private var installedCount: Int { plugins.pluginList.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56, weight: .regular))
                    .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                    .scaleEffect(iconScale)
                    .accessibilityHidden(true)

                Text("设置完成")
                    .font(.largeTitle.bold())
                    .padding(.top, 20)

                Text(detail)
                    .font(.body)
                    .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 48)
            .padding(.bottom, 24)
        }
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom) {
            OnboardingPrimaryButton(title: "开始使用", action: onStart)
                .padding(.horizontal, 32)
                .padding(.bottom, 8)
                .background(KazumiPalette.background(for: colorScheme))
        }
        .onAppear {
            // 完成页一出现就算引导走完：这一屏被杀掉，下次也直接进主界面。
            settings.onboardingCompleted = true
            guard !reduceMotion else {
                iconScale = 1
                return
            }
            withAnimation(.easeOut(duration: 0.25)) { iconScale = 1 }
        }
    }

    private var detail: String {
        installedCount > 0
            ? String(localized: "已安装 \(String(installedCount)) 条规则，可以开始追番了。")
            : String(localized: "还没安装规则，进去后随时可以添加。")
    }
}
