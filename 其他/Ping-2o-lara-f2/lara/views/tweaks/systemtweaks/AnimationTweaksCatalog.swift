//
//  AnimationTweaksCatalog.swift
//  lara
//
//  UI animation speed, motion, and animation-related SpringBoard switches.
//  UIAnimationDragCoefficient / UIKit UIPreferences details are based on the
//  community TrollStore/Tapsmith notes for iOS 18–27.
//

import Foundation

enum AnimationTweaksCatalog {
    static let groups: [String] = [
        "Speed",
        "Motion",
        "System Animations",
    ]

    static let tweaks: [PreferenceTweak] = [
        // MARK: Speed
        PreferenceTweak(
            group: "Speed",
            key: "UIAnimationDragCoefficient",
            domain: .uiKit,
            title: "UI animation speed",
            detail: "Controls UIKit's UIAnimationDragCoefficient. Lower values make animations faster; 1.00 is stock. Good fast values are 0.58 or 0.68.",
            companionWrites: [
                PreferenceCompanionWrite(
                    domain: .featureFlagsUIKit,
                    key: "UIPreferences",
                    value: ["Enabled": true]
                ),
            ],
            slider: PreferenceSliderSpec(
                minValue: 0.10,
                maxValue: 1.50,
                step: 0.01,
                defaultValue: 0.58,
                unit: ""
            ),
            note: "Enables UIKit/UIPreferences automatically. Reboot required."
        ),

        // MARK: Motion
        PreferenceTweak(
            group: "Motion",
            key: "ReduceMotionEnabled",
            domain: .accessibility,
            title: "Reduce Motion",
            detail: "Uses simpler motion effects and cross-fades for system animations."
        ),

        // MARK: System Animations
        PreferenceTweak(
            group: "System Animations",
            key: "SBDisableIconFlyInAnimation",
            mirrors: [.springboard],
            title: "Skip unlock icon fly-in animation",
            detail: "Skips the animation of Home Screen icons flying in after unlocking or closing an app."
        ),
        PreferenceTweak(
            group: "System Animations",
            key: "SBDisableSnapshots",
            mirrors: [.springboard],
            title: "Disable App Switcher snapshots",
            detail: "Stops SpringBoard from capturing app preview snapshots when you leave an app."
        ),
        PreferenceTweak(
            group: "System Animations",
            key: "SBDisableParallax",
            mirrors: [.springboard],
            title: "Disable wallpaper & icon parallax",
            detail: "Turns off the tilt parallax motion effect on the Home Screen and wallpaper."
        ),
        PreferenceTweak(
            group: "System Animations",
            key: "SBDisableParallaxOnPageControl",
            mirrors: [.springboard],
            title: "Disable parallax on page dots",
            detail: "Turns off the parallax effect on the Home Screen page indicator."
        ),
        PreferenceTweak(
            group: "System Animations",
            key: "SBDisableClockIconSecondsHand",
            title: "Freeze the Clock icon second hand",
            detail: "Stops the live second hand animation on the Home Screen Clock app icon."
        ),
    ]

    static let domains: Set<PrefDomain> = Set(
        tweaks.flatMap { $0.domains + $0.companionWrites.map { $0.domain } }
    )
}
