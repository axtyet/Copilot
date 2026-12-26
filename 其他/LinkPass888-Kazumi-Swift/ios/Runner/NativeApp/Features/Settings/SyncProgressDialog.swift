import SwiftUI

struct SyncProgressDialog: View {
    var title = String(localized: "正在同步")
    var stage: String
    var value: Double?
    var failure: String?
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var percentText: String {
        guard let value else { return "" }
        return "\(Int((min(max(value, 0), 1) * 100).rounded()))%"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {}

            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.body.weight(.regular))
                    .foregroundStyle(Color.primary)

                Text(stage)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if value != nil {
                    HStack(spacing: 8) {
                        ProgressView(value: min(max(value ?? 0, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(KazumiPalette.accent(for: colorScheme))
                            .frame(height: 6)
                        Text(percentText)
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(Color.secondary)
                            .frame(minWidth: 36, alignment: .trailing)
                    }
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .frame(height: 6)
                }

                if failure != nil {
                    HStack {
                        Spacer(minLength: 0)
                        Button("关闭") { onClose() }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    }
                }
            }
            .padding(16)
            .frame(width: 280, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(KazumiPalette.groupedRow(for: colorScheme))
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isModal)
        }
    }
}
