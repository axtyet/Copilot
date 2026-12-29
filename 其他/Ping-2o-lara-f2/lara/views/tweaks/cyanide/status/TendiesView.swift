//
//  TendiesView.swift
//  lara — Experimental: install .tendies wallpaper packs into PosterBoard.
//  Logic ported from Cyanide / Nugget / mond (AGPL-3.0).
//

import SwiftUI
import UniformTypeIdentifiers

struct TendiesView: View {
    @ObservedObject var mgr: laramgr
    @State private var added: [[String: Any]] = []
    @State private var status = ""
    @State private var working = false
    @State private var showImporter = false

    private let addedKey = "TendiesAddedDescriptors"

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "photo.on.rectangle.angled")) {
                HStack {
                    Text(L("Installed wallpapers"))
                    Spacer()
                    Text("\(added.count)").foregroundColor(.secondary).monospaced()
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    showImporter = true
                } label: {
                    Label(L("Install .tendies Pack"), systemImage: "square.and.arrow.down")
                }
                .disabled(working || !mgr.sbxready)
                Button(role: .destructive) {
                    removeAll()
                } label: {
                    Label(L("Remove All Installed Wallpapers"), systemImage: "trash")
                }
                .disabled(working || !mgr.sbxready || added.isEmpty)
            }

            if !added.isEmpty {
                Section(header: HeaderLabel(text: L("Installed"), icon: "photo.stack")) {
                    ForEach(added.indices, id: \.self) { i in
                        let item = added[i]
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item["name"] as? String ?? L("Wallpaper"))
                                if let path = item["path"] as? String {
                                    Text(path).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Button(role: .destructive) {
                                removeItem(at: i)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .disabled(working)
                        }
                    }
                }
            }

            Section(footer: Text(L("Copies descriptor folders into PosterBoard's extension store with fresh wallpaper ids and restarts PosterBoard. At most 10 wallpapers per install."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Tendies Wallpapers")
        .onAppear {
            cySyncVarRW(mgr)
            reloadAdded()
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [UTType(filenameExtension: "tendies") ?? .zip, .zip], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                install(url)
            case .failure(let error):
                status = error.localizedDescription
            }
        }
    }

    private func reloadAdded() {
        let list = UserDefaults.standard.array(forKey: addedKey) as? [[String: Any]] ?? []
        added = list.filter { $0["path"] is String }
    }

    private func install(_ url: URL) {
        working = true
        status = L("Installing…")
        let scoped = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            var msgBuf = cyCStringBuffer(1024)
            let count = url.path.withCString { cy_tendies_install($0, &msgBuf, msgBuf.count) }
            if scoped { url.stopAccessingSecurityScopedResource() }
            let msg = cyString(from: msgBuf)
            DispatchQueue.main.async {
                working = false
                reloadAdded()
                status = msg.isEmpty ? (count > 0 ? LF("Installed %d wallpaper(s).", count) : L("Nothing installed.")) : msg
                mgr.logmsg("[Tendies] install count=\(count) msg=\(msg)")
            }
        }
    }

    private func removeAll() {
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            var msgBuf = cyCStringBuffer(1024)
            let ok = cy_tendies_remove_all(&msgBuf, msgBuf.count)
            let msg = cyString(from: msgBuf)
            DispatchQueue.main.async {
                working = false
                reloadAdded()
                status = msg.isEmpty ? (ok ? L("Removed.") : L("Remove failed.")) : msg
                mgr.logmsg("[Tendies] removeAll ok=\(ok) msg=\(msg)")
            }
        }
    }

    private func removeItem(at index: Int) {
        guard added.indices.contains(index), let path = added[index]["path"] as? String else { return }
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            var msgBuf = cyCStringBuffer(1024)
            let ok = path.withCString { cy_tendies_remove_path($0, &msgBuf, msgBuf.count) }
            let msg = cyString(from: msgBuf)
            DispatchQueue.main.async {
                working = false
                reloadAdded()
                status = msg.isEmpty ? (ok ? L("Removed.") : L("Remove failed.")) : msg
                mgr.logmsg("[Tendies] remove ok=\(ok)")
            }
        }
    }
}
