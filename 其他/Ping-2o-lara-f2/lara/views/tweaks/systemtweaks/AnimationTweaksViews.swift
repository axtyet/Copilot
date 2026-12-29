//
//  AnimationTweaksViews.swift
//  lara
//
//  Entry point for the animation tweaking screen.
//

import SwiftUI

struct AnimationTweaksView: View {
    @ObservedObject var mgr: laramgr

    var body: some View {
        PreferenceTweaksView(
            mgr: mgr,
            catalog: AnimationTweaksCatalog.tweaks,
            domains: AnimationTweaksCatalog.domains,
            groupOrder: AnimationTweaksCatalog.groups,
            navigationTitle: "Animation Tweaks",
            intro: "Tune UIKit animation speed and system motion. Speed changes use UIAnimationDragCoefficient with the UIKit/UIPreferences feature flag and require a reboot.",
            respringOnApply: true,
            initiallyExpandedGroups: Set(AnimationTweaksCatalog.groups)
        )
    }
}
