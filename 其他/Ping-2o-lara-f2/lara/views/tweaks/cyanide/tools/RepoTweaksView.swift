//
//  RepoTweaksView.swift
//  lara
//
//  RepoTweaks source/tweak manager UI (ported from Cyanide RepoTweaks, AGPL-3.0).
//

import SwiftUI

struct RepoTweaksView: View {
    @ObservedObject private var store = RepoTweaksStore.shared
    @ObservedObject private var mgr = laramgr.shared
    @State private var showAddSource = false
    @State private var newSourceURL = ""

    var body: some View {
        List {
            Section {
                Toggle("Repo Sources", isOn: $store.sourcesEnabled)
                Button {
                    store.refreshAll()
                } label: {
                    HStack {
                        Text("Refresh All Sources")
                        Spacer()
                        if store.refreshing { ProgressView() }
                    }
                }
                .disabled(store.refreshing || !store.sourcesEnabled || store.sources.isEmpty)
                Button {
                    store.runEnabledTweaks()
                } label: {
                    Label("Run Enabled Tweaks", systemImage: "play.fill")
                }
                .disabled(!store.sourcesEnabled)
                Button(role: .destructive) {
                    store.stopAll()
                } label: {
                    Label("Stop All Tweaks", systemImage: "stop.fill")
                }
            } header: {
                HeaderLabel(text: "Sources", icon: "tray.and.arrow.down.fill")
            } footer: {
                if let message = store.statusMessage, !message.isEmpty {
                    Text(L(message))
                } else {
                    Text("Sources are HTTPS JSON feeds. Scripts run in JavaScriptCore with RemoteCall access; only add sources you trust.")
                }
            }

            Section {
                Button {
                    newSourceURL = ""
                    showAddSource = true
                } label: {
                    Label("Add Source", systemImage: "plus.circle")
                }
                NavigationLink("Browse Sources", destination: InstallerSourcesView())
                NavigationLink("Build a JS Tweak", destination: JSTweakDocsView(mode: .tweak))
                NavigationLink("Set Up a Repo", destination: JSTweakDocsView(mode: .repo))
            } header: {
                HeaderLabel(text: "Developer", icon: "hammer")
            }

            if store.sources.isEmpty {
                Section {
                    Text("No repository sources are configured.")
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(store.sources) { source in
                    Section {
                        if source.tweaks.isEmpty {
                            Text(L(store.refreshing ? "Loading..." : "No tweaks cached. Tap Refresh All Sources."))
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(source.tweaks) { tweak in
                                NavigationLink(destination: RepoTweakDetailView(url: source.url, tweakID: tweak.id)) {
                                    RepoTweakRow(source: source, tweak: tweak)
                                }
                            }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.repoName)
                            if !source.author.isEmpty {
                                Text(source.author)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    } footer: {
                        Text(source.url)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("RepoTweaks")
        .onAppear {
            store.seedDefaultRepos()
        }
        .alert("Add Source", isPresented: $showAddSource) {
            TextField("https://example.com/tweaks.json", text: $newSourceURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                let url = newSourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
                store.addSource(url: url)
            }
        } message: {
            Text("Enter an HTTPS URL to a RepoTweaks JSON feed.")
        }
    }
}

struct RepoTweakRow: View {
    let source: RepoSource
    let tweak: RepoTweakEntry
    @ObservedObject private var store = RepoTweaksStore.shared

    var body: some View {
        let installed = store.isInstalled(url: source.url, tweakID: tweak.id)
        let update = store.hasUpdate(url: source.url, tweak: tweak)
        let key = RepoTweaksStore.storageKey(url: source.url, tweakID: tweak.id)
        let running = store.runningKeys.contains(key)
        HStack(spacing: 12) {
            Image(systemName: tweak.displaySymbol)
                .font(.system(size: 18))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tweak.name)
                        .font(.headline)
                    if update {
                        Text("Update")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.2))
                            .foregroundColor(.orange)
                            .clipShape(Capsule())
                    }
                }
                if !tweak.description.isEmpty {
                    Text(tweak.description)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text("v\(tweak.version.isEmpty ? "1.0" : tweak.version)")
                    if installed {
                        Text(running ? "• Running" : "• Installed")
                            .foregroundColor(running ? .green : .secondary)
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
        }
    }
}

struct RepoTweakDetailView: View {
    let url: String
    let tweakID: String
    @ObservedObject private var store = RepoTweaksStore.shared
    @ObservedObject private var mgr = laramgr.shared
    @State private var values: [String: String] = [:]
    @State private var params: [JSTweakParam] = []
    @State private var working = false
    @State private var status: String?
    @State private var loaded = false

    var body: some View {
        List {
            if let (source, tweak) = store.tweak(url: url, tweakID: tweakID) {
                let installed = store.isInstalled(url: url, tweakID: tweakID)
                let update = store.hasUpdate(url: url, tweak: tweak)
                let key = RepoTweaksStore.storageKey(url: url, tweakID: tweakID)
                let running = store.runningKeys.contains(key)

                Section {
                    HStack {
                        Image(systemName: tweak.displaySymbol)
                            .font(.title2)
                            .frame(width: 36)
                        VStack(alignment: .leading) {
                            Text(tweak.name)
                                .font(.headline)
                            Text("v\(tweak.version.isEmpty ? "1.0" : tweak.version)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    if !tweak.description.isEmpty {
                        Text(tweak.description)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    LabeledContent("Source", value: source.repoName)
                    if let author = tweak.author ?? (source.author.isEmpty ? nil : source.author) {
                        LabeledContent("Author", value: author)
                    }
                    if let note = store.compatibilityNote(tweak) {
                        LabeledContent("Compatibility", value: note)
                    }
                    LabeledContent("State", value: L(running ? "Running" : (installed ? "Installed" : "Not installed")))
                    if let message = store.statusMessage, !message.isEmpty, status == nil {
                        Text(L(message))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let status {
                        Text(L(status))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } header: {
                    HeaderLabel(text: "Package", icon: "shippingbox")
                }

                if !mgr.rcready {
                    Section {
                        Text("RemoteCall is not ready. Initialize it in QuickLoader or the main screen before running scripts.")
                            .foregroundColor(.secondary)
                    } header: {
                        HeaderLabel(text: "RemoteCall", icon: "syringe")
                    }
                }

                if !params.isEmpty {
                    Section {
                        ForEach(params) { param in
                            JSTweakParamControl(param: param, values: $values)
                        }
                        Button {
                            store.setValues(values, url: url, tweakID: tweakID)
                            status = "Parameters saved."
                        } label: {
                            Label("Save Parameters", systemImage: "square.and.arrow.down")
                        }
                    } header: {
                        HeaderLabel(text: "Parameters", icon: "slider.horizontal.3")
                    }
                }

                Section {
                    if installed {
                        Button {
                            working = true
                            store.setValues(values, url: url, tweakID: tweakID)
                            store.installTweak(url: url, tweak: tweak) { ok in
                                working = false
                                status = ok ? (update ? "Updated and restarted." : "Restarted.") : "Failed to run. Check the log."
                            }
                        } label: {
                            HStack {
                                Text(update ? "Update" : "Restart")
                                Spacer()
                                if working { ProgressView() }
                            }
                        }
                        .disabled(working || !store.sourcesEnabled)

                        Button(role: .destructive) {
                            working = true
                            store.uninstallTweak(url: url, tweakID: tweakID) {
                                working = false
                                status = "Uninstalled and stopped."
                            }
                        } label: {
                            Text("Uninstall")
                        }
                        .disabled(working)

                        Button {
                            store.stopTweak(url: url, tweakID: tweakID)
                            status = "Stopped."
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .disabled(!running)
                    } else {
                        Button {
                            working = true
                            store.setValues(values, url: url, tweakID: tweakID)
                            store.installTweak(url: url, tweak: tweak) { ok in
                                working = false
                                status = ok ? "Installed and started." : "Install failed. Check the log."
                            }
                        } label: {
                            HStack {
                                Text("Install")
                                Spacer()
                                if working { ProgressView() }
                            }
                        }
                        .disabled(working || !store.sourcesEnabled || !mgr.rcready)
                    }
                } header: {
                    HeaderLabel(text: "Actions", icon: "play.fill")
                } footer: {
                    if !mgr.rcready {
                        Text("JavaScript tweaks need an open SpringBoard RemoteCall session.")
                    }
                }
            } else {
                Section {
                    Text("This tweak is no longer listed by its source.")
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Repo Tweak")
        .onAppear {
            loadParams()
        }
        .onChange(of: store.revision) { _ in
            loadParams()
        }
    }

    private func loadParams() {
        guard let script = store.cachedScript(url: url, tweakID: tweakID) else { return }
        let parsed = JSTweakParams.parse(script)
        params = parsed
        let existing = store.values(url: url, tweakID: tweakID)
        values = JSTweakParams.defaultValues(for: parsed, existing: existing)
    }
}
