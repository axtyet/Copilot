import SwiftUI

struct KazumiBannerState {
    var id: UUID = UUID()
    var title: String
    var detail: String? = nil
    var variant: KazumiBanner.Variant = .failure
    var mode: KazumiBanner.DismissMode = .automatic
}

struct KazumiBanner: View {
    enum DismissMode {
        case automatic
        case manual
    }

    enum Variant {
        case success
        case failure
        case info
    }

    var token: UUID = UUID()
    let title: String
    var detail: String? = nil
    var variant: Variant = .failure
    var mode: DismissMode = .automatic
    let onDismiss: () -> Void

    @State private var appeared = false
    @Environment(\.colorScheme) private var colorScheme

    private var resolvedIcon: String {
        switch variant {
        case .success: return "checkmark.circle.fill"
        case .failure, .info: return "exclamationmark.circle.fill"
        }
    }

    private var tint: Color {
        switch variant {
        case .success: return KazumiPalette.successText(for: colorScheme)
        case .failure, .info: return .red
        }
    }

    private var feedback: SensoryFeedback {
        switch variant {
        case .success: return .success
        case .failure, .info: return .error
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: resolvedIcon)
                .foregroundStyle(tint)
                .font(.title3)
                .symbolEffect(.bounce, value: appeared)

            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let detail, !detail.isEmpty {
                    Text(LocalizedStringKey(detail))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }

            Spacer(minLength: 8)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(.quaternary, in: Circle())
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(uiColor: .separator), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
        .sensoryFeedback(feedback, trigger: appeared)
        .task(id: token) {
            appeared = true
            let announcement = detail.map { "\(title)，\($0)" } ?? title
            AccessibilityNotification.Announcement(announcement).post()
            guard mode == .automatic else { return }
            do {
                try await Task.sleep(for: .seconds(3.5))
                withAnimation(.snappy) { onDismiss() }
            } catch {
            }
        }
    }
}
