//
//  InstallerPackageDetailView.swift
//  lara
//
//  Package detail + direct-tool destination router (ported from Cyanide
//  PackageDetailViewController, AGPL-3.0).
//

import SwiftUI

struct InstallerPackageDetailView: View {
    let package: InstallerPackage
    @ObservedObject private var mgr = laramgr.shared
    @ObservedObject private var queue = InstallerQueue.shared
    @ObservedObject private var store = RepoTweaksStore.shared
    @State private var values: [String: String] = [:]
    @State private var params: [JSTweakParam] = []

    var body: some View {
        List {
            if let warning = package.unstableWarning, !warning.isEmpty {
                Section {
                    Text(L(warning))
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }

            if let issues = package.knownIssues, !issues.isEmpty {
                Section {
                    ForEach(issues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                    }
                } header: {
                    HeaderLabel(text: "Known Issues", icon: "exclamationmark.triangle.fill")
                }
            }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: package.symbolName)
                        .font(.title2)
                        .frame(width: 36)
                    VStack(alignment: .leading) {
                        Text(package.name)
                            .font(.headline)
                        Text("v\(package.version) • \(package.author)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Text(package.longDescription)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                LabeledContent("Category", value: package.category)
                if let repo = package.repoName, !repo.isEmpty {
                    LabeledContent("Source", value: repo)
                }
                if let repoURL = package.repoURL, !repoURL.isEmpty {
                    Text(repoURL)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
                if let reason = package.installDisabledReason {
                    Text(L(reason))
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } header: {
                HeaderLabel(text: "Information", icon: "info.circle")
            }

            if package.kind == .repoTweak, let url = package.repoURL, let tid = package.repoTweakID,
               !params.isEmpty {
                Section {
                    ForEach(params) { param in
                        JSTweakParamControl(param: param, values: $values)
                    }
                    Button {
                        store.setValues(values, url: url, tweakID: tid)
                    } label: {
                        Label("Save Parameters", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    HeaderLabel(text: "Parameters", icon: "slider.horizontal.3")
                }
            }

            if package.kind == .directTool, let dest = package.directDestination {
                Section {
                    NavigationLink(destination: InstallerDestinationView(destination: dest, mgr: mgr)) {
                        Label("Open \(package.name)", systemImage: "arrow.up.forward.app")
                    }
                } header: {
                    HeaderLabel(text: "Open", icon: "arrow.up.forward.app")
                }
            } else {
                let installed = package.isInstalled
                let intent = queue.intent(for: package)
                Section {
                    Button {
                        if let url = package.repoURL, let tid = package.repoTweakID {
                            store.setValues(values, url: url, tweakID: tid)
                        }
                        queue.toggle(package)
                    } label: {
                        HStack {
                            Text(actionTitle(installed: installed, intent: intent))
                            Spacer()
                        }
                    }
                    .disabled(!queue.canQueue(package) && intent == .none)
                } header: {
                    HeaderLabel(text: "Action", icon: "tray.and.arrow.down")
                } footer: {
                    if !mgr.dsready {
                        Text("Kernel R/W is not ready. Some tools need the exploit and an initialized system.")
                    } else if package.kind == .toggle && package.enabledKey == QuickLoaderStore.enabledKey && !mgr.rcready {
                        Text("QuickLoader needs an open RemoteCall session to run scripts.")
                    }
                }
            }
        }
        .navigationTitle(package.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard package.kind == .repoTweak,
                  let url = package.repoURL, let tid = package.repoTweakID,
                  let script = store.cachedScript(url: url, tweakID: tid) else { return }
            let parsed = JSTweakParams.parse(script)
            params = parsed
            values = JSTweakParams.defaultValues(for: parsed, existing: store.values(url: url, tweakID: tid))
        }
    }

    private func actionTitle(installed: Bool, intent: InstallerQueueIntent) -> String {
        switch intent {
        case .install: return "Cancel Queued Install"
        case .uninstall: return "Cancel Queued Removal"
        case .none:
            if installed {
                if package.kind == .repoTweak, let url = package.repoURL, let tid = package.repoTweakID,
                   let (_, tweak) = store.tweak(url: url, tweakID: tid), store.hasUpdate(url: url, tweak: tweak) {
                    return "Queue Update"
                }
                return "Queue Uninstall"
            }
            return "Queue Install"
        }
    }
}

struct InstallerDestinationView: View {
    let destination: InstallerDirectDestination
    @ObservedObject var mgr: laramgr

    @ViewBuilder
    var body: some View {
        switch destination {
        case .quickLoader: QuickLoaderView()
        case .repoTweaks: RepoTweaksView()
        case .installerSources: InstallerSourcesView()
        case .cacheCleaner: CacheCleanerView()
        case .daemonManager: DaemonManagerView()
        case .systemInfo: SystemInfoView()
        case .plistEditor: PlistEditorHomeView()
        case .hiddenSettings: HiddenSettingsView()
        case .jitCandidates: JitCandidatesView()
        case .keepAlive: KeepAliveView()
        case .updateChecker: UpdateCheckerView()
        case .appPicker: AppPickerDemoView()
        case .favorites: FavoritesView()
        case .sizeAnalyzer: SizeAnalyzerView()
        case .jsDocsTweak: JSTweakDocsView(mode: .tweak)
        case .jsDocsRepo: JSTweakDocsView(mode: .repo)
        case .decrypt: DecryptView()
        case .apps3: AppsView()
        case .jit: JitView()
        case .varclean: VarCleanView()
        case .gestalt: GestaltView(mgr: mgr)
        case .hiddenIcons: ShowHiddenIconsView(mgr: mgr)
        case .card: CardView()
        case .remoteCall: RemoteView(mgr: mgr)
        case .ota: OTAView(mgr: mgr)
        case .screenTime: ScreenTimeView(mgr: mgr)
        case .customOverwrite: CustomView(mgr: mgr)
        case .whitelist: WhitelistView()
        case .fontOverwrite: FontPicker(mgr: mgr)
        case .systemColor: SystemColor(mgr: mgr)
        }
    }
}
