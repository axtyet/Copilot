//
//  CameraTweaksCatalog.swift
//  lara
//
//  Hidden Camera preference switches. Keys are sourced from leminlimez/Nugget
//  and the Facet/Samae catalogs (GPL-3.0).
//

import Foundation

enum CameraTweaksCatalog {
    static let groups: [String] = [
        "Viewfinder",
        "Capture",
        "Video",
        "Advanced",
    ]

    static let tweaks: [PreferenceTweak] = [
        // MARK: Viewfinder
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceEnableHistogram",
            domain: .camera,
            title: "Live histogram",
            detail: "Shows a real-time luminance and color histogram in the Camera viewfinder.",
            companionKeys: ["CAMFeatureDevelopmentEnableHistogram"]
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceEnableZoomPIP",
            domain: .camera,
            title: "Telephoto zoom PIP",
            detail: "Shows a corner framing preview window when zoomed in."
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceEnableCaptureIndicators",
            domain: .camera,
            title: "Viewfinder pro indicators",
            detail: "Enables top-bar capture indicators in the Camera viewfinder.",
            companionKeys: ["CAMFeatureDevelopmentCaptureIndicatorsSupported"]
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceAlwaysShowExposureDurationIndicator",
            domain: .camera,
            title: "Always show shutter speed",
            detail: "Keeps the live exposure duration visible in the viewfinder."
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceAlwaysShowWhiteBalanceIndicator",
            domain: .camera,
            title: "Always show white balance",
            detail: "Keeps the live white balance value visible in the viewfinder."
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceAlwaysShowLensApertureIndicator",
            domain: .camera,
            title: "Always show lens aperture",
            detail: "Keeps the live physical aperture readout visible in the viewfinder."
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceAlwaysShowLensPositionIndicator",
            domain: .camera,
            title: "Always show focus distance",
            detail: "Keeps the live manual focus position indicator visible in the viewfinder."
        ),
        PreferenceTweak(
            group: "Viewfinder",
            key: "CAMUserPreferenceSolCamShowOrientationOverlay",
            domain: .camera,
            title: "Orientation guide overlay",
            detail: "Shows the Camera orientation overlay guide."
        ),

        // MARK: Capture
        PreferenceTweak(
            group: "Capture",
            key: "CAMUserPreferenceDisableBurstFromTimer",
            domain: .camera,
            title: "Single shot on self-timer",
            detail: "Takes one photo instead of a 10-photo burst when using the self-timer."
        ),
        PreferenceTweak(
            group: "Capture",
            key: "CAMUserPreferencePreserveAllSettings",
            domain: .camera,
            title: "Preserve all Camera settings",
            detail: "Remembers Camera modes, controls and parameters across launches."
        ),
        PreferenceTweak(
            group: "Capture",
            key: "CAMUserPreferenceStarburstMitigation",
            domain: .camera,
            title: "Night starburst mitigation",
            detail: "Reduces bright point-light starburst glare in night photos."
        ),
        PreferenceTweak(
            group: "Capture",
            key: "CAMUserPreferenceProvenanceCaptureEnabled",
            domain: .camera,
            title: "C2PA provenance capture",
            detail: "Embeds tamper-evident C2PA authenticity metadata into captured photos."
        ),
        PreferenceTweak(
            group: "Capture",
            key: "CAMUserPreferenceAlwaysShowFrontPIPIndicator",
            domain: .camera,
            title: "Always show Dual Capture PIP indicator",
            detail: "Keeps the front camera PIP status indicator visible in the viewfinder."
        ),

        // MARK: Video
        PreferenceTweak(
            group: "Video",
            key: "CAMFeatureDevelopmentFrontRearSimultaneousVideo",
            domain: .camera,
            title: "Dual front & rear video",
            detail: "Enables simultaneous front and rear video recording in Camera.",
            companionKeys: [
                "CAMUserPreferenceEnableFrontRearSimultaneousVideo",
                "CAMUserPreferencePreserveFrontRearSimultaneousVideoEnabled",
            ]
        ),
        PreferenceTweak(
            group: "Video",
            key: "CAMFeatureDevelopmentDisableAudio",
            domain: .camera,
            title: "Mute video recording audio",
            detail: "Disables audio capture when recording video in Camera."
        ),
        PreferenceTweak(
            group: "Video",
            key: "CAMFeatureDevelopmentUsePhoneAltLayout",
            domain: .camera,
            title: "Alternate Camera UI layout",
            detail: "Uses the alternate iPhone layout in Camera."
        ),

        // MARK: Advanced
        PreferenceTweak(
            group: "Advanced",
            key: "CAMFeatureDevelopmentPersonalPhotographerSupported",
            domain: .camera,
            title: "Personal Photographer mode",
            detail: "Enables the guided Personal Photographer capture mode.",
            onValue: 1,
            companionKeys: [
                "CAMFeatureDevelopmentPersonalPhotographerInVideoModeSupported",
                "CAMFeatureDevelopmentAlwaysShowPersonalPhotographerCaptureButton",
            ],
            minOSMajor: 27,
            note: "Device-gated; only works on supported hardware."
        ),
    ]

    static let domains: Set<PrefDomain> = [.camera]
}
