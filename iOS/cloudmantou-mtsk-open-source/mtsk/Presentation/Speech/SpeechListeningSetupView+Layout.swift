//
//  SpeechListeningSetupView+Layout.swift
//  mtsk
//
//  听书设置页（演员表样式）的版面部件：卡片、分组标题、行、按钮。只管样式，不读写页面状态，
//  所以单独放一个文件；页面状态和各段内容在 SpeechListeningSetupView.swift。
//

import SwiftUI

extension SpeechListeningSetupView {
    func bottomBarContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, AppSpacing.standard)
            .padding(.top, AppSpacing.compact)
            .padding(.bottom, AppSpacing.small)
            .background(InkPaper.groupedCanvas.opacity(0.97).ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) { Rectangle().fill(InkPaper.separator).frame(height: 0.5) }
    }

    /// 墨底纸字的主按钮；旁边小字写当前用的语音服务。
    func primaryButton(_ title: String, detail: String?, identifier: String, disabled: Bool,
                               action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
        return Button(action: action) {
            HStack(spacing: AppSpacing.small) {
                Text(title).appFont(size: 17, weight: .semibold)
                if let detail, !detail.isEmpty {
                    Text(detail).appFont(size: 13).opacity(0.62).lineLimit(1)
                }
            }
            .foregroundStyle(InkPaper.groupedCanvas)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(shape.fill(InkPaper.primaryText))
            .contentShape(shape)
        }
        .buttonStyle(AppPressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .accessibilityIdentifier(identifier)
    }

    func secondaryButton(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
        return Button(action: action) {
            Text(title)
                .appFont(size: 15, weight: .medium)
                .foregroundStyle(InkPaper.primaryText)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(shape.fill(InkPaper.cardSurface))
                .overlay(shape.strokeBorder(InkPaper.separator, lineWidth: 0.5))
                .contentShape(shape)
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    func sectionHeader(_ title: String) -> some View {
        sectionHeader(title) { EmptyView() }
    }

    func sectionHeader<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center) {
            Text(title)
                .appFont(size: 13, weight: .medium)
                .foregroundStyle(InkPaper.secondaryText)
            Spacer(minLength: AppSpacing.small)
            trailing()
        }
        .frame(minHeight: 28)
        .padding(.horizontal, AppSpacing.xSmall)
        .padding(.top, AppSpacing.extraLarge)
        .padding(.bottom, AppSpacing.small)
    }

    func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
        return VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity)
            .background(shape.fill(InkPaper.cardSurface))
            .overlay(shape.strokeBorder(InkPaper.separator, lineWidth: 0.5))
    }

    func rowDivider(inset: CGFloat = AppSpacing.standard) -> some View {
        Rectangle()
            .fill(InkPaper.separator)
            .frame(height: 0.5)
            .padding(.leading, inset)
    }

    func pickerRow<Picked: View>(_ title: String, @ViewBuilder picker: () -> Picked) -> some View {
        HStack(spacing: AppSpacing.compact) {
            Text(title)
                .appFont(size: 15)
                .foregroundStyle(InkPaper.primaryText)
            Spacer(minLength: AppSpacing.compact)
            picker()
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(InkPaper.secondaryText)
        }
        .frame(minHeight: 48)
        .padding(.leading, AppSpacing.standard)
        .padding(.trailing, AppSpacing.small)
    }

    /// 选项行：左边标题，右边是当前值 + 上下箭头，点开是系统菜单。值用页面字号和次级色，
    /// 不用 Picker 自带的大号强调色标签（那个在纸色页面上很突兀）。
    func menuRow<Options: View>(_ title: String, value: String, identifier: String,
                                @ViewBuilder options: () -> Options) -> some View {
        Menu {
            options()
        } label: {
            HStack(spacing: AppSpacing.small) {
                Text(title)
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.primaryText)
                Spacer(minLength: AppSpacing.compact)
                Text(value)
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.secondaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .appFont(size: 11, weight: .semibold)
                    .foregroundStyle(InkPaper.tertiaryText)
            }
            .frame(minHeight: 48)
            .padding(.horizontal, AppSpacing.standard)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    func linkLabel(_ title: String) -> some View {
        HStack {
            Text(title)
                .appFont(size: 15)
                .foregroundStyle(InkPaper.primaryText)
            Spacer()
            Image(systemName: "chevron.right")
                .appFont(size: 13, weight: .semibold)
                .foregroundStyle(InkPaper.tertiaryText)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .padding(.horizontal, AppSpacing.standard)
        .contentShape(Rectangle())
    }

    func actionRow(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title)
                .appFont(size: 15, weight: .medium)
                .foregroundStyle(role == nil ? XiangseStyle.readerAccent : InkPaper.secondaryText)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, AppSpacing.standard)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func noteText(_ text: String, bottom: Bool = false) -> some View {
        Text(text)
            .appFont(size: 12)
            .foregroundStyle(InkPaper.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, AppSpacing.xSmall)
            .padding(.top, bottom ? 0 : AppSpacing.small)
            .padding(.bottom, bottom ? AppSpacing.small : 0)
    }
}
