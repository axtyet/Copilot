import SwiftUI

/// Unified search input field used across Search, Site Manager, Catalog, and Debuggers.
struct AppSearchBar: View {
    enum Style {
        /// Standard capsule search bar for primary page headers.
        case capsule
        /// Compact rounded-rectangle search field for inline panels and drawers.
        case compact
    }

    @Binding var text: String
    let placeholder: String
    var style: Style = .capsule
    var textFieldAccessibilityIdentifier: String? = nil
    var clearAccessibilityLabel: String = String(localized: "清除搜索内容")
    var clearAccessibilityIdentifier: String? = nil
    var submitLabel: SubmitLabel = .search
    var onSubmit: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil

    private var inset: CGFloat { style == .capsule ? AppSpacing.topBarHorizontal : AppSpacing.compact }

    private var fontSize: CGFloat {
        switch style {
        case .capsule: return 16
        case .compact: return 15
        }
    }

    private var iconSize: CGFloat {
        switch style {
        case .capsule: return 15
        case .compact: return 14
        }
    }

    var body: some View {
        HStack(spacing: AppSpacing.small) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(AppSkinLayout.active.searchBar.isInk
                    ? AnyShapeStyle(text.isEmpty ? InkPaper.inkSecondary : InkPaper.accent)
                    : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .appFont(size: fontSize)
                .padding(.vertical, AppSpacing.small)
                .foregroundStyle(.primary)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .submitLabel(submitLabel)
                .onSubmit {
                    onSubmit?()
                }
                .optionalAccessibilityIdentifier(textFieldAccessibilityIdentifier)

            if !text.isEmpty {
                Button {
                    if let onClear {
                        onClear()
                    } else {
                        text = ""
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: iconSize + 1))
                        .foregroundStyle(.secondary)
                        .appControlTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearAccessibilityLabel)
                .optionalAccessibilityIdentifier(clearAccessibilityIdentifier)
            }
        }
        .padding(.leading, inset)
        .padding(.trailing, text.isEmpty ? inset : 0)
        .frame(minHeight: AppControlMetrics.minimumTouchTarget)
        .background {
            let variant = AppSkinLayout.active.searchBar
            if variant.isDengxia {
                // 灯下画布叠有淡墨山水，使用纸面卡片底色与细描边与底图拉开层级。
                fieldBackground(fill: InkPaper.surface, stroke: InkPaper.outline, lineWidth: 0.6)
            } else if variant.isInk {
                fieldBackground(fill: InkPaper.fill)
            } else {
                fieldBackground(fill: AppPalette.searchFieldBackground, stroke: AppPalette.hairline, lineWidth: 0.5)
            }
        }
    }

    @ViewBuilder
    private func fieldBackground(fill: Color, stroke: Color? = nil, lineWidth: CGFloat = 0.5) -> some View {
        switch style {
        case .capsule:
            Capsule(style: .continuous)
                .fill(fill)
                .overlay {
                    if let stroke {
                        Capsule(style: .continuous).strokeBorder(stroke, lineWidth: lineWidth)
                    }
                }
        case .compact:
            RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                .fill(fill)
                .overlay {
                    if let stroke {
                        RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                            .strokeBorder(stroke, lineWidth: lineWidth)
                    }
                }
        }
    }
}
