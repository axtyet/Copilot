//
//  CyanideHomeTweaksView.swift
//  lara-f2 — Cyanide Home/SpringBoard port hub
//
//  Ported from Cyanide (AGPL-3.0, github.com/kolbicz/Cyanide).
//

import SwiftUI

struct CyanideHomeTweaksView: View {
    @ObservedObject var mgr: laramgr

    var body: some View {
        NavigationStack {
            List {
                Section(header: HeaderLabel(text: "Home Screen", icon: "house")) {
                    NavigationLink("Home Layout Extras", destination: HomeLayoutExtrasView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Hide Home Bar", destination: HideHomeBarView(mgr: mgr))
                        .disabled(!mgr.vfsready && !mgr.sbxready)
                    NavigationLink("SBCustomizer Extras", destination: SBCustomizerExtrasView(mgr: mgr))
                        .disabled(!mgr.rcready)
                }

                Section(header: HeaderLabel(text: "SpringBoard", icon: "square.grid.3x3")) {
                    NavigationLink("Axon Lite", destination: AxonLiteView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("App Switcher Grid", destination: AppSwitcherGridView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("iPad Dock (App Library)", destination: FloatingDockView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("SpringBoard Tools", destination: SpringBoardToolsView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Switcher Auto-Close", destination: SwitcherAutoCloseView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Gravity Lite", destination: GravityLiteView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Drag Coefficient", destination: DragCoefficientView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("CarPlay without Siri", destination: CarPlayWithoutSiriView(mgr: mgr))
                        .disabled(!mgr.dsready)
                }

                Section(header: HeaderLabel(text: "Lock Screen", icon: "lock")) {
                    NavigationLink("Lock Screen Duration", destination: LockScreenDurationView(mgr: mgr))
                        .disabled(!mgr.rcready && !mgr.vfsready && !mgr.sbxready)
                    NavigationLink("Double-Tap to Lock", destination: DoubleTapToLockView(mgr: mgr))
                        .disabled(!mgr.rcready)
                }

                Section(header: HeaderLabel(text: "SpringBoard Animation & App Library", icon: "sparkles")) {
                    NavigationLink("Disable App Library", destination: DisableAppLibraryView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Disable Icon Fly-In", destination: DisableIconFlyInView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Hide New App Dots", destination: HideNewAppDotsView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Zero Wake Animation", destination: ZeroWakeAnimationView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Zero Backlight Fade", destination: ZeroBacklightFadeView(mgr: mgr))
                        .disabled(!mgr.rcready)
                }
            }
            .navigationTitle("Cyanide Home Tweaks")
        }
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }
}

#Preview {
    CyanideHomeTweaksView(mgr: laramgr.shared)
}
