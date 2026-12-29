//
//  CyanideToolsView.swift
//  lara
//
//  Navigation hub for tools ported from Cyanide (AGPL-3.0).
//  Integration snippet for TweaksView is in PORT_NOTES.md.
//

import SwiftUI

struct CyanideToolsView: View {
    @ObservedObject private var mgr = laramgr.shared

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "JavaScript Tweaks", icon: "bolt.fill")) {
                NavigationLink(destination: QuickLoaderView()) {
                    Label("QuickLoader", systemImage: "bolt.fill")
                }
                .disabled(!mgr.rcready)
                NavigationLink(destination: RepoTweaksView()) {
                    Label("RepoTweaks", systemImage: "tray.and.arrow.down.fill")
                }
                .disabled(!mgr.rcready)
                NavigationLink(destination: InstallerSourcesView()) {
                    Label("Sources", systemImage: "list.bullet.rectangle")
                }
                NavigationLink(destination: InstallerView()) {
                    Label("Installer", systemImage: "shippingbox")
                }
                NavigationLink(destination: JSTweakDocsView(mode: .tweak)) {
                    Label("Build a JS Tweak", systemImage: "doc.text")
                }
                NavigationLink(destination: JSTweakDocsView(mode: .repo)) {
                    Label("Set Up a Repo", systemImage: "server.rack")
                }
            }

            Section(header: HeaderLabel(text: "System Tools", icon: "wrench.and.screwdriver.fill")) {
                NavigationLink(destination: CacheCleanerView()) {
                    Label("Cache Cleaner", systemImage: "trash.fill")
                }
                .disabled(!mgr.sbxready)
                NavigationLink(destination: DaemonManagerView()) {
                    Label("Daemon Manager", systemImage: "gearshape.2.fill")
                }
                .disabled(!mgr.vfsready)
                NavigationLink(destination: SystemInfoView()) {
                    Label("System Info", systemImage: "info.circle.fill")
                }
                NavigationLink(destination: PlistEditorHomeView()) {
                    Label("Plist Editor", systemImage: "list.bullet.indent")
                }
                NavigationLink(destination: HiddenSettingsView()) {
                    Label("Hidden Settings", systemImage: "eye.slash.fill")
                }
                .disabled(!mgr.sbxready && !mgr.vfsready)
            }

            Section(header: HeaderLabel(text: "Enhancements", icon: "sparkles")) {
                NavigationLink(destination: JitCandidatesView()) {
                    Label("JIT Enabler (Enhanced)", systemImage: "bolt.horizontal.fill")
                }
                .disabled(!mgr.sbxready)
                NavigationLink(destination: KeepAliveView()) {
                    Label("Keep Alive (Enhanced)", systemImage: "waveform.badge.mic")
                }
                NavigationLink(destination: UpdateCheckerView()) {
                    Label("Update Checker", systemImage: "arrow.triangle.2.circlepath")
                }
                NavigationLink(destination: AppPickerDemoView()) {
                    Label("App Picker", systemImage: "square.grid.2x2")
                }
                NavigationLink(destination: FavoritesView()) {
                    Label("File Browser Favorites", systemImage: "star.fill")
                }
                NavigationLink(destination: SizeAnalyzerView()) {
                    Label("Folder Size Analyzer", systemImage: "chart.pie.fill")
                }
                .disabled(!mgr.sbxready)
            }

            Section {
                Text("lara already includes RemoteCall Customizer (Performance HUD, Debug Overlay, Upside Down), Wallet Card Art, 3-App Bypass, App Decrypt, JIT Enabler, VarClean, MobileGestalt and Font Overwrite. Those remain in the main Tweaks tab.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } header: {
                HeaderLabel(text: "Note", icon: "info.circle")
            }
        }
        .navigationTitle("Cyanide Tools")
    }
}
