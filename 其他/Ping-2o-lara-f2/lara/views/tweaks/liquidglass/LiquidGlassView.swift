//
//  LGView.swift
//  lara
//
//  Created by jurre111 on 24.04.26.
//

// Credits to leminlimez and Duy Tran for most of the code
// thank you lunginspector for the rewrite

import SwiftUI

struct LiquidGlassView: View {
    @EnvironmentObject private var mgr: laramgr
    
    @State private var gpCurrentDict: NSMutableDictionary = NSMutableDictionary()
    @State private var trueBool: Bool = true
    
    @State private var dumbassToggleThatMakesTheViewUpdate: Bool = false
    
    var body: some View {
        NavigationStack {
            List {
                Section(header: HeaderLabel(text: "Applying", icon: "checkmark")) {
                    Button("Apply Tweaks", action: { applyLiquidGlass() })
                    Button("Reset Tweaks", action: { restoreLiquidGlass() })
                }
                
                Section(header: HeaderLabel(text: "Preview", icon: "eye")) {
                    LiquidGlassPreview(lgDisabled: gpKeyBinding("com.apple.SwiftUI.DisableSolarium"), lgFallback: gpKeyBinding("SolariumForceFallback"))
                        .listRowInsets(EdgeInsets())
                }
                
                Section(header: HeaderLabel(text: "User Interface", icon: "iphone"), footer: Text("Solarium Fallback - This will give all liquid glass elements a gray background.\n\nDisable Liquid Glass - This will actually disable liquid glass, reverting back to the iOS 18 UI, with some major visual bugs (especially in the Control Center) on iOS 27. Use Safe Solarium Disable below instead.")) {
                    Toggle("Enable Solarium Fallback", isOn: gpKeyBinding("SolariumForceFallback"))
                    Toggle("Disable Liquid Glass", isOn: gpKeyBinding("com.apple.SwiftUI.DisableSolarium"))
                }
                
                Section(header: HeaderLabel(text: "Safe Solarium Disable", icon: "shield.lefthalf.filled"), footer: Text("A softer disabler for iOS 27: enables the frosted gray fallback, removes specular highlights, outer refraction, glass shadows, glass buttons and Lock Screen glass, and leaves the aggressive Disable Liquid Glass key off so Control Center stays usable. Respring to apply; use Reset Tweaks or Undo Safe Mode Keys to revert.")) {
                    Button {
                        disableSolariumSafely()
                    } label: {
                        Label("Disable Solarium (Safe Mode)", systemImage: "shield.checkered")
                    }
                    Button {
                        undoSafeSolarium()
                    } label: {
                        Label("Undo Safe Mode Keys", systemImage: "arrow.uturn.backward")
                    }
                }
                
                Section(header: HeaderLabel(text: "Liquid Glass", icon: "square.on.square.intersection.dashed")) {
                    Toggle("Disable Specular Motion", isOn: gpKeyBinding("SBDisableSpecularEverywhereUsingLSSAssertion"))
                    Toggle("Disable All Specular Highlights", isOn: gpKeyBinding("SBDisableSpecularEverywhere"))
                    Toggle("Disable Outer Refraction", isOn: gpKeyBinding("SolariumDisableOuterRefraction"))
                    Toggle("Disable Solarium HDR", isOn: gpKeyBinding("SolariumAllowHDR", default: true, enable: false))
                    Toggle("Remove Clear Glass Drop Shadows", isOn: gpKeyBinding("SBExcludeAllClearGlassShadows"))
                    Toggle("Remove Search Field Shadow", isOn: gpKeyBinding("SBExcludeSearchShadow"))
                }
                
                Section(header: HeaderLabel(text: "Visibility", icon: "loupe")) {
                    Toggle("Ignore Liquid Glass App Build Check", isOn: gpKeyBinding("com.apple.SwiftUI.IgnoreSolariumLinkedOnCheck"))
                    Toggle("Override Developer Opt-Out", isOn: gpKeyBinding("com.apple.SwiftUI.IgnoreSolariumOptOut"))
                    Toggle("Ignore Hardware Check", isOn: gpKeyBinding("com.apple.SwiftUI.IgnoreSolariumHardwareCheck"))
                    Toggle("Frosted Gray Fallback (iOS 27)", isOn: gpKeyBinding("UISolariumForceFallback"))
                    Toggle("Disable Liquid Glass on LS Clock", isOn: gpKeyBinding("SBDisallowGlassTime"))
                    Toggle("Disable Liquid Glass on Dock", isOn: gpKeyBinding("SBDisableGlassDock"))
                    Toggle("Disable Glass Buttons", isOn: gpKeyBinding("SBDisallowGlassButtons"))
                    Toggle("Disable Glass on Lock Screen", isOn: gpKeyBinding("SBDisallowGlassLockScreen"))
                }
            }
            .navigationTitle("Liquid Glass")
            .onAppear {
                loadGPData()
            }
        }
    }
    
    // MARK: file loading functions. root you said that making my comments uppercase sounds like i'm vibecoding so this will all be lowercase from now on.
    private func loadGPData() {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let gpSavedURL = docsDir.appendingPathComponent("SavedGlobalPrefs.plist")
        let path = PrefDomain.globalPreferences.path
        let gpCurrentURL = URL(fileURLWithPath: path)
        
        do {
            if !FileManager.default.fileExists(atPath: gpSavedURL.path) {
                try FileManager.default.copyItem(at: gpCurrentURL, to: gpSavedURL)
            }
            chmod(gpSavedURL.path, 0o644)
            
            gpCurrentDict = try NSMutableDictionary(contentsOf: gpCurrentURL, error: ())
        } catch {
            Alertinator.shared.alert(title: "Failed to load Global Preferences data!", body: "Please restart the app and try again.")
        }
    }
    
    // MARK: applying/reloading functions
    private var safeSolariumKeys: [String] {
        [
            "UISolariumForceFallback",
            "SolariumForceFallback",
            "SBExcludeAllClearGlassShadows",
            "SBExcludeSearchShadow",
            "SBDisableSpecularEverywhere",
            "SBDisableSpecularEverywhereUsingLSSAssertion",
            "SolariumDisableOuterRefraction",
            "SBDisallowGlassButtons",
            "SBDisallowGlassLockScreen",
        ]
    }

    func applyLiquidGlass() {
        writeGPDict(
            title: "Successfully applied Liquid Glass Tweaks!",
            body: "Respring to see changes (reboot if a toggle does not stick).",
            offerRespring: true
        )
    }

    func disableSolariumSafely() {
        for key in safeSolariumKeys {
            gpCurrentDict[key] = true
        }
        // Keep the aggressive iOS 18 revert off: it is the key that breaks
        // Control Center and other surfaces on iOS 27.
        gpCurrentDict.removeObject(forKey: "com.apple.SwiftUI.DisableSolarium")
        dumbassToggleThatMakesTheViewUpdate.toggle()
        writeGPDict(
            title: "Safe Solarium Disable Applied",
            body: "The frosted fallback and glass effect reductions are set. Respring to see changes; use Reset Tweaks or Undo Safe Mode Keys if anything looks wrong.",
            offerRespring: true
        )
    }

    func undoSafeSolarium() {
        for key in safeSolariumKeys {
            gpCurrentDict.removeObject(forKey: key)
        }
        dumbassToggleThatMakesTheViewUpdate.toggle()
        writeGPDict(
            title: "Safe Solarium Keys Removed",
            body: "The safe-mode keys were removed. Respring to see changes.",
            offerRespring: true
        )
    }

    private func writeGPDict(title: String, body: String, offerRespring: Bool) {
        do {
            let path = PrefDomain.globalPreferences.path
            PreferenceStore.shared.flushPreferencesDaemon(for: .globalPreferences)
            let gpData = try verifyPlist(gpCurrentDict, targetPath: path)
            let result = mgr.lara_overwritefile(target: path, data: gpData)
            if result.ok {
                PreferenceStore.shared.flushPreferencesDaemon(for: .globalPreferences)
                lara_flush_cfprefsd()
                if offerRespring {
                    Alertinator.shared.alert(title: title, body: body, actionLabel: "Respring", action: { mgr.respring() })
                } else {
                    Alertinator.shared.alert(title: title, body: body)
                }
            } else {
                throw "Overwrite failed: \(result.message)"
            }
        } catch {
            Alertinator.shared.alert(title: "Failed to write Global Preferences!", body: "\(error)")
        }
    }
    
    func restoreLiquidGlass() {
        do {
            let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let gpSavedURL = docsDir.appendingPathComponent("SavedGlobalPrefs.plist")
            let path = PrefDomain.globalPreferences.path
            
            if FileManager.default.fileExists(atPath: gpSavedURL.path) {
                let restored = try NSMutableDictionary(contentsOf: gpSavedURL, error: ())
                let gpData = try verifyPlist(restored, targetPath: path)
                PreferenceStore.shared.flushPreferencesDaemon(for: .globalPreferences)
                let result = mgr.lara_overwritefile(target: path, data: gpData)
                if !result.ok {
                    throw "Overwrite failed: \(result.message)"
                }
                PreferenceStore.shared.flushPreferencesDaemon(for: .globalPreferences)
                lara_flush_cfprefsd()
                gpCurrentDict = restored
                Alertinator.shared.alert(title: "Restored Liquid Glass Tweaks!", body: "Respring to see changes.", actionLabel: "Respring", action: { mgr.respring() })
            } else {
                throw "No Global Prefs file found!"
            }
        } catch {
            Alertinator.shared.alert(title: "Failed to restore Liquid Glass!", body: "\(error)")
        }
    }
    
    // MARK: bindings
    private func gpKeyBinding<T: Equatable>(_ key: String, type: T.Type = Bool.self, default: T? = false, enable: T? = true) -> Binding<Bool> {
        return Binding(get: {
            _ = dumbassToggleThatMakesTheViewUpdate
            if let enable, let value = gpCurrentDict[key] as? T {
                return value == enable
            }
            return false
        }, set: { enabled in
            dumbassToggleThatMakesTheViewUpdate.toggle()
            if enabled, let enable {
                gpCurrentDict[key] = enable
            } else {
                gpCurrentDict.removeObject(forKey: key)
            }
        })
    }
}

#Preview {
    LiquidGlassView()
}
