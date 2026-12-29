//
//  CyanideStatusHubView.swift
//  lara — Hub for the ported Status Bar / Theming / System / Experimental tweaks.
//  Ported from Cyanide (kolbicz/Cyanide, AGPL-3.0). Feature logic only; all
//  privileged operations use lara's existing RemoteCall / VFS / SBX primitives.
//

import SwiftUI

struct CyanideStatusHubView: View {
    @ObservedObject var mgr: laramgr

    var body: some View {
        NavigationStack {
            List {
                Section(header: HeaderLabel(text: "Status Bar", icon: "battery.75")) {
                    NavigationLink("StatBar", destination: StatBarView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("NSBar", destination: NSBarView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("NiceBar Lite", destination: NiceBarLiteView(mgr: mgr))
                        .disabled(!mgr.rcready)
                }

                Section(header: HeaderLabel(text: "Theming", icon: "paintbrush")) {
                    NavigationLink("SnowBoard Lite", destination: SnowBoardLiteView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("LiveWP", destination: LiveWPView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Passcode Style (Extras)", destination: PasscodeStyleView(mgr: mgr))
                        .disabled(!mgr.sbxready)
                }

                Section(header: HeaderLabel(text: "System", icon: "gear")) {
                    NavigationLink("Powercuff", destination: PowercuffView(mgr: mgr))
                        .disabled(!mgr.dsready)
                    NavigationLink("Location Simulator", destination: LocationSimulatorView(mgr: mgr))
                        .disabled(!mgr.dsready)
                    NavigationLink("Location Services", destination: LocationServicesView(mgr: mgr))
                        .disabled(!mgr.dsready)
                    NavigationLink("Watch Pairing Override", destination: WatchPairingOverrideView(mgr: mgr))
                        .disabled(!mgr.sbxready)
                    NavigationLink("Call Recording Sound", destination: CallRecordingSoundView(mgr: mgr))
                        .disabled(!mgr.sbxready)
                    NavigationLink("OTA Updates (Extras)", destination: OTAExtrasView(mgr: mgr))
                        .disabled(!mgr.sbxready && !mgr.vfsready)
                    NavigationLink("Supervision", destination: SupervisionView(mgr: mgr))
                        .disabled(!mgr.sbxready)
                    NavigationLink("MobileGestalt Extras", destination: MobileGestaltExtrasView(mgr: mgr))
                        .disabled(!mgr.sbxready)
                }

                Section(header: HeaderLabel(text: "Experimental / Beta", icon: "flask")) {
                    NavigationLink("Dynamic Stage Lite", destination: DynamicStageLiteView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("FastLockX Lite", destination: FastLockXLiteView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Stage Strip", destination: StageStripView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Font Patcher", destination: FontPatcherView(mgr: mgr))
                        .disabled(!mgr.sbxready && !mgr.vfsready)
                    NavigationLink("Tendies Wallpapers", destination: TendiesView(mgr: mgr))
                        .disabled(!mgr.sbxready)
                }

                Section(header: HeaderLabel(text: "SpringBoard Extras", icon: "wrench.and.screwdriver")) {
                    NavigationLink("Locked App Previews", destination: LockedPreviewsView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Silent Automations", destination: SilentAutomationsView(mgr: mgr))
                        .disabled(!mgr.rcready)
                    NavigationLink("Kill All Apps", destination: KillAllAppsView(mgr: mgr))
                        .disabled(!mgr.rcready)
                }

                Section(footer: Text(L("All privileged actions use lara's existing RemoteCall, VFS and SBX primitives. Ported from Cyanide (AGPL-3.0); see PORT_NOTES.md for attribution and integration notes."))) {
                    EmptyView()
                }
            }
            .navigationTitle("Cyanide Status")
            .onAppear { cySyncVarRW(mgr) }
            .onChange(of: mgr.sbxready) { _ in cySyncVarRW(mgr) }
            .onChange(of: mgr.vfsready) { _ in cySyncVarRW(mgr) }
        }
    }
}
