import SwiftUI

enum KazumiGlassMetrics {
    static let barButtonSize: CGFloat = 44
    static let barButtonGap: CGFloat = 6
    static let barEdgeInset: CGFloat = 10
}

extension View {
    func kazumiGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(KazumiGlassShapeModifier(shape: Capsule(style: .continuous), tint: tint, interactive: interactive))
    }

    func kazumiGlassCard(cornerRadius: CGFloat = KazumiPalette.cardCornerRadius, tint: Color? = nil) -> some View {
        modifier(
            KazumiGlassShapeModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tint: tint,
                interactive: false
            )
        )
    }

    func kazumiGlassContainer(spacing: CGFloat = 16) -> some View {
        modifier(KazumiGlassContainerModifier(spacing: spacing))
    }
}

private struct KazumiGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        content.background { backdrop }
            .contentShape(shape)
            .modifier(KazumiNativeGlassEffect(shape: shape, tint: tint, interactive: interactive))
    }

    @ViewBuilder
    private var backdrop: some View {
        if #available(iOS 26.0, *) {
            rim
        } else {
            if let tint {
                shape.fill(tint.opacity(0.18))
            }
            shape.fill(.ultraThinMaterial)
            rim
        }
    }

    private var rim: some View {
        shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
    }
}

private struct KazumiNativeGlassEffect<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
            } else {
                content.glassEffect(.regular.interactive(interactive), in: shape)
            }
        } else {
            content
        }
    }
}

private struct KazumiGlassContainerModifier: ViewModifier {
    let spacing: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

struct KazumiGlassToast: View {
    var message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .kazumiGlassCard(cornerRadius: 14)
    }
}

struct KazumiGlassProgressBar: View {
    var progress: Double
    var tint: Color = .white

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.22))
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: max(0, proxy.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: 4)
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
        }
    }
}
