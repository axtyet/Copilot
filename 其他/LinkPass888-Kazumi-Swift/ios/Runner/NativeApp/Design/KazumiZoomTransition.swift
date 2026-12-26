import SwiftUI

struct KazumiZoomSourceModifier: ViewModifier {
    let id: Int
    let namespace: Namespace.ID?
    let cornerRadius: CGFloat?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion, namespace != nil {
            content
        } else if let namespace {
            if let cornerRadius {
                content.matchedTransitionSource(id: id, in: namespace) { source in
                    source
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else {
                content.matchedTransitionSource(id: id, in: namespace)
            }
        } else {
            content
        }
    }
}

struct KazumiZoomDestinationModifier: ViewModifier {
    let id: Int
    let namespace: Namespace.ID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else if let namespace {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

extension View {
    func kazumiZoomSource(
        id: Int,
        namespace: Namespace.ID?,
        cornerRadius: CGFloat? = nil
    ) -> some View {
        modifier(KazumiZoomSourceModifier(id: id, namespace: namespace, cornerRadius: cornerRadius))
    }

    func kazumiZoomDestination(id: Int, namespace: Namespace.ID?) -> some View {
        modifier(KazumiZoomDestinationModifier(id: id, namespace: namespace))
    }
}
