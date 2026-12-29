//
//  InstallerView.swift
//  lara
//
//  Installer-style package browser (ported from Cyanide installer UI, AGPL-3.0).
//

import SwiftUI

struct InstallerView: View {
    @ObservedObject private var store = RepoTweaksStore.shared
    @ObservedObject private var queue = InstallerQueue.shared
    @State private var searchText = ""

    private var packages: [InstallerPackage] {
        let all = InstallerCatalog.allPackages(sources: store.sources)
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        let q = trimmed.lowercased()
        return all.filter {
            $0.name.lowercased().contains(q) ||
            $0.shortDescription.lowercased().contains(q) ||
            $0.category.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            Section {
                NavigationLink(destination: InstallerQueueView()) {
                    HStack {
                        Label("Queue", systemImage: "tray.full")
                        Spacer()
                        if queue.pendingCount > 0 {
                            Text("\(queue.pendingCount)")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.2))
                                .clipShape(Capsule())
                        }
                    }
                }
                Button {
                    store.refreshAll()
                } label: {
                    HStack {
                        Label("Refresh Sources", systemImage: "arrow.clockwise")
                        Spacer()
                        if store.refreshing { ProgressView() }
                    }
                }
                .disabled(store.refreshing || !store.sourcesEnabled)
            } header: {
                HeaderLabel(text: "Queue", icon: "tray.and.arrow.down.fill")
            } footer: {
                if let message = store.statusMessage, !message.isEmpty {
                    Text(L(message))
                } else {
                    Text("Queue packages and confirm to apply. Direct tools open their screen without changing state.")
                }
            }

            if packages.isEmpty {
                Section {
                    Text("No packages match.")
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(InstallerCatalog.packagesByCategory(packages), id: \.0) { category, list in
                    Section(header: HeaderLabel(text: category, icon: InstallerCategory.icon(for: category))) {
                        ForEach(list) { pkg in
                            NavigationLink(destination: InstallerPackageDetailView(package: pkg)) {
                                InstallerPackageRow(package: pkg)
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle("Installer")
        .onAppear {
            store.seedDefaultRepos()
        }
        .sheet(isPresented: $queue.showProgress) {
            NavigationStack {
                InstallerProgressView()
            }
        }
    }
}

private struct InstallerPackageRow: View {
    let package: InstallerPackage
    @ObservedObject private var queue = InstallerQueue.shared
    @ObservedObject private var store = RepoTweaksStore.shared

    var body: some View {
        let installed = package.isInstalled
        let intent = queue.intent(for: package)
        HStack(spacing: 12) {
            Image(systemName: package.symbolName)
                .font(.system(size: 18))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(package.name)
                        .font(.headline)
                    if package.isNew {
                        Text("New")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.2))
                            .foregroundColor(.blue)
                            .clipShape(Capsule())
                    }
                }
                Text(package.shortDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if package.kind == .directTool {
                        Text("Tool")
                    } else if intent == .install {
                        Text("Queued install").foregroundColor(.orange)
                    } else if intent == .uninstall {
                        Text("Queued removal").foregroundColor(.red)
                    } else if installed {
                        Text("Installed").foregroundColor(.green)
                    } else {
                        Text("Not installed")
                    }
                    if let repo = package.repoName, !repo.isEmpty {
                        Text("• \(repo)")
                    }
                    if package.kind == .repoTweak, let url = package.repoURL, let tid = package.repoTweakID,
                       let (_, tweak) = store.tweak(url: url, tweakID: tid), store.hasUpdate(url: url, tweak: tweak) {
                        Text("• Update").foregroundColor(.orange)
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
        }
    }
}
