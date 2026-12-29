//
//  SystemTweaksCatalog.swift
//  lara
//
//  Curated SpringBoard and system preference switches. Keys are sourced from
//  leminlimez/Nugget and the Samae/Facet catalogs (GPL-3.0); this catalog is
//  written for lara and only enables keys that do not need internal-build flags.
//

import Foundation

enum SystemTweaksCatalog {
    static let groups: [String] = [
        "Home Screen",
        "Lock Screen",
        "Power",
        "Status Bar",
        "Notifications",
        "Display",
        "Safari",
        "Clipboard",
        "Accessibility",
        "Gestures",
        "AirDrop",
        "Writing Direction",
        "Date & Time",
        "Spotlight",
        "Developer",
        "Feature Flags",
        "Experimental",
    ]

    static let tweaks: [PreferenceTweak] = [
        // MARK: Home Screen
        PreferenceTweak(
            group: "Home Screen",
            key: "SBSuppressAppShortcutTruncation",
            mirrors: [.springboard],
            title: "Don’t truncate Quick Action titles",
            detail: "Shows full multi-word titles in the Home Screen Quick Actions menu."
        ),
        PreferenceTweak(
            group: "Home Screen",
            key: "SBForceAllAppsToSupportLimitedResizing",
            mirrors: [.springboard],
            title: "Allow window resizing for all apps",
            detail: "Lets every app use the new limited window sizes, even apps that do not opt in.",
            minOSMajor: 26,
            note: "New in iOS 26; availability depends on the device and build."
        ),
        PreferenceTweak(
            group: "Home Screen",
            key: "SBUseFlatIconsEverywhere",
            mirrors: [.springboard],
            title: "Use flat (non-glass) icons everywhere",
            detail: "Forces flat icon rendering instead of the Liquid Glass icon treatment.",
            note: "May depend on the iOS build."
        ),

        PreferenceTweak(
            group: "Lock Screen",
            key: "SBNeverBreadcrumb",
            mirrors: [.springboard],
            title: "Hide the back-to-app breadcrumb",
            detail: "Removes the top-left “back to …” chip after following a link into another app."
        ),
        PreferenceTweak(
            group: "Lock Screen",
            key: "SBDontLockAfterCrash",
            mirrors: [.springboard],
            title: "Don’t lock after a crash",
            detail: "Keeps the device unlocked after a SpringBoard crash instead of returning to the Lock Screen."
        ),
        PreferenceTweak(
            group: "Lock Screen",
            key: "SBHideNotifications",
            mirrors: [.springboard],
            title: "Hide Lock Screen notifications",
            detail: "Hides notification cards on the Lock Screen while keeping them in Notification Center."
        ),
        PreferenceTweak(
            group: "Lock Screen",
            key: "SBShowSupervisionTextOnLockScreen",
            mirrors: [.springboard],
            title: "Show supervision text on Lock Screen",
            detail: "Shows the device-supervision line on the Lock Screen."
        ),
        PreferenceTweak(
            group: "Lock Screen",
            key: "SBShowLegalTextOnLockScreen",
            mirrors: [.springboard],
            title: "Show legal text on Lock Screen",
            detail: "Shows the regulatory/legal text line on the Lock Screen."
        ),

        // MARK: Power
        PreferenceTweak(
            group: "Power",
            key: "SBDisableAutoDim",
            mirrors: [.springboard],
            title: "Disable auto-dim",
            detail: "Stops the screen from automatically dimming before it locks."
        ),
        PreferenceTweak(
            group: "Power",
            key: "SBDontDimOrLockOnAC",
            mirrors: [.springboard],
            title: "Stay awake while charging",
            detail: "Prevents the screen from auto-dimming and locking while connected to power."
        ),
        PreferenceTweak(
            group: "Power",
            key: "SBHideACPower",
            mirrors: [.springboard],
            title: "Hide the charging banner",
            detail: "Hides the on-screen charging notice. Charging itself is unchanged."
        ),
        PreferenceTweak(
            group: "Power",
            key: "SBHideLowPowerAlerts",
            mirrors: [.springboard],
            title: "Hide low-power alerts",
            detail: "Hides low-battery prompts. It does not enable Low Power Mode."
        ),

        // MARK: Status Bar
        PreferenceTweak(
            group: "Status Bar",
            key: "UIStatusBarShowBuildVersion",
            title: "Show build number in the status bar",
            detail: "Replaces the status-bar clock area with the installed iOS build number."
        ),
        PreferenceTweak(
            group: "Status Bar",
            key: "SBShowRSSI",
            mirrors: [.springboard],
            title: "Show numeric signal strength (dBm)",
            detail: "Replaces the cellular signal bars with the numeric RSSI reading."
        ),
        PreferenceTweak(
            group: "Status Bar",
            key: "SBStatusBarSingleTapOpensControlCenter",
            mirrors: [.springboard],
            title: "Single-tap status bar opens Control Center",
            detail: "Opens Control Center with a single tap on the status bar instead of a swipe."
        ),
        PreferenceTweak(
            group: "Status Bar",
            key: "SBSuppressScreenSharingStatusBarOverridePreferenceKey",
            mirrors: [.springboard],
            title: "Hide screen-sharing status bar override",
            detail: "Stops the status bar from showing the screen-sharing/recording override on this device."
        ),

        // MARK: Notifications
        PreferenceTweak(
            group: "Notifications",
            key: "SBSuppressNoSimAlert",
            mirrors: [.springboard],
            title: "Suppress “No SIM Card Installed” alert",
            detail: "Hides the repeated “No SIM Card Installed” popup on SIM-free devices."
        ),
        PreferenceTweak(
            group: "Notifications",
            key: "SBAllowNotificationsDuringScreenSharing",
            mirrors: [.springboard],
            title: "Allow notifications while screen sharing",
            detail: "Keeps showing notification banners while the screen is shared or recorded."
        ),
        PreferenceTweak(
            group: "Notifications",
            key: "SBSupressAlertsForKeynote",
            mirrors: [.springboard],
            title: "Suppress alerts during Keynote",
            detail: "Hides system alerts while a Keynote presentation is running."
        ),

        // MARK: Display
        PreferenceTweak(
            group: "Display",
            key: "CAEnableExternalHighRefreshRateAndVRR",
            domain: .coreAnimation,
            title: "External display high refresh rate & VRR",
            detail: "Unlocks high refresh rate and Variable Refresh Rate on external USB-C displays."
        ),
        PreferenceTweak(
            group: "Display",
            key: "SBLandscapeOverrideEnabled",
            mirrors: [.springboard],
            title: "Force landscape override",
            detail: "Allows landscape orientation on apps and screens that normally stay portrait."
        ),
        PreferenceTweak(
            group: "Display",
            key: "SBEnableVideoRotation",
            mirrors: [.springboard],
            title: "Enable video rotation",
            detail: "Allows the screen to rotate during video playback."
        ),

        // MARK: Safari
        PreferenceTweak(
            group: "Safari",
            key: "DebugUnlimitedTabsEnabled",
            domain: .safari,
            title: "Unlimited Safari tabs",
            detail: "Removes Safari’s 500-tab limit."
        ),
        PreferenceTweak(
            group: "Safari",
            key: "WBSAutoDarkModeEnabled",
            domain: .safari,
            title: "Automatic dark mode for web pages",
            detail: "Enables Safari’s built-in automatic dark appearance for light websites.",
            minOSMajor: 27
        ),

        // MARK: Clipboard
        PreferenceTweak(
            group: "Clipboard",
            key: "UseContinuity",
            domain: .pasteboard,
            title: "Disable Universal Clipboard only",
            detail: "Stops cross-device clipboard sync while keeping Handoff enabled.",
            onValue: false
        ),
        PreferenceTweak(
            group: "Clipboard",
            key: "AnnounceAllPastes",
            domain: .pasteboard,
            title: "Announce all silent pastes",
            detail: "Shows the paste banner even when an app reads the clipboard without asking."
        ),
        PreferenceTweak(
            group: "Clipboard",
            key: "PlaySoundOnPaste",
            domain: .pasteboard,
            title: "Play sound on paste",
            detail: "Plays a system alert sound whenever an app reads or pastes from the clipboard."
        ),

        // MARK: Accessibility
        PreferenceTweak(
            group: "Accessibility",
            key: "AXSBackTapConfirmationBannerEnabled",
            domain: .accessibility,
            title: "Hide Back Tap confirmation banner",
            detail: "Suppresses the notification banner shown when Back Tap is triggered.",
            onValue: false
        ),
        PreferenceTweak(
            group: "Accessibility",
            key: "AXSHapticMusicEnhancedPercussion",
            domain: .accessibility,
            title: "Music Haptics: enhanced percussion",
            detail: "Boosts drum and percussion tactile feedback in Music Haptics."
        ),
        PreferenceTweak(
            group: "Accessibility",
            key: "AXSHapticMusicEnhancedVocals",
            domain: .accessibility,
            title: "Music Haptics: enhanced vocals",
            detail: "Boosts vocal tactile feedback in Music Haptics."
        ),
        PreferenceTweak(
            group: "Accessibility",
            key: "AXSAssistiveTouchBubbleModeEnabled",
            domain: .accessibility,
            title: "AssistiveTouch bubble mode",
            detail: "Enables the floating bubble interaction style for AssistiveTouch."
        ),

        // MARK: Gestures
        PreferenceTweak(
            group: "Gestures",
            key: "EnableWakeGestureHaptic",
            domain: .coreMotion,
            title: "Haptic tap on Raise to Wake",
            detail: "Plays a subtle haptic tap whenever Raise to Wake turns on the screen."
        ),
        PreferenceTweak(
            group: "Gestures",
            key: "SBHorizontalReachabilityEnabledIfSupported",
            mirrors: [.springboard],
            title: "Horizontal Reachability",
            detail: "Enables horizontal Reachability on devices that support it."
        ),
        PreferenceTweak(
            group: "Gestures",
            key: "SBUseSystemGestures",
            mirrors: [.springboard],
            title: "Enable system gestures",
            detail: "Enables the system edge and multitasking gestures."
        ),

        // MARK: AirDrop
        PreferenceTweak(
            group: "AirDrop",
            key: "OverrideTimeLimitEveryoneMode",
            domain: .sharingd,
            title: "Keep AirDrop on “Everyone”",
            detail: "Overrides the 10-minute limit so AirDrop stays on “Everyone” instead of reverting to Contacts Only."
        ),

        // MARK: Writing Direction
        PreferenceTweak(
            group: "Writing Direction",
            key: "NSForceRightToLeftWritingDirection",
            title: "Force right-to-left layout",
            detail: "Forces the whole system UI into right-to-left writing direction.",
            exclusiveKey: "NSForceLeftToRightWritingDirection"
        ),
        PreferenceTweak(
            group: "Writing Direction",
            key: "NSForceLeftToRightWritingDirection",
            title: "Force left-to-right layout",
            detail: "Forces the whole system UI into left-to-right writing direction.",
            exclusiveKey: "NSForceRightToLeftWritingDirection"
        ),

        // MARK: Date & Time
        PreferenceTweak(
            group: "Date & Time",
            key: "AppleICUTimeFormatStrings",
            title: "Show seconds in system time (HH:mm:ss)",
            detail: "Sets AppleICUTimeFormatStrings so system time displays seconds. Respring after applying.",
            onValue: ["1": "HH:mm:ss", "2": "HH:mm:ss"]
        ),

        // MARK: Spotlight
        PreferenceTweak(
            group: "Spotlight",
            key: "SBSearchDisabledShortcuts",
            mirrors: [.springboard],
            title: "Disable Spotlight shortcuts",
            detail: "Turns off suggested app shortcuts in Spotlight search.",
            onValue: true
        ),
        PreferenceTweak(
            group: "Spotlight",
            key: "SBSearchDisabledDomains",
            mirrors: [.springboard],
            title: "Disable Spotlight search domains",
            detail: "Excludes extra result categories from Spotlight search.",
            onValue: true
        ),

        // MARK: Developer
        PreferenceTweak(
            group: "Developer",
            key: "showInternalWidgets",
            domain: .chronod,
            title: "Show internal widgets",
            detail: "Enables internal and debug widgets in the Widget Gallery."
        ),
        PreferenceTweak(
            group: "Developer",
            key: "MetalForceHudEnabled",
            title: "Metal performance HUD",
            detail: "Forces the Metal performance overlay in apps that render with Metal."
        ),
        PreferenceTweak(
            group: "Developer",
            key: "AccessoryDeveloperEnabled",
            title: "Accessory developer mode",
            detail: "Enables the accessory developer options."
        ),
        PreferenceTweak(
            group: "Developer",
            key: "SBShowInternalApps",
            mirrors: [.springboard],
            title: "Show internal apps",
            detail: "Reveals internal/hidden Apple system apps on the Home Screen."
        ),
        PreferenceTweak(
            group: "Developer",
            key: "SBDisableAutomaticMallocStackLogging",
            mirrors: [.springboard],
            title: "Disable malloc stack logging",
            detail: "Stops SpringBoard from automatically recording memory allocation stacks.",
            onValue: true
        ),
        PreferenceTweak(
            group: "Developer",
            key: "SBEnableDynamicJetsamLimits",
            mirrors: [.springboard],
            title: "Dynamic Jetsam memory limits",
            detail: "Lets SpringBoard vary per-app memory limits dynamically.",
            onValue: true
        ),

        // MARK: Feature Flags
        PreferenceTweak(
            group: "Feature Flags",
            key: "CornerPocket",
            domain: .featureFlagsSpringBoard,
            title: "CornerPocket",
            detail: "Enables the iOS 27 SpringBoard CornerPocket feature. It also requires the new Spotlight UI.",
            onValue: ["Enabled": true],
            note: "Feature flags are cached at boot — reboot to apply. Works on 27.0–27.4 beta 1; built in 27.0 beta 2 & 3."
        ),

        // MARK: Experimental
        PreferenceTweak(
            group: "Experimental",
            key: "SBSuppressDynamicIslandCompletely",
            mirrors: [.springboard],
            title: "Hide the Dynamic Island UI",
            detail: "Suppresses the software Dynamic Island while using the device. The physical cutout stays.",
            note: "May be gated to internal builds."
        ),
        PreferenceTweak(
            group: "Experimental",
            key: "SBAlwaysShowSystemApertureInSnapshots",
            mirrors: [.springboard],
            title: "Show Dynamic Island in screenshots",
            detail: "Keeps the Dynamic Island visible in screenshots even when no Live Activity is running.",
            note: "May be gated to internal builds."
        ),
        PreferenceTweak(
            group: "Experimental",
            key: "SBHomeScreenShowsSearchButton",
            mirrors: [.springboard],
            title: "Show Home Screen search button",
            detail: "Shows the Search button above the Dock on the Home Screen."
        ),
        PreferenceTweak(
            group: "Experimental",
            key: "SBHardwareButtonHintDropletsEnabled",
            mirrors: [.springboard],
            title: "Hardware button hint droplets",
            detail: "Shows the hint droplets near hardware buttons such as the Action button."
        ),
        PreferenceTweak(
            group: "Experimental",
            key: "SBHardwareButtonHintDropletsAlwaysVisibleInSnapshots",
            mirrors: [.springboard],
            title: "Keep button hints in screenshots",
            detail: "Keeps the hardware-button hint droplets visible in screenshots."
        ),
        PreferenceTweak(
            group: "Experimental",
            key: "SBForceButterfly",
            mirrors: [.springboard],
            title: "Force Butterfly",
            detail: "Forces the internal “Butterfly” layout mode.",
            note: "Experimental; may do nothing on some builds."
        ),
    ]

    static let domains: Set<PrefDomain> = Set(tweaks.flatMap { $0.domains })
}
