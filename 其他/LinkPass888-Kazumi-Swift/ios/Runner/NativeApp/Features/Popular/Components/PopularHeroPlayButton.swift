import SwiftUI

struct PopularHeroPlayButton: View {
    let poster: PopularPoster
    var expanded = false

    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let title: LocalizedStringKey = "开始观看"
        Self.styledButton(title: title, expanded: expanded, colorScheme: colorScheme, action: play)
            .accessibilityLabel(Text(title))
            .accessibilityValue(poster.displayName.isEmpty ? Text("未知番剧") : Text(verbatim: poster.displayName))
            .disabled(router == nil || poster.id <= 0)
    }

    static func styledButton(
        title: LocalizedStringKey,
        expanded: Bool,
        colorScheme: ColorScheme,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .frame(maxWidth: expanded ? .infinity : nil, minHeight: 40)
                .background(Capsule().fill(KazumiPalette.accent(for: colorScheme)))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func play() {
        guard let router, poster.id > 0,
              router.selectedDestination == .popular,
              router.popularPath.isEmpty,
              router.pendingExternalLink == nil else { return }
        router.push(.bangumiSources(bangumiID: poster.id))
    }
}
