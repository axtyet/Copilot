//
//  CylinderPrefs.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Cylinder preference model: enabled, randomized, ordered selected effects
//  (effect/effectFolder dicts matching Cylinder's prefs), formulas and
//  selected formula. Stored in lara's UserDefaults; exports the classic
//  com.ryannair05.cylinder plist dictionary for a future in-SpringBoard runtime.
//

import Foundation
import Combine

final class CylinderPrefs: ObservableObject {
    @Published var enabled: Bool = true { didSet { save() } }
    @Published var randomized: Bool = false { didSet { save() } }
    @Published var selected: [[String: String]] = [] { didSet { save() } }
    @Published var formulas: [String: [[String: String]]] = [:] { didSet { save() } }
    @Published var selectedFormula: String? { didSet { save() } }

    private enum Keys {
        static let enabled = "cylinder_enabled"
        static let randomized = "cylinder_randomized"
        static let selected = "cylinder_effect"
        static let formulas = "cylinder_formula"
        static let selectedFormula = "cylinder_selectedFormula"
    }

    private var loading = true

    init() {
        let d = UserDefaults.standard
        if d.object(forKey: Keys.enabled) != nil { enabled = d.bool(forKey: Keys.enabled) }
        randomized = d.bool(forKey: Keys.randomized)
        selected = Self.normalizeRefs(d.array(forKey: Keys.selected))
        if let dict = d.dictionary(forKey: Keys.formulas) {
            var parsed: [String: [[String: String]]] = [:]
            for (name, value) in dict {
                let refs = Self.normalizeRefs(value)
                if !refs.isEmpty { parsed[name] = refs }
            }
            formulas = parsed
        }
        selectedFormula = d.string(forKey: Keys.selectedFormula)
        loading = false
    }

    private static func normalizeRefs(_ raw: Any?) -> [[String: String]] {
        guard let rows = raw as? [Any] else { return [] }
        var out: [[String: String]] = []
        for item in rows {
            guard let dict = item as? [String: Any],
                  let name = dict["effect"] as? String, !name.isEmpty,
                  let folder = dict["effectFolder"] as? String, !folder.isEmpty else { continue }
            out.append(["effect": name, "effectFolder": folder])
        }
        return out
    }

    private func save() {
        if loading { return }
        let d = UserDefaults.standard
        d.set(enabled, forKey: Keys.enabled)
        d.set(randomized, forKey: Keys.randomized)
        d.set(selected, forKey: Keys.selected)
        d.set(formulas, forKey: Keys.formulas)
        if let selectedFormula { d.set(selectedFormula, forKey: Keys.selectedFormula) }
        else { d.removeObject(forKey: Keys.selectedFormula) }
    }

    func isSelected(_ effect: CylinderEffect) -> Bool {
        selectionIndex(effect) != nil
    }

    func selectionIndex(_ effect: CylinderEffect) -> Int? {
        selected.firstIndex { $0["effect"] == effect.name && $0["effectFolder"] == effect.folder }
    }

    func toggle(_ effect: CylinderEffect) {
        if let idx = selectionIndex(effect) {
            selected.remove(at: idx)
        } else {
            selected.append(["effect": effect.name, "effectFolder": effect.folder])
        }
        selectedFormula = nil
    }

    func clearSelection() {
        selected = []
        selectedFormula = nil
    }

    var selectedSummary: String {
        if selected.isEmpty { return "None" }
        return selected.map { "\($0["effect"] ?? "?") (\($0["effectFolder"] ?? "?"))" }.joined(separator: ", ")
    }

    func createFormula(named name: String) {
        formulas[name] = selected
        selectedFormula = name
    }

    func applyFormula(named name: String) {
        guard let effects = formulas[name] else { return }
        selected = effects
        selectedFormula = name
    }

    func deleteFormula(named name: String) {
        formulas.removeValue(forKey: name)
        if selectedFormula == name { selectedFormula = nil }
    }

    /// Classic Cylinder prefs keys (com.ryannair05.cylinder).
    func springBoardDictionary() -> [String: Any] {
        var out: [String: Any] = [
            "enabled": enabled,
            "randomized": randomized,
            "effect": selected,
            "formula": formulas,
        ]
        if let selectedFormula { out["selectedFormula"] = selectedFormula }
        return out
    }

    func springBoardPlistData() -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: springBoardDictionary(),
                                            format: .binary, options: 0)
    }
}
