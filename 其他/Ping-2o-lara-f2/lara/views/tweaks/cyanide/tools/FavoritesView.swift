//
//  FavoritesView.swift
//  lara
//
//  File Browser bookmarks (ported from Cyanide FileBrowser favorites,
//  using lara's existing SantanderView file browser).
//

import SwiftUI

private struct FavoriteOpenItem: Identifiable {
    let id = UUID()
    let path: String
}

struct FavoritesView: View {
    @ObservedObject private var mgr = laramgr.shared
    @State private var favorites: [String] = []
    @State private var newPath = ""
    @State private var openItem: FavoriteOpenItem?

    private let key = "FileBrowserFavorites"

    var body: some View {
        List {
            Section {
                TextField("/path/to/favorite", text: $newPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    addFavorite()
                } label: {
                    Label("Add Favorite", systemImage: "plus.circle")
                }
                .disabled(newPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                HeaderLabel(text: "Add Bookmark", icon: "star")
            } footer: {
                Text("Favorites open in lara's File Manager. Paths are stored locally in UserDefaults.")
            }

            Section {
                if favorites.isEmpty {
                    Text("No favorites yet.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(favorites, id: \.self) { path in
                        Button {
                            openItem = FavoriteOpenItem(path: path)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                    Text(path)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                removeFavorite(path)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HeaderLabel(text: "Favorites", icon: "star.fill")
            }
        }
        .navigationTitle("Favorites")
        .onAppear {
            favorites = UserDefaults.standard.stringArray(forKey: key) ?? []
        }
        .sheet(item: $openItem) { item in
            SantanderView(startPath: item.path)
        }
    }

    private func addFavorite() {
        var path = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        if !path.hasPrefix("/") { path = "/" + path }
        if !favorites.contains(path) {
            favorites.append(path)
            UserDefaults.standard.set(favorites, forKey: key)
            mgr.logmsg("(favorites) added \(path)")
        }
        newPath = ""
    }

    private func removeFavorite(_ path: String) {
        favorites.removeAll { $0 == path }
        UserDefaults.standard.set(favorites, forKey: key)
    }
}
