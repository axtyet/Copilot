//
//  PremiumPaywallSheet.swift
//  mtsk
//
//  加锁处统一的付费页弹窗：`feature` 非 nil 时弹出，高亮被拦下的功能。
//

import SwiftUI

extension PremiumFeature: Identifiable {
    var id: String { rawValue }
}

struct PremiumFeatureBadge: View {
    var body: some View {
        Text("Pro")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(XiangseStyle.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(XiangseStyle.accent.opacity(0.12), in: Capsule())
    }
}

/// 仅在指定 Pro 功能当前受限（开启内购校验且未解锁）时显示 `Pro` 徽章，随权益变化自动显隐。
struct PremiumLockedBadge: View {
    let feature: PremiumFeature
    var isRequired: Bool = true
    var gate: PremiumGate? = nil

    init(_ feature: PremiumFeature, isRequired: Bool = true, gate: PremiumGate? = nil) {
        self.feature = feature
        self.isRequired = isRequired
        self.gate = gate
    }

    @ViewBuilder
    var body: some View {
        if isRequired, let activeGate = gate ?? PremiumGate.current, activeGate.isEnforced {
            ObservedBadge(entitlements: activeGate.entitlements, feature: feature)
        }
    }

    private struct ObservedBadge: View {
        @ObservedObject var entitlements: EntitlementStore
        let feature: PremiumFeature

        @ViewBuilder
        var body: some View {
            if !entitlements.isUnlocked(feature) {
                PremiumFeatureBadge()
            }
        }
    }
}

private struct PremiumPaywallSheetModifier: ViewModifier {
    @Binding var feature: PremiumFeature?
    let onUnlocked: ((PremiumFeature) -> Void)?
    /// 弹窗期间被拦的功能已经解锁（购买、恢复或兑换成功）。
    @State private var unlockedFeature: PremiumFeature?

    func body(content: Content) -> some View {
        content.sheet(item: $feature, onDismiss: {
            // 关掉付费页时已解锁：接着完成刚才被拦下的操作，不用用户再点一次。
            guard let unlocked = unlockedFeature else { return }
            unlockedFeature = nil
            onUnlocked?(unlocked)
        }) { feature in
            if let gate = PremiumGate.current {
                NavigationView {
                    PremiumPaywallView(store: gate.entitlements, highlightedFeature: feature)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { self.feature = nil }
                                    .accessibilityIdentifier("premium.sheet.close")
                            }
                        }
                }
                .navigationViewStyle(.stack)
                // @Published 在赋值前发出新值：用发出的值判断，别回头问 gate（那时还是旧值）。
                .onReceive(gate.entitlements.$entitlements) { granted in
                    if granted.contains(feature.requiredEntitlement) { unlockedFeature = feature }
                }
                // 购买成功的提示点掉后自动收起付费页（没有提示时立即收起）。
                .onReceive(gate.entitlements.$message) { message in
                    guard onUnlocked != nil, unlockedFeature == feature, message == nil else { return }
                    self.feature = nil
                }
            }
        }
    }
}

extension View {
    /// `onUnlocked`：付费页里解锁了被拦的功能后，收起付费页并回调，调用处据此重做刚才的操作。
    func premiumPaywallSheet(feature: Binding<PremiumFeature?>,
                             onUnlocked: ((PremiumFeature) -> Void)? = nil) -> some View {
        modifier(PremiumPaywallSheetModifier(feature: feature, onUnlocked: onUnlocked))
    }
}

extension Error {
    /// 被付费拦下时返回对应功能，界面据此弹付费页而不是普通错误提示。
    var premiumRequiredFeature: PremiumFeature? {
        (self as? PremiumRequiredError)?.feature
    }
}
