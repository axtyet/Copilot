import SwiftUI
import UIKit

private enum AppIconChoice: String, CaseIterable, Identifiable {
    case standard = "AppIcon"
    case solarGold = "AppIcon-SolarGold"
    case rubyFlare = "AppIcon-RubyFlare"
    case nightOrbit = "AppIcon-NightOrbit"
    case jadeCurrent = "AppIcon-JadeCurrent"
    case frostAlloy = "AppIcon-FrostAlloy"

    var id: String { rawValue }
    var previewName: String { "\(rawValue)-Preview" }
    var alternateName: String? { self == .standard ? nil : rawValue }

    var title: String {
        switch self {
        case .standard: return String(localized: "默认图标")
        case .solarGold: return String(localized: "曜金")
        case .rubyFlare: return String(localized: "绯焰")
        case .nightOrbit: return String(localized: "极夜星环")
        case .jadeCurrent: return String(localized: "青玉流光")
        case .frostAlloy: return String(localized: "霜银")
        }
    }
}

@MainActor
private final class AppIconSwitcher: ObservableObject {
    static let shared = AppIconSwitcher()

    @Published private(set) var alternateName = UIApplication.shared.alternateIconName
    @Published private(set) var isSwitching = false

    var isSupported: Bool { UIApplication.shared.supportsAlternateIcons }

    private init() {}

    func refresh() {
        alternateName = UIApplication.shared.alternateIconName
    }

    func select(_ choice: AppIconChoice, gate: PremiumGate) async throws {
        guard isSupported, !isSwitching, UIApplication.shared.alternateIconName != choice.alternateName else { return }
        isSwitching = true
        defer {
            refresh()
            isSwitching = false
        }
        if choice.alternateName != nil { try await gate.requireResolved(.alternateAppIcons) }
        try Task.checkCancellation()
        try await UIApplication.shared.setAlternateIconName(choice.alternateName)
    }
}

@MainActor
struct AppIconSettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var switcher = AppIconSwitcher.shared
    @ObservedObject private var entitlements: EntitlementStore
    @State private var selectionTask: Task<Void, Never>?
    @State private var paywallFeature: PremiumFeature?
    @State private var blockedChoice: AppIconChoice?
    @State private var errorMessage: String?

    private let gate: PremiumGate
    private let columns = [GridItem(.adaptive(minimum: 92, maximum: 144), spacing: 16, alignment: .top)]

    init(gate: PremiumGate) {
        self.gate = gate
        _entitlements = ObservedObject(wrappedValue: gate.entitlements)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if !switcher.isSupported {
                    Text("此设备暂不支持更换应用图标。")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(AppIconChoice.allCases) { choice in
                        choiceButton(choice)
                    }
                }
                if switcher.isSwitching {
                    ProgressView("正在更换图标…")
                }
            }
            .padding(20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(InkPaper.groupedCanvas.ignoresSafeArea())
        .navigationTitle("应用图标")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { switcher.refresh() }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .active { switcher.refresh() }
        }
        .onDisappear { selectionTask?.cancel() }
        .premiumPaywallSheet(feature: $paywallFeature) { _ in
            guard let choice = blockedChoice else { return }
            blockedChoice = nil
            choose(choice)
        }
        .alert("无法更换应用图标", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func choiceButton(_ choice: AppIconChoice) -> some View {
        let selected = switcher.alternateName == choice.alternateName
        let locked = choice.alternateName != nil && gate.isEnforced && !entitlements.isUnlocked(.alternateAppIcons)
        return Button {
            choose(choice)
        } label: {
            VStack(spacing: 8) {
                Image(choice.previewName)
                    .resizable()
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 21))
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, XiangseStyle.accent)
                                .font(.system(size: 24))
                                .padding(4)
                        } else if locked {
                            Image(systemName: "lock.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(6)
                                .appGlass(in: Circle())
                                .padding(4)
                        }
                    }
                    .accessibilityHidden(true)

                Text(choice.title)
                    .appFont(size: 14, weight: .medium)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!switcher.isSupported || switcher.isSwitching)
        .accessibilityIdentifier("settings.appIcons.\(choice.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(locked ? String(localized: "需要 Pro") : "")
    }

    private func choose(_ choice: AppIconChoice) {
        guard selectionTask == nil else { return }
        selectionTask = Task {
            defer { selectionTask = nil }
            do {
                try await switcher.select(choice, gate: gate)
            } catch is CancellationError {
                return
            } catch let error as PremiumRequiredError {
                blockedChoice = choice
                paywallFeature = error.feature
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
