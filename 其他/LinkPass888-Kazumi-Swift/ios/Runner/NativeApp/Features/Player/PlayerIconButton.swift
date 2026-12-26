import SwiftUI

enum PlayerIconOptical: Equatable, Hashable {
    case standard
    case solid
    case round
    case detailed

    var shrinksOneStep: Bool {
        switch self {
        case .solid, .round: true
        case .standard, .detailed: false
        }
    }
}

struct PlayerIconModifier: ViewModifier {
    var pointSize: CGFloat = 18
    var weight: Font.Weight = .medium
    var optical: PlayerIconOptical = .standard
    var renderingMode: SymbolRenderingMode? = nil

    private var scale: CGFloat {
        switch optical {
        case .standard: 1
        case .solid, .round: 0.95
        case .detailed: 1
        }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let renderingMode {
            content
                .font(.system(size: pointSize, weight: weight))
                .imageScale(.medium)
                .symbolRenderingMode(renderingMode)
                .scaleEffect(scale)
        } else {
            content
                .font(.system(size: pointSize, weight: weight))
                .imageScale(.medium)
                .scaleEffect(scale)
        }
    }
}

extension View {
    func playerIcon(
        pointSize: CGFloat = 18,
        weight: Font.Weight = .medium,
        optical: PlayerIconOptical = .standard,
        renderingMode: SymbolRenderingMode? = nil
    ) -> some View {
        modifier(
            PlayerIconModifier(
                pointSize: pointSize,
                weight: weight,
                optical: optical,
                renderingMode: renderingMode
            )
        )
    }
}

struct PlayerIconButton<Content: View>: View {
    private let hitSize: CGFloat
    private let content: Content
    private let action: (() -> Void)?

    init(
        hitSize: CGFloat = 40,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.hitSize = hitSize
        self.action = action
        self.content = content()
    }

    init(
        hitSize: CGFloat = 40,
        @ViewBuilder content: () -> Content
    ) {
        self.hitSize = hitSize
        self.action = nil
        self.content = content()
    }

    var body: some View {
        Group {
            if let action {
                Button(action: action) { content }
                    .buttonStyle(PlayerPressStyle())
            } else {
                content
            }
        }
        .frame(width: hitSize, height: hitSize)
        .contentShape(Rectangle())
    }
}
