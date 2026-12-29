//
//  SpringBoardToolsView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//
//  Cyanide's SpringBoard Tools: edit CoreMaterial recipes in SpringBoard's
//  memory through CoreMaterial's override recipe bundle and recipe cache.
//  In memory until the next respring.
//

import SwiftUI
import UIKit

private struct SBMatItemState: Identifiable {
    let id: String
    let title: String
    let icon: String
    let defaultBlur: Double
    let plainTint: Bool
    var mode: Int = 0
    var color: Color = .gray
    var blur: Double = 30
}

struct SpringBoardToolsView: View {
    @ObservedObject var mgr: laramgr
    @State private var items: [SBMatItemState] = []
    @State private var running = false
    @State private var status = ""
    private let configKey = "CYSpringBoardToolsConfig"

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Applying", icon: "checkmark"),
                    footer: Text("Visible = Apple's recipe. Color = tint color and blur radius. Disabled = no material, what's behind shows through. Changes live in SpringBoard memory until respring. This is an in-memory alternative to the file-based SpringBoard Customizer.")) {
                CyanideHomeRunButton(title: "Apply SpringBoard Tools", systemImage: "paintbrush",
                                     disabled: !mgr.rcready || items.isEmpty, running: running) {
                    apply()
                }
                Button {
                    resetAll()
                } label: { Text(L("Reset All to Visible")) }
                .disabled(running)
            }

            ForEach($items) { $item in
                Section(header: HeaderLabel(text: item.title, icon: item.icon)) {
                    Picker("Option", selection: $item.mode) {
                        Text(L("Visible")).tag(0)
                        Text(L("Color")).tag(1)
                        Text(L("Disabled")).tag(2)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if item.mode == 1 {
                        HStack(spacing: 12) {
                            Text(L("Color"))
                            Spacer()
                            Text(colortohex(item.color))
                                .monospaced()
                                .foregroundColor(.secondary)
                            ColorPicker("Color", selection: $item.color)
                                .labelsHidden()
                                .frame(width: 40)
                        }
                        HStack {
                            Text(L("Blur:"))
                            Spacer()
                            Text("\(Int(item.blur))")
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $item.blur, in: 0...100, step: 1)
                    }
                }
            }

            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("SpringBoard Tools")
        .onAppear {
            CyanideHomeRuntime.bootstrap()
            loadItems()
        }
    }

    private func loadItems() {
        guard items.isEmpty else { return }
        let saved = UserDefaults.standard.dictionary(forKey: configKey) as? [String: [String: Any]] ?? [:]
        var list: [SBMatItemState] = []
        if let ptr = ch_sbmat_items() {
            var i = 0
            while i < 32 {
                let entry = ptr[i]
                guard let keyPtr = entry.key else { break }
                let key = String(cString: keyPtr)
                let title = entry.title.map { String(cString: $0) } ?? key
                let icon = entry.icon.map { String(cString: $0) } ?? "paintpalette"
                var state = SBMatItemState(id: key, title: title, icon: icon,
                                           defaultBlur: entry.defaultBlur, plainTint: entry.plainTint)
                state.blur = entry.defaultBlur
                if let cfg = saved[key] {
                    state.mode = (cfg["mode"] as? Int) ?? ((cfg["mode"] as? NSNumber)?.intValue ?? 0)
                    state.blur = (cfg["blur"] as? Double) ?? ((cfg["blur"] as? NSNumber)?.doubleValue ?? entry.defaultBlur)
                    if let rgba = cfg["color"] as? [Double], rgba.count == 4 {
                        state.color = Color(.sRGB, red: rgba[0], green: rgba[1], blue: rgba[2], opacity: rgba[3])
                    }
                }
                list.append(state)
                i += 1
            }
        }
        items = list
    }

    private func resetAll() {
        for idx in items.indices {
            items[idx].mode = 0
        }
        UserDefaults.standard.removeObject(forKey: configKey)
        status = L("Reset to Visible. Tap Apply to restore Apple's recipes.")
    }

    private func apply() {
        var dict: [String: [String: Any]] = [:]
        for item in items {
            var rgba: [Double] = [0.5, 0.5, 0.5, 0.5]
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(item.color).getRed(&r, green: &g, blue: &b, alpha: &a)
            rgba = [Double(r), Double(g), Double(b), Double(a)]
            dict[item.id] = ["mode": item.mode, "color": rgba, "blur": item.blur]
        }
        UserDefaults.standard.set(dict, forKey: configKey)
        running = true
        status = L("Applying SpringBoard Tools…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "SpringBoard Tools") {
            var why = [CChar](repeating: 0, count: 512)
            let ok = ch_sbmat_apply_saved(&why, why.count)
            if !ok {
                let msg = String(cString: why)
                if !msg.isEmpty { DispatchQueue.main.async { self.status = msg } }
            }
            return ok
        } completion: { ok in
            running = false
            if ok { status = L("SpringBoard Tools applied. Respring to restore Apple's recipes.") }
        }
    }
}
