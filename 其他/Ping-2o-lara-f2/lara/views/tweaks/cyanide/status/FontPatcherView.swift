//
//  FontPatcherView.swift
//  lara — Experimental: on-device font adaptation + overwrite targets.
//  Adds Cyanide's on-device font patcher (font_patcher.m, AGPL-3.0) and
//  extra targets (Lock Screen clock) on top of lara's FontPicker.
//

import SwiftUI
import UniformTypeIdentifiers

struct FontPatcherView: View {
    @ObservedObject var mgr: laramgr
    @State private var targetIndex = 0
    @State private var fonts: [URL] = []
    @State private var selectedFont: URL?
    @State private var status = ""
    @State private var working = false
    @State private var showImporter = false

    private let targets: [(name: String, path: String)] = [
        ("System Font", "/System/Library/Fonts/Core/SFUI.ttf"),
        ("Italic", "/System/Library/Fonts/Core/SFUIItalic.ttf"),
        ("Monospaced", "/System/Library/Fonts/Core/SFUIMono.ttf"),
        ("Lock Screen Clock", "/System/Library/Fonts/Core/ADTNumeric.ttc")
    ]

    private var fm: FileManager { FileManager.default }
    private var docs: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var fontsDir: URL { docs.appendingPathComponent("Fonts", isDirectory: true) }
    private var originalsDir: URL { fontsDir.appendingPathComponent("Originals", isDirectory: true) }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Target"), icon: "textformat")) {
                Picker(L("Target"), selection: $targetIndex) {
                    ForEach(targets.indices, id: \.self) { i in
                        Text(L(targets[i].name)).tag(i)
                    }
                }
                HStack {
                    Text(L("Path"))
                    Spacer()
                    Text((targets[targetIndex].path as NSString).lastPathComponent)
                        .foregroundColor(.secondary).monospaced()
                }
            }

            Section(header: HeaderLabel(text: L("Fonts"), icon: "textformat.alt")) {
                if fonts.isEmpty {
                    Text(L("Import a .ttf, .otf or .ttc font.")).foregroundColor(.secondary)
                }
                ForEach(fonts, id: \.self) { url in
                    Button {
                        selectedFont = url
                    } label: {
                        HStack {
                            Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                            Spacer()
                            if selectedFont == url {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                }
                Button {
                    showImporter = true
                } label: {
                    Label(L("Import Font"), systemImage: "square.and.arrow.down")
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    apply()
                } label: {
                    if working {
                        HStack { Text(L("Working…")); Spacer(); ProgressView() }
                    } else {
                        Label(L("Patch & Apply Font"), systemImage: "paintbrush")
                    }
                }
                .disabled(working || selectedFont == nil || !(mgr.sbxready || mgr.vfsready))
                Button(role: .destructive) {
                    restore()
                } label: {
                    Label(L("Restore Original Font"), systemImage: "arrow.counterclockwise")
                }
                .disabled(working || !(mgr.sbxready || mgr.vfsready))
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(footer: Text(L("Adapts a normal font to the system font's weight axes (and each Lock Screen clock face for the collection) before overwriting. The original is backed up in Documents/Fonts/Originals. Respring to apply."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Font Patcher")
        .onAppear {
            cySyncVarRW(mgr)
            refreshFonts()
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [
            UTType(filenameExtension: "ttf") ?? .data,
            UTType(filenameExtension: "otf") ?? .data,
            UTType(filenameExtension: "ttc") ?? .data
        ], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try? fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
                let dest = fontsDir.appendingPathComponent(url.lastPathComponent)
                try? fm.removeItem(at: dest)
                if (try? fm.copyItem(at: url, to: dest)) != nil {
                    refreshFonts()
                    selectedFont = dest
                }
            }
        }
    }

    private func refreshFonts() {
        let files = (try? fm.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil)) ?? []
        fonts = files.filter { ["ttf", "otf", "ttc"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if selectedFont == nil { selectedFont = fonts.first }
    }

    private func readFile(_ path: String) -> Data? {
        if let d = try? Data(contentsOf: URL(fileURLWithPath: path)) { return d }
        if mgr.vfsready { return mgr.vfsread(path: path, maxSize: 32 * 1024 * 1024) }
        return nil
    }

    private func apply() {
        guard let font = selectedFont else { return }
        guard mgr.sbxready || mgr.vfsready else {
            status = L("SBX/VFS is not ready.")
            return
        }
        let target = targets[targetIndex]
        if FontOverwriteSafety.isBlockedTarget(target.path) {
            status = L("Emoji/system-critical fonts are protected and cannot be overwritten.")
            mgr.logmsg("[FontPatcher] refused protected target \(target.path)")
            return
        }
        if let why = FontOverwriteSafety.validateSourceFont(font) {
            status = why
            mgr.logmsg("[FontPatcher] invalid source font: \(why)")
            return
        }
        working = true
        status = L("Adapting font…")
        DispatchQueue.global(qos: .userInitiated).async {
            var outBuf = cyCStringBuffer(1024)
            var noteBuf = cyCStringBuffer(512)
            let adapted = target.path.withCString { tp in
                font.path.withCString { sp in
                    cy_fontpatch_adapt_file(tp, sp, &outBuf, outBuf.count, &noteBuf, noteBuf.count)
                }
            }
            guard adapted else {
                let msg = cyString(from: noteBuf)
                DispatchQueue.main.async {
                    working = false
                    status = msg.isEmpty ? L("Font adaptation failed.") : msg
                    mgr.logmsg("[FontPatcher] adapt failed: \(msg)")
                }
                return
            }
            let outPath = cyString(from: outBuf)
            let note = cyString(from: noteBuf)
            guard let patched = try? Data(contentsOf: URL(fileURLWithPath: outPath)) else {
                DispatchQueue.main.async { working = false; status = L("Could not read patched font.") }
                return
            }
            let original = readFile(target.path)
            if let original, patched.count > original.count {
                try? fm.removeItem(atPath: outPath)
                DispatchQueue.main.async {
                    working = false
                    status = LF("Font is too large (%d > %d bytes).", patched.count, original.count)
                }
                return
            }
            try? fm.createDirectory(at: originalsDir, withIntermediateDirectories: true)
            let backup = originalsDir.appendingPathComponent((target.path as NSString).lastPathComponent)
            if !fm.fileExists(atPath: backup.path), let original {
                try? original.write(to: backup, options: .atomic)
            }
            let res = laramgr.shared.lara_overwritefile(target: target.path, data: patched)
            var ok = res.ok
            if ok, let check = readFile(target.path) {
                let prefixOK = check.count >= patched.count && check.prefix(patched.count) == patched
                let tailOK = check.dropFirst(patched.count).allSatisfy { $0 == 0 }
                ok = prefixOK && tailOK
            }
            try? fm.removeItem(atPath: outPath)
            DispatchQueue.main.async {
                working = false
                if ok {
                    lara_flush_font_caches()
                    status = LF("Applied: %@", note)
                } else {
                    status = L("Overwrite failed: \(res.message)")
                }
                mgr.logmsg("[FontPatcher] target=\(target.name) ok=\(ok) note=\(note)")
            }
        }
    }

    private func restore() {
        let target = targets[targetIndex]
        let backup = originalsDir.appendingPathComponent((target.path as NSString).lastPathComponent)
        guard let data = try? Data(contentsOf: backup) else {
            status = L("No original backup for this target.")
            return
        }
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let res = laramgr.shared.lara_overwritefile(target: target.path, data: data)
            if res.ok { lara_flush_font_caches() }
            DispatchQueue.main.async {
                working = false
                status = res.ok ? L("Original font restored. Respring to apply.") : L("Restore failed: \(res.message)")
                mgr.logmsg("[FontPatcher] restore ok=\(res.ok)")
            }
        }
    }
}
