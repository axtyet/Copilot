import SwiftUI

struct ThemeColorSheet: View {
    @Binding var selection: KazumiThemeColor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private let columns = [GridItem(.adaptive(minimum: 74), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(KazumiThemeColor.all) { color in
                        Button {
                            selection = color
                        } label: {
                            VStack(spacing: 8) {
                                KazumiPaletteCard(color: color, selected: color == selection)
                                Text(color.title)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(color == selection ? [.isSelected] : [])
                    }
                }
                .padding(20)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
            .navigationTitle("配色方案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct KazumiPaletteCard: View {
    let color: KazumiThemeColor
    let selected: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            KazumiPalette.cardShape(
                cornerRadius: KazumiPalette.cardCornerRadius,
                scheme: colorScheme,
                bordered: false
            )
            .frame(width: 62, height: 62)

            VStack(spacing: 0) {
                KazumiThemeColor.swiftUIColor(color.darkPrimary)
                    .frame(height: 21)
                HStack(spacing: 0) {
                    KazumiPalette.accent(for: colorScheme, theme: color).opacity(0.14)
                    KazumiThemeColor.swiftUIColor(color.lightPrimary)
                }
                .frame(height: 21)
            }
            .frame(width: 42, height: 42)
            .clipShape(Circle())

            if selected {
                Circle()
                    .fill(KazumiPalette.accent(for: colorScheme, theme: color).opacity(0.14))
                    .frame(width: 25, height: 25)
                    .overlay {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(KazumiPalette.accent(for: colorScheme, theme: color))
                    }
            }
        }
        .frame(width: 70, height: 70)
    }
}

struct KazumiThemeColorSwatch: View {
    let color: KazumiThemeColor
    var size: CGFloat = 16

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Circle()
            .fill(KazumiPalette.accent(for: colorScheme, theme: color))
            .frame(width: size, height: size)
            .overlay {
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}
