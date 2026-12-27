import SwiftUI

/// 书源管理页原生导航栏标题：显示标题与当前筛选范围内的计数。
struct SiteManagerNavigationTitle: View {
    static let backButtonAccessibilityIdentifier = "source.manager.back.button"

    let totalCount: Int
    let enabledCount: Int

    var body: some View {
        VStack(spacing: 1) {
            Text("书源管理")
                .font(AppTypography.topBarTitle)
                .foregroundStyle(InkPaper.primaryStyle)
            Text("共 \(totalCount) 个 · 已启用 \(enabledCount)")
                .appFont(size: 11)
                .foregroundStyle(InkPaper.tertiaryStyle)
                .monospacedDigit()
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("书源管理 (\(totalCount))")
        .accessibilityValue("已启用 \(enabledCount)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// 书源管理页原生导航栏导入按钮（保留锚定浮层 popover）。
struct SiteManagerImportToolbarButton: View {
    /// 「导入书源」浮层是否展开：锚定在导入按钮下方弹出，不再用居中的 confirmationDialog。
    @Binding var isImportPresented: Bool
    let onScanQRCode: () -> Void
    let onClipboardImport: () -> Void
    let onURLImport: () -> Void
    let onLocalFileImport: () -> Void

    var body: some View {
        Button {
            isImportPresented = true
        } label: {
            Image(systemName: "square.and.arrow.down")
        }
        .accessibilityLabel("导入书源")
        .accessibilityIdentifier("source.import.button")
        .popover(
            isPresented: $isImportPresented,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            ImportSourcesPopover(
                onScanQRCode: onScanQRCode,
                onClipboardImport: onClipboardImport,
                onURLImport: onURLImport,
                onLocalFileImport: onLocalFileImport
            )
            .modifier(ImportPopoverPresentationAdaptation())
        }
    }
}

/// 「导入书源」浮层内容：紧贴顶栏导入按钮弹出，iPhone 上也保持 popover（不变成底部 sheet）。
private struct ImportSourcesPopover: View {
    let onScanQRCode: () -> Void
    let onClipboardImport: () -> Void
    let onURLImport: () -> Void
    let onLocalFileImport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("导入书源")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(InkPaper.ink)
            Text("支持香色 (.xbs) 与阅读 (.json) 书源直链、一键导入链接、二维码扫描或本地文件导入。")
                .font(.system(size: 13))
                .foregroundStyle(InkPaper.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                actionButton("扫码导入书源", action: onScanQRCode)
                actionButton("从剪贴板一键导入", action: onClipboardImport)
                actionButton("从 URL 导入", action: onURLImport)
                actionButton("从本地文件选择", action: onLocalFileImport)
            }
        }
        .padding(18)
        .frame(width: 300)
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(InkPaper.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule(style: .continuous).fill(InkPaper.fill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// iPhone 紧凑宽度下也让导入菜单保持 popover 形态（iOS 16.4+）。
private struct ImportPopoverPresentationAdaptation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationCompactAdaptation(.popover)
        } else {
            content
        }
    }
}
