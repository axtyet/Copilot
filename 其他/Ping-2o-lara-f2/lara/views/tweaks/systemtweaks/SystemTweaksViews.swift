//
//  SystemTweaksViews.swift
//  lara
//
//  Entry points for the preference-backed tweak screens.
//

import SwiftUI

struct SystemTweaksView: View {
    @ObservedObject var mgr: laramgr

    var body: some View {
        PreferenceTweaksView(
            mgr: mgr,
            catalog: SystemTweaksCatalog.tweaks,
            domains: SystemTweaksCatalog.domains,
            groupOrder: SystemTweaksCatalog.groups,
            navigationTitle: "System Tweaks",
            intro: "Hidden SpringBoard and system preference switches. Apply, then respring; some keys need a reboot to stick. Keys are based on Nugget and the Samae/Facet catalogs.",
            respringOnApply: true,
            initiallyExpandedGroups: ["Feature Flags"]
        )
    }
}

struct CameraTweaksView: View {
    @ObservedObject var mgr: laramgr

    var body: some View {
        PreferenceTweaksView(
            mgr: mgr,
            catalog: CameraTweaksCatalog.tweaks,
            domains: CameraTweaksCatalog.domains,
            groupOrder: CameraTweaksCatalog.groups,
            navigationTitle: "Camera Tweaks",
            intro: "Hidden Camera switches. Some options are device-gated and only work where the hardware supports them. Apply, then force-quit and reopen Camera.",
            respringOnApply: false
        )
    }
}
