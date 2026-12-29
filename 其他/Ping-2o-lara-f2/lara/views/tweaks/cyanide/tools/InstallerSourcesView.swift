//
//  InstallerSourcesView.swift
//  lara
//
//  Sources tab (ported from Cyanide SourcesViewController, AGPL-3.0).
//

import SwiftUI

struct InstallerSourcesView: View {
    @ObservedObject private var store = RepoTweaksStore.shared
    @State private var showAdd = false
    @State private var newURL = ""

    var body: some View {
        List {
            Section {
                Toggle("Repo Sources", isOn: $store.sourcesEnabled)
                Button {
                    store.refreshAll()
                } label: {
                    HStack {
                        Label("Refresh All Sources", systemImage: "arrow.clockwise")
                        Spacer()
                        if store.refreshing { ProgressView() }
                    }
                }
                .disabled(store.refreshing || !store.sourcesEnabled || store.sources.isEmpty)
                Button {
                    newURL = ""
                    showAdd = true
                } label: {
                    Label("Add Source", systemImage: "plus.circle")
                }
            } header: {
                HeaderLabel(text: "Repositories", icon: "server.rack")
            } footer: {
                if let message = store.statusMessage, !message.isEmpty {
                    Text(L(message))
                } else {
                    Text("Add HTTPS JSON feeds. Sources can be refreshed individually or all at once.")
                }
            }

            ForEach(store.sources) { source in
                Section {
                    NavigationLink(destination: InstallerSourceDetailView(url: source.url)) {
                        HStack(spacing: 12) {
                            Image(systemName: "shippingbox.fill")
                                .frame(width: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.repoName)
                                    .font(.headline)
                                Text(source.author.isEmpty ? source.url : source.author)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Text("\(source.tweaks.count) tweak(s)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            let updates = source.tweaks.filter { store.hasUpdate(url: source.url, tweak: $0) }.count
                            if updates > 0 {
                                Text("\(updates)")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.2))
                                    .foregroundColor(.orange)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                } header: {
                    Text(source.repoName)
                } footer: {
                    Text(source.url)
                        .font(.caption2)
                        .textSelection(.enabled)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        store.removeSource(url: source.url)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }

            Section {
                NavigationLink(destination: QuickLoaderView()) {
                    Label("Open QuickLoader", systemImage: "bolt.fill")
                }
                NavigationLink(destination: JSTweakDocsView(mode: .tweak)) {
                    Label("Build a JS Tweak", systemImage: "doc.text")
                }
                NavigationLink(destination: JSTweakDocsView(mode: .repo)) {
                    Label("Set Up a Repo", systemImage: "server.rack")
                }
            } header: {
                HeaderLabel(text: "Developer", icon: "hammer")
            }
        }
        .navigationTitle("Sources")
        .onAppear {
            store.seedDefaultRepos()
        }
        .alert("Add Source", isPresented: $showAdd) {
            TextField("https://example.com/tweaks.json", text: $newURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                store.addSource(url: newURL.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } message: {
            Text("Enter an HTTPS URL to a RepoTweaks JSON feed.")
        }
    }
}

struct InstallerSourceDetailView: View {
    let url: String
    @ObservedObject private var store = RepoTweaksStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let source = store.source(for: url) {
                Section {
                    Button {
                        store.refreshSource(url: url, addIfMissing: false)
                    } label: {
                        HStack {
                            Text("Refresh Source")
                            Spacer()
                            if store.refreshing { ProgressView() }
                        }
                    }
                    .disabled(store.refreshing)
                    if let message = store.statusMessage, !message.isEmpty {
                        Text(L(message))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } header: {
                    HeaderLabel(text: "Source", icon: "arrow.clockwise")
                }

                Section {
                    if source.tweaks.isEmpty {
                        Text("No tweaks cached. Tap Refresh Source.")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(source.tweaks) { tweak in
                            NavigationLink(destination: RepoTweakDetailView(url: url, tweakID: tweak.id)) {
                                RepoTweakRow(source: source, tweak: tweak)
                            }
                        }
                    }
                } header: {
                    HeaderLabel(text: "Packages", icon: "shippingbox")
                }

                Section {
                    Button(role: .destructive) {
                        store.removeSource(url: url)
                        dismiss()
                    } label: {
                        Label("Delete Source", systemImage: "trash")
                    }
                }
            } else {
                Section {
                    Text("Source was removed.")
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle(store.source(for: url)?.repoName ?? "Source")
    }
}
