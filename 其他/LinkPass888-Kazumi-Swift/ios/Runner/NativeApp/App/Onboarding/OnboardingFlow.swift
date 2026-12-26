import SwiftUI

struct OnboardingFlow: View {
    @Binding var isActive: Bool

    @State private var path: [Step] = []

    enum Step: Hashable {
        case network
        case rules
        case completion
    }

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeStep { path.append(.network) }
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .network:
                        NetworkStep { path.append(.rules) }
                    case .rules:
                        RuleSourceStep(
                            onSkip: { path.append(.completion) },
                            onContinue: { path.append(.completion) }
                        )
                    case .completion:
                        CompletionStep { isActive = false }
                    }
                }
        }
        .onAppear { isActive = true }
    }
}

struct OnboardingPrimaryButton: View {
    let title: LocalizedStringKey
    var isEnabled: Bool = true
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    KazumiPalette.accent(for: colorScheme),
                    in: Capsule(style: .continuous)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

struct OnboardingBottomBar<Content: View>: View {
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            content
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)
        }
        .background(KazumiPalette.groupedBackground(for: colorScheme))
    }
}

struct OnboardingPage<Content: View>: View {
    var centered: Bool = false
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(centered ? .center : .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }
}
