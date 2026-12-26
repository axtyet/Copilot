import SwiftUI

struct MadeWithAirBuild: View {
    enum Style {
        case `default`
        case compact
    }

    private static let url = URL(string: "https://air.build/?utm_source=made-with-airbuild&utm_medium=ios-app")!

    private let style: Style
    @ScaledMetric(relativeTo: .footnote) private var stackedLogoSize = 24.0
    @ScaledMetric(relativeTo: .footnote) private var inlineLogoSize = 12.0

    init(_ style: Style = .default) {
        self.style = style
    }

    var body: some View {
        Link(destination: Self.url) {
            layout {
                Image("MadeWithAirBuild")
                    .resizable()
                    .scaledToFit()
                    .frame(width: logoSize, height: logoSize)
                    .accessibilityHidden(true)
                Text("Made with AirBuild", comment: "Credit at the bottom of Settings. Keep the name AirBuild as is.")
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var layout: AnyLayout {
        switch style {
        case .default: AnyLayout(VStackLayout(spacing: 6))
        case .compact: AnyLayout(HStackLayout(spacing: 5))
        }
    }

    private var logoSize: CGFloat {
        switch style {
        case .default: stackedLogoSize
        case .compact: inlineLogoSize
        }
    }
}

#Preview {
    List {
        Section("General") {
            Text("Notifications")
        }
        Section {
            MadeWithAirBuild()
        }
        Section {
            MadeWithAirBuild(.compact)
        }
    }
}
