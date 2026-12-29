//
//  PreferenceTweak.swift
//  lara
//
//  Catalog entry and shared model for preference-backed tweak screens.
//

import Foundation
import Combine
import SwiftUI

struct PreferenceSliderSpec {
    let minValue: Double
    let maxValue: Double
    let step: Double
    let defaultValue: Double
    let unit: String
}

struct PreferenceCompanionWrite {
    let domain: PrefDomain
    let key: String
    let value: Any
}

struct PreferenceTweak: Identifiable {
    let id: String
    let key: String
    let domains: [PrefDomain]
    let group: String
    let title: String
    let detail: String
    let onValue: Any?
    let companionKeys: [String]
    let companionWrites: [PreferenceCompanionWrite]
    let slider: PreferenceSliderSpec?
    let minOSMajor: Int?
    let exclusiveKey: String?
    let note: String?

    init(
        group: String,
        key: String,
        domain: PrefDomain = .globalPreferences,
        mirrors: [PrefDomain] = [],
        title: String,
        detail: String,
        onValue: Any? = nil,
        companionKeys: [String] = [],
        companionWrites: [PreferenceCompanionWrite] = [],
        slider: PreferenceSliderSpec? = nil,
        minOSMajor: Int? = nil,
        exclusiveKey: String? = nil,
        note: String? = nil
    ) {
        self.id = "\(domain.rawValue)|\(key)"
        self.key = key
        self.domains = [domain] + mirrors
        self.group = group
        self.title = title
        self.detail = detail
        self.onValue = onValue
        self.companionKeys = companionKeys
        self.companionWrites = companionWrites
        self.slider = slider
        self.minOSMajor = minOSMajor
        self.exclusiveKey = exclusiveKey
        self.note = note
    }

    var isAvailable: Bool {
        guard let minOSMajor else { return true }
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= minOSMajor
    }
}

final class PreferenceTweaksModel: ObservableObject {
    let catalog: [PreferenceTweak]
    let domains: Set<PrefDomain>
    private let mgr: laramgr
    private let store = PreferenceStore.shared

    @Published var state: [String: Bool] = [:]
    @Published var sliderValues: [String: Double] = [:]
    @Published var loaded = false
    @Published var loading = false
    @Published var busy = false
    @Published var hasBackup = false
    @Published var status: String?
    @Published var showResult = false
    @Published var resultWantsRespring = false
    @Published var resultNeedsReboot = false

    private var baseline: [String: Bool] = [:]
    private var baselineSliderValues: [String: Double] = [:]

    init(catalog: [PreferenceTweak], domains: Set<PrefDomain>, mgr: laramgr) {
        self.catalog = catalog
        self.domains = domains
        self.mgr = mgr
    }

    var available: [PreferenceTweak] {
        catalog.filter { $0.isAvailable && domains.contains($0.domains[0]) }
    }

    var groups: [String] {
        var seen = Set<String>()
        return available.compactMap { seen.insert($0.group).inserted ? $0.group : nil }
    }

    func tweaks(in group: String) -> [PreferenceTweak] {
        available.filter { $0.group == group }
    }

    var isDirty: Bool {
        available.contains { tweak in
            if state[tweak.id] != baseline[tweak.id] { return true }
            if let spec = tweak.slider, state[tweak.id] == true {
                let current = sliderValues[tweak.id] ?? spec.defaultValue
                let base = baselineSliderValues[tweak.id] ?? spec.defaultValue
                return abs(current - base) > 0.0001
            }
            return false
        }
    }

    private static func matches(_ tweak: PreferenceTweak, in dict: [String: Any]) -> Bool {
        guard let value = dict[tweak.key] else { return false }
        if let onValue = tweak.onValue {
            if let expectedBool = onValue as? Bool {
                return (value as? Bool) == expectedBool
            }
            if let expectedInt = onValue as? Int {
                if let number = value as? NSNumber {
                    return number.intValue == expectedInt
                }
                return false
            }
            return true
        }
        return (value as? Bool) ?? false
    }

    func load(force: Bool = false) {
        guard !loading else { return }
        guard force || !loaded else { return }
        guard mgr.sbxready || mgr.vfsready else { return }

        loading = true
        let availableTweaks = available
        let domainsToRead = domains
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var dicts: [PrefDomain: [String: Any]] = [:]
            for domain in domainsToRead {
                dicts[domain] = self.store.dictionary(for: domain, mgr: self.mgr)
            }

            var snapshot: [String: Bool] = [:]
            var sliders: [String: Double] = [:]
            for tweak in availableTweaks {
                let primary = tweak.domains[0]
                let dict = dicts[primary] ?? [:]
                if let spec = tweak.slider {
                    if let number = dict[tweak.key] as? NSNumber {
                        snapshot[tweak.id] = true
                        sliders[tweak.id] = min(max(number.doubleValue, spec.minValue), spec.maxValue)
                    } else {
                        snapshot[tweak.id] = false
                        sliders[tweak.id] = spec.defaultValue
                    }
                } else {
                    snapshot[tweak.id] = Self.matches(tweak, in: dict)
                }
            }
            let backup = self.store.hasBackup(domains: domainsToRead)

            DispatchQueue.main.async {
                self.state = snapshot
                self.baseline = snapshot
                self.sliderValues = sliders
                self.baselineSliderValues = sliders
                self.hasBackup = backup
                self.loaded = true
                self.loading = false
            }
        }
    }

    func set(_ tweak: PreferenceTweak, enabled: Bool) {
        state[tweak.id] = enabled
        if enabled, let spec = tweak.slider, sliderValues[tweak.id] == nil {
            sliderValues[tweak.id] = spec.defaultValue
        }
        if enabled, let exclusive = tweak.exclusiveKey,
           let other = catalog.first(where: {
               $0.key == exclusive && $0.domains[0] == tweak.domains[0]
           }) {
            state[other.id] = false
        }
    }

    func binding(for tweak: PreferenceTweak) -> Binding<Bool> {
        Binding(
            get: { self.state[tweak.id] ?? false },
            set: { self.set(tweak, enabled: $0) }
        )
    }

    func sliderBinding(for tweak: PreferenceTweak) -> Binding<Double> {
        let spec = tweak.slider ?? PreferenceSliderSpec(
            minValue: 0,
            maxValue: 1,
            step: 0.01,
            defaultValue: 0,
            unit: ""
        )
        return Binding(
            get: { self.sliderValues[tweak.id] ?? spec.defaultValue },
            set: { newValue in
                self.sliderValues[tweak.id] = min(max(newValue, spec.minValue), spec.maxValue)
            }
        )
    }

    func apply(respringOnApply: Bool) {
        guard !busy else { return }
        guard mgr.sbxready || mgr.vfsready else {
            status = "Run the exploit and initialize VFS or Sandbox escape first."
            resultWantsRespring = false
            showResult = true
            return
        }

        let availableTweaks = available
        let desired = state
        let desiredSliders = sliderValues
        let changed = availableTweaks.filter { tweak in
            if desired[tweak.id] != baseline[tweak.id] { return true }
            if let spec = tweak.slider, desired[tweak.id] == true {
                let current = desiredSliders[tweak.id] ?? spec.defaultValue
                let base = baselineSliderValues[tweak.id] ?? spec.defaultValue
                return abs(current - base) > 0.0001
            }
            return false
        }
        guard !changed.isEmpty else { return }

        busy = true
        let allowedDomains = domains

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            var perDomain: [PrefDomain: [String: Any?]] = [:]
            func stage(_ value: Any?, key: String, domain: PrefDomain) {
                perDomain[domain, default: [:]].updateValue(value, forKey: key)
            }

            for tweak in changed {
                let isOn = desired[tweak.id] ?? false
                let value: Any?
                if let spec = tweak.slider {
                    if isOn {
                        let raw = min(max(desiredSliders[tweak.id] ?? spec.defaultValue, spec.minValue), spec.maxValue)
                        value = NSNumber(value: raw)
                    } else {
                        value = nil
                    }
                } else {
                    value = isOn ? (tweak.onValue ?? true) : nil
                }

                for domain in tweak.domains where allowedDomains.contains(domain) {
                    stage(value, key: tweak.key, domain: domain)
                    for companion in tweak.companionKeys {
                        stage(isOn ? true : nil, key: companion, domain: domain)
                    }
                    if isOn, let exclusive = tweak.exclusiveKey,
                       let other = self.catalog.first(where: {
                           $0.key == exclusive && $0.domains[0] == tweak.domains[0]
                       }) {
                        stage(nil, key: other.key, domain: domain)
                        for companion in other.companionKeys {
                            stage(nil, key: companion, domain: domain)
                        }
                    }
                }
                for companion in tweak.companionWrites where allowedDomains.contains(companion.domain) {
                    stage(isOn ? companion.value : nil, key: companion.key, domain: companion.domain)
                }
            }

            var failures: [String] = []
            var warnings: [String] = []
            var touched = Set<PrefDomain>()
            for domain in perDomain.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard let changes = perDomain[domain], !changes.isEmpty else { continue }
                let result = self.store.write(
                    changes: changes,
                    to: domain,
                    mgr: self.mgr,
                    saveOriginals: true
                )
                if result.ok {
                    touched.insert(domain)
                } else if domain == .springboard {
                    // SpringBoard's own plist is only a mirror of the global
                    // keys; a failed mirror should not discard the primary write.
                    warnings.append("\(domain.rawValue): \(result.message)")
                } else {
                    failures.append("\(domain.rawValue): \(result.message)")
                }
            }

            let backup = self.store.hasBackup(domains: self.domains)

            DispatchQueue.main.async {
                self.busy = false
                self.hasBackup = backup
                if failures.isEmpty {
                    self.baseline = desired
                    self.baselineSliderValues = desiredSliders
                    self.resultNeedsReboot = touched.contains { $0.requiresReboot }
                    self.resultWantsRespring = touched.contains { $0.needsRespring } && respringOnApply && !self.resultNeedsReboot
                    var message = self.successMessage(for: touched)
                    if !warnings.isEmpty {
                        message += "\n\nSome SpringBoard mirror keys could not be written:\n" + warnings.joined(separator: "\n")
                    }
                    self.status = message
                    self.showResult = true
                } else {
                    self.resultNeedsReboot = false
                    self.resultWantsRespring = false
                    self.status = "Some changes failed:\n" + failures.joined(separator: "\n")
                    self.showResult = true
                    self.load(force: true)
                }
            }
        }
    }

    private func successMessage(for domains: Set<PrefDomain>) -> String {
        if domains.contains(where: { $0.requiresReboot }) {
            return "Changes written. Reboot the device to apply feature flags and UIKit animation overrides; they are cached at boot."
        }
        if !domains.isEmpty && domains.allSatisfy({ $0 == .camera }) {
            return "Camera preferences saved. Force-quit and reopen Camera to apply."
        }
        if !domains.isEmpty && domains.allSatisfy({ $0 == .safari }) {
            return "Safari preferences saved. Force-quit and reopen Safari to apply."
        }
        if domains.contains(where: { $0.needsRespring }) {
            return "Changes written. Respring to apply SpringBoard changes; reboot if a tweak does not stick."
        }
        return "Changes written. A restart or reboot may be needed for them to take effect."
    }

    func restore() {
        guard !busy else { return }
        guard mgr.sbxready || mgr.vfsready else {
            status = "Run the exploit and initialize VFS or Sandbox escape first."
            resultWantsRespring = false
            showResult = true
            return
        }
        guard store.hasBackup(domains: domains) else {
            status = "No saved preferences to restore."
            resultWantsRespring = false
            showResult = true
            return
        }

        busy = true
        let domainsToRestore = domains
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.store.restore(domains: domainsToRestore, mgr: self.mgr)
            let backup = self.store.hasBackup(domains: domainsToRestore)

            DispatchQueue.main.async {
                self.busy = false
                self.hasBackup = backup
                let touched = result.touchedDomains
                self.resultNeedsReboot = result.ok && touched.contains { $0.requiresReboot }
                self.resultWantsRespring = result.ok && touched.contains { $0.needsRespring } && !self.resultNeedsReboot
                var message = result.message
                if result.ok && self.resultNeedsReboot {
                    message += " Reboot to apply feature flags and UIKit animation overrides."
                }
                self.status = message
                self.showResult = true
                self.load(force: true)
            }
        }
    }
}
