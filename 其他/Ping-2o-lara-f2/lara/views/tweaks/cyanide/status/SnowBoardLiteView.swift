//
//  SnowBoardLiteView.swift
//  lara — Theming: local icon themes applied in SpringBoard.
//  Logic ported from Cyanide / cyanide-ios (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct SnowBoardLiteView: View {
    @ObservedObject var mgr: laramgr
    @State private var themes: [[String: Any]] = []
    @State private var selectedID: String = UserDefaults.standard.string(forKey: "SnowBoardLiteSelectedThemeID") ?? "builtin-ios6"
    @State private var status = ""
    @State private var running = false
    @State private var showFolderImporter = false
    @State private var showArchiveImporter = false

    private let previewIDs = [
        "com.apple.mobilesafari", "com.apple.MobileSMS", "com.apple.mobilemail",
        "com.apple.mobilephone", "com.apple.Music", "com.apple.AppStore",
        "com.apple.Preferences", "com.apple.camera"
    ]

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var rootDir: URL { docs.appendingPathComponent("SnowBoardLite", isDirectory: true) }
    private var manifestURL: URL { rootDir.appendingPathComponent("Manifest.plist") }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Selected Theme"), icon: "paintpalette")) {
                HStack {
                    Text(L("Current"))
                    Spacer()
                    Text(selectedName())
                        .foregroundColor(.secondary)
                }
                Button {
                    applyTheme()
                } label: {
                    Label(L("Apply Theme in SpringBoard"), systemImage: "play.fill")
                }
                .disabled(running || !mgr.rcready || !cy_sbl_has_selected())
                Button(role: .destructive) {
                    stopTheme()
                } label: {
                    Label(L("Restore Stock Icons"), systemImage: "arrow.counterclockwise")
                }
                .disabled(running || !mgr.rcready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Themes"), icon: "square.grid.2x2")) {
                themeRow(id: "builtin-ios6", name: L("iOS 6 Theme"), builtIn: true, iconsPath: nil)
                ForEach(themes.indices, id: \.self) { i in
                    let t = themes[i]
                    themeRow(id: t["id"] as? String ?? "",
                             name: t["name"] as? String ?? L("Theme"),
                             builtIn: false,
                             iconsPath: t["iconsPath"] as? String)
                        .swipeActions {
                            Button(role: .destructive) {
                                deleteTheme(at: i)
                            } label: {
                                Label(L("Delete"), systemImage: "trash")
                            }
                        }
                }
            }

            Section(header: HeaderLabel(text: L("Import"), icon: "square.and.arrow.down")) {
                Button {
                    showFolderImporter = true
                } label: {
                    Label(L("Import Theme Folder"), systemImage: "folder")
                }
                Button {
                    showArchiveImporter = true
                } label: {
                    Label(L("Import .zip / .theme Archive"), systemImage: "doc.zipper")
                }
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("SnowBoard Lite")
        .onAppear {
            cySyncVarRW(mgr)
            reloadManifest()
        }
        .fileImporter(isPresented: $showFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            handleImport(result, archive: false)
        }
        .fileImporter(isPresented: $showArchiveImporter, allowedContentTypes: [.zip, UTType(filenameExtension: "theme") ?? .zip, UTType(filenameExtension: "deb") ?? .zip], allowsMultipleSelection: false) { result in
            handleImport(result, archive: true)
        }
    }

    private func themeRow(id: String, name: String, builtIn: Bool, iconsPath: String?) -> some View {
        Button {
            selectedID = id
            UserDefaults.standard.set(id, forKey: "SnowBoardLiteSelectedThemeID")
        } label: {
            HStack(spacing: 10) {
                if !builtIn, let iconsPath {
                    HStack(spacing: 4) {
                        ForEach(previewIDs.prefix(4), id: \.self) { bid in
                            if let img = UIImage(contentsOfFile: iconsPath + "/" + bid + ".png") {
                                Image(uiImage: img)
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                } else {
                    Image(systemName: "photo.stack")
                        .frame(width: 60)
                }
                Text(name).lineLimit(1)
                Spacer()
                if selectedID == id {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func selectedName() -> String {
        if selectedID == "builtin-ios6" { return "iOS 6 Theme" }
        if let t = themes.first(where: { ($0["id"] as? String) == selectedID }) {
            return t["name"] as? String ?? selectedID
        }
        return L("None")
    }

    private func reloadManifest() {
        guard let raw = NSArray(contentsOf: manifestURL) as? [[String: Any]] else {
            themes = []
            return
        }
        themes = raw
        if let stored = UserDefaults.standard.string(forKey: "SnowBoardLiteSelectedThemeID"), !stored.isEmpty {
            selectedID = stored
        }
    }

    private func saveManifest(_ list: [[String: Any]]) {
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        (list as NSArray).write(to: manifestURL, atomically: true)
        themes = list
    }

    private func applyTheme() {
        guard !running else { return }
        guard mgr.rcready, mgr.sbProc != nil else {
            status = L("RemoteCall on SpringBoard is not ready.")
            return
        }
        cySyncVarRW(mgr)
        let themeID = selectedID
        UserDefaults.standard.set(themeID, forKey: "SnowBoardLiteSelectedThemeID")
        UserDefaults.standard.set(true, forKey: "SnowBoardLiteEnabled")
        running = true
        status = L("Applying theme…")
        CyanideHomeRuntime.runSpringBoardWithSession(mgr, name: "SnowBoard Lite apply", work: { proc in
            guard UserDefaults.standard.string(forKey: "SnowBoardLiteSelectedThemeID") == themeID,
                  UserDefaults.standard.bool(forKey: "SnowBoardLiteEnabled") else {
                return false
            }
            return cy_sbl_apply(Unmanaged.passUnretained(proc).toOpaque())
        }, completion: { ok in
            running = false
            if ok {
                status = L("Theme applied.")
            } else if let err = mgr.rcLastError, !err.isEmpty {
                status = err
            } else {
                status = L("Theme apply failed. Check the log.")
            }
            mgr.logmsg("[SnowBoard Lite] apply ok=\(ok)")
        })
    }

    private func stopTheme() {
        guard !running else { return }
        guard mgr.rcready, mgr.sbProc != nil else {
            status = L("RemoteCall on SpringBoard is not ready.")
            return
        }
        cySyncVarRW(mgr)
        UserDefaults.standard.set(false, forKey: "SnowBoardLiteEnabled")
        running = true
        status = L("Restoring stock icons…")
        CyanideHomeRuntime.runSpringBoardWithSession(mgr, name: "SnowBoard Lite stop", work: { proc in
            return cy_sbl_stop(Unmanaged.passUnretained(proc).toOpaque())
        }, completion: { ok in
            running = false
            if ok {
                status = L("Stock icons restored.")
            } else if let err = mgr.rcLastError, !err.isEmpty {
                status = err
            } else {
                status = L("Restore failed. Respring may be needed.")
            }
            mgr.logmsg("[SnowBoard Lite] stop ok=\(ok)")
        })
    }

    private func handleImport(_ result: Result<[URL], Error>, archive: Bool) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var errBuf = cyCStringBuffer(512)
            let name = url.lastPathComponent
            let ok: Bool
            if archive {
                ok = url.path.withCString { p in
                    name.withCString { n in
                        cy_sbl_import_archive(p, n, &errBuf, errBuf.count)
                    }
                }
            } else {
                ok = url.path.withCString { p in
                    name.withCString { n in
                        cy_sbl_import_folder(p, n, &errBuf, errBuf.count)
                    }
                }
            }
            if ok {
                reloadManifest()
                selectedID = UserDefaults.standard.string(forKey: "SnowBoardLiteSelectedThemeID") ?? selectedID
                status = L("Theme imported.")
                mgr.logmsg("[SnowBoard Lite] imported \(name)")
            } else {
                status = cyString(from: errBuf)
                mgr.logmsg("[SnowBoard Lite] import failed: \(status)")
            }
        case .failure(let error):
            status = error.localizedDescription
        }
    }

    private func deleteTheme(at index: Int) {
        guard themes.indices.contains(index) else { return }
        let t = themes[index]
        if let path = t["path"] as? String {
            try? FileManager.default.removeItem(atPath: path)
        }
        var list = themes
        let removedID = t["id"] as? String ?? ""
        list.remove(at: index)
        saveManifest(list)
        if selectedID == removedID {
            selectedID = "builtin-ios6"
            UserDefaults.standard.set(selectedID, forKey: "SnowBoardLiteSelectedThemeID")
        }
    }
}
