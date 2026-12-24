import SwiftUI

struct AppNoticeView: View {
    let notice: AppNotice

    init(notice: AppNotice) {
        self.notice = notice
    }

    init(kind: AppNoticeLevel, message: String) {
        self.notice = AppNotice(level: kind, message: message)
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.compact) {
            Image(systemName: notice.level.symbolName)
                .foregroundStyle(notice.level.tint)
                .accessibilityHidden(true)

            Text(notice.message)
                .font(AppTypography.notice)
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, AppSpacing.compact)
        .background(
            notice.level.tint.opacity(0.10),
            in: RoundedRectangle(cornerRadius: AppRadius.button, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.button, style: .continuous)
                .stroke(notice.level.tint.opacity(0.24), lineWidth: 0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(notice.level.accessibilityTitle)：\(notice.message)")
        .accessibilityIdentifier("app.notice.\(notice.level.rawValue)")
    }
}

private extension AppNoticeLevel {
    var tint: Color {
        switch self {
        case .success:
            return AppPalette.success
        case .info:
            return AppPalette.info
        case .warning:
            return AppPalette.warning
        case .error:
            return AppPalette.error
        }
    }

    var symbolName: String {
        switch self {
        case .success:
            return "checkmark.circle.fill"
        case .info:
            return "info.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .error:
            return "xmark.octagon.fill"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .success:
            return String(localized: "成功")
        case .info:
            return String(localized: "提示")
        case .warning:
            return String(localized: "注意")
        case .error:
            return String(localized: "错误")
        }
    }
}
