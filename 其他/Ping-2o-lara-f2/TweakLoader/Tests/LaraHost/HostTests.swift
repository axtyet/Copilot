import Foundation
import TweakCore

// Records the device boundary only. All planning, persistence, ownership and
// compensation run through the production session and host.
@MainActor
final class EffectLog: LaraEffectRunner {
    var target: AnyObject?
    var calls: [LaraEffect] = []
    var failNext: LaraEffect?
    var duringCall: (() async -> Void)?

    func run(_ effect: LaraEffect) async throws {
        calls.append(effect)
        let callback = duringCall
        duringCall = nil
        await callback?()
        if failNext == effect {
            failNext = nil
            throw LoaderError("Device rejected change")
        }
    }

    func expect(_ expected: [LaraEffect]) {
        precondition(calls == expected, "Expected \(expected), got \(calls)")
        calls = []
    }
}

@main
struct HostTests {
    @MainActor static func main() async throws {
        let suite = "LaraHostTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = URL.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try await pluginChecks(defaults, directory.appendingPathComponent("plugins"))
        try await draftAndApplyChecks(defaults, directory.appendingPathComponent("draft"))
        let scale = "ch_layout_home_scale"
        let labels = "ch_sbc_hide_labels"
        let columns = "ch_sbc_cols"
        defaults.set(92.0, forKey: scale)
        defaults.set(true, forKey: labels)

        let log = EffectLog()
        let host = LaraTweakHost(defaults: defaults, runner: log)
        let session = try LoaderSession(host: host, directory: directory)
        try await session.reapply()
        let recipe = try Recipe(id: "test.grid", name: "Grid", author: "Test", summary: "Grid",
                                params: ["@param:slider|columns|Columns|5.0", "@param:slider|scale|Size|1.125"])
        try await session.update {
            try $0.install(.recipe(recipe))
            try $0.install(.theme(.classic(), IconOptions(scale: 1.4, hideLabels: false)))
        }
        precondition(defaults.double(forKey: scale) == 92 && defaults.bool(forKey: labels))
        precondition(defaults.object(forKey: columns) == nil)
        precondition(defaults.object(forKey: "SnowBoardLiteSelectedThemeID") == nil)

        try await session.update { $0.library.enable("example.ink", true) }
        precondition(!host.isAvailable)
        do {
            try await session.update { $0.library.enable("lara.shapes", true) }
            preconditionFailure("Expected rejection without a target")
        } catch {
            precondition(session.applied?.activeIDs == ["example.ink"])
            precondition(defaults.double(forKey: scale) == 92 && defaults.bool(forKey: labels))
            precondition(defaults.object(forKey: LaraTweakHost.Preference.scale.recordKey) == nil)
        }
        log.expect([])
        log.target = NSObject()
        log.duringCall = {
            precondition(session.applying)
            do {
                try await session.reapply()
                preconditionFailure("Overlapping reapply should be rejected")
            } catch {
                precondition(error.localizedDescription.contains("already in progress"))
            }
        }
        log.failNext = .hideLabels(false)
        do {
            try await session.update { $0.library.enable("lara.shapes", true) }
            preconditionFailure("Expected a failed label call")
        } catch {
            precondition(defaults.double(forKey: scale) == 92 && defaults.bool(forKey: labels))
            precondition(session.applied?.activeIDs == ["example.ink"])
        }
        log.expect([.scale(1), .hideLabels(false), .scale(0.92), .hideLabels(true)])
        try await session.update {
            $0.library.enable("lara.shapes", true)
            $0.library.enable(recipe.id, true)
        }
        precondition(defaults.double(forKey: scale) == 113 && defaults.integer(forKey: columns) == 5)
        precondition(defaults.object(forKey: labels) as? Bool == false)

        log.expect([.columns(5), .scale(1.13), .hideLabels(false)])
        try await session.update { try $0.library.set("lara.shapes", .hideLabels, "true") }
        try await session.update { try $0.library.set(recipe.id, .columns, "6") }
        try await session.update {
            try $0.library.set(recipe.id, .columns, "5")
            try $0.library.set("lara.shapes", .hideLabels, "false")
        }
        log.expect([.hideLabels(true), .columns(6), .scale(1.13), .hideLabels(true),
                    .columns(5), .scale(1.13), .hideLabels(false)])
        try await session.update { $0.library.enable("example.ink", false) }
        log.expect([])
        let nextHost = LaraTweakHost(defaults: defaults, runner: log)
        let reopened = try LoaderSession(host: nextHost, directory: directory)
        defaults.set(88.0, forKey: scale)
        try await reopened.reapply()
        log.expect([.columns(5), .hideLabels(false)])
        precondition(defaults.double(forKey: scale) == 88 && nextHost.status[.scale] == .editedElsewhere)
        try await reopened.update {
            try $0.library.set(recipe.id, .scale, "1.2")
            try $0.library.set(recipe.id, .columns, "2")
        }
        precondition(defaults.double(forKey: scale) == 120)
        precondition(defaults.object(forKey: columns) == nil && nextHost.status[.columns] == .outsideRange)
        try await reopened.update { try $0.library.set(recipe.id, .scale, "0.4") }
        precondition(defaults.double(forKey: scale) == 88 && nextHost.status[.scale] == .outsideRange)
        try await reopened.update { $0.library.enable(recipe.id, false) }
        precondition(defaults.double(forKey: scale) == 100)
        try await reopened.update { $0.library.enable("lara.shapes", false) }
        precondition(defaults.double(forKey: scale) == 88 && defaults.bool(forKey: labels))

        log.expect([.columns(4), .scale(1.2), .scale(0.88), .scale(1), .scale(0.88), .hideLabels(true)])
        let gravity = LaraEffect.gravity(.init(magnitude: 1, angle: .pi / 2 + 9 * .pi / 180))
        try await reopened.update { $0.library.enable("lara.gravity", true) }
        let offline = EffectLog()
        let offlineHost = LaraTweakHost(defaults: defaults, runner: offline)
        let offlineSession = try LoaderSession(host: offlineHost, directory: directory)
        do {
            try await offlineSession.update { $0.library.enable("lara.gravity", false) }
            preconditionFailure("Expected a failed Gravity stop while offline")
        } catch {
            precondition(offlineSession.configuration.snapshot.activeIDs.contains("lara.gravity"))
            precondition(offlineSession.applied == nil && !offlineHost.confirmed)
        }
        offline.expect([])
        try await reopened.update { $0.library.enable("lara.gravity", false) }
        log.expect([gravity, .gravity(nil)])

        let selected = "SnowBoardLiteSelectedThemeID"
        let enabled = "SnowBoardLiteEnabled"
        defaults.set("a", forKey: selected)
        let apply = LaraEffect.theme("a", enabled: true)
        let stop = LaraEffect.theme("a", enabled: false)
        defaults.set(true, forKey: enabled)
        do {
            try await reopened.update { $0.deviceThemeID = "a" }
            preconditionFailure("Expected protection of an independently enabled theme")
        } catch {
            precondition(defaults.bool(forKey: enabled))
        }
        log.expect([])
        defaults.removeObject(forKey: enabled)
        log.failNext = apply
        do {
            try await reopened.update { $0.deviceThemeID = "a" }
            preconditionFailure("Expected a failed theme apply")
        } catch {
            precondition(defaults.object(forKey: enabled) == nil && reopened.configuration.deviceThemeID == nil)
        }
        log.expect([apply, stop])
        try await reopened.update { $0.deviceThemeID = "a" }
        precondition(defaults.bool(forKey: enabled))
        let linked = try LoaderSession(host: nextHost, directory: directory)
        try await linked.reapply()
        try await linked.update { $0.deviceThemeID = nil }
        log.expect([apply, apply, stop])
        precondition(defaults.object(forKey: enabled) == nil && defaults.string(forKey: selected) == "a")
        try await reopened.update { $0.deviceThemeID = "a" }
        defaults.set("b", forKey: selected)
        try await reopened.reapply()
        precondition(nextHost.status[.theme] == .editedElsewhere)
        try await reopened.update { $0.deviceThemeID = nil }
        log.expect([apply])
        precondition(defaults.bool(forKey: enabled) && defaults.string(forKey: selected) == "b")
        defaults.removeObject(forKey: enabled)

        // Force a manifest failure after an external edit. Rollback must preserve
        // the real preference, even when it differs from the last snapshot.
        try await reopened.update { $0.library.enable("lara.shapes", true) }
        defaults.set(95.0, forKey: scale)
        try await reopened.reapply()
        log.expect([.scale(1), .hideLabels(false), .hideLabels(false)])
        let manifest = directory.appendingPathComponent("Library.plist")
        try FileManager.default.moveItem(at: manifest, to: directory.appendingPathComponent("backup"))
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        do {
            try await reopened.update { $0.library.enable("lara.shapes", false) }
            preconditionFailure("Expected a failed manifest write")
        } catch {
            precondition(defaults.double(forKey: scale) == 95 && !defaults.bool(forKey: labels))
            precondition(nextHost.status[.scale] == .editedElsewhere)
        }
        log.expect([.hideLabels(true), .hideLabels(false)])
        try await reopened.reapply()
        log.expect([.hideLabels(false)])
        precondition(defaults.double(forKey: scale) == 95)
        do {
            try await reopened.update {
                $0.deviceThemeID = "b"
                $0.library.enable("lara.gravity", true)
            }
            preconditionFailure("Expected manifest failure")
        } catch {
            precondition(defaults.object(forKey: enabled) == nil && nextHost.gravity == nil)
        }
        log.expect([.theme("b", enabled: true), gravity, .theme("b", enabled: false), .gravity(nil)])
        log.duringCall = { defaults.set(80.0, forKey: scale) }
        do {
            try await reopened.update { try $0.library.set("lara.shapes", .scale, "1.2") }
            preconditionFailure("Expected manual edit conflict")
        } catch {
            precondition(defaults.double(forKey: scale) == 80)
        }
        log.expect([.scale(1.2)])
        log.duringCall = { log.target = NSObject() }
        do {
            try await reopened.update { $0.library.enable("lara.shapes", false) }
            preconditionFailure("Expected a replaced target")
        } catch {
            precondition(error.localizedDescription.contains("Rollback incomplete"))
            precondition(!defaults.bool(forKey: labels))
        }
        log.expect([.hideLabels(true)])
        precondition(nextHost.needsRecovery && !nextHost.confirmed)
        print("Lara host checks passed")
    }

    @MainActor static func pluginChecks(_ defaults: UserDefaults, _ directory: URL) async throws {
        let log = EffectLog()
        let host = LaraTweakHost(defaults: defaults, runner: log)
        let session = try LoaderSession(host: host, directory: directory)
        let snow = LaraEffect.snow(.init(flakes: 85, speed: 1, rgb: 0xFFFFFF))
        let bounce = LaraEffect.iconBounce(17)
        let curve = LaraEffect.cylinder(.init(rotation: 90, reverse: false))
        let ids = ["lara.snow", "lara.bounce", "lara.cylinder"]
        for id in ids {
            do {
                try await session.update { $0.library.enable(id, true) }
                preconditionFailure("Expected an offline rejection")
            } catch {
                precondition(session.configuration.snapshot.activeIDs.isEmpty)
            }
        }
        log.expect([])
        log.target = NSObject()
        log.failNext = curve
        do {
            try await session.update { config in ids.forEach { config.library.enable($0, true) } }
            preconditionFailure("Expected a partial apply failure")
        } catch {
            precondition(host.plugins == .init() && !host.needsRecovery)
        }
        log.expect([snow, bounce, curve, .snow(nil), .iconBounce(nil), .cylinder(nil)])
        try await session.update { config in ids.forEach { config.library.enable($0, true) } }
        precondition(host.confirmed && host.name == "Preview + SpringBoard")
        log.expect([snow, bounce, curve])
        try await session.update { try $0.library.set("lara.shapes", .radius, "20") }
        log.expect([])
        try await session.reapply()
        log.expect([snow, bounce, curve])
        // A partial layout change can recreate icon views before the
        // animation steps are reached. Restore those animations too.
        let grid = try Recipe(id: "test.relayout", name: "Grid", author: "Test", summary: "Grid",
                              params: ["@param:slider|columns|Columns|5"])
        log.failNext = .columns(5)
        do {
            try await session.update {
                try $0.library.install(grid)
                $0.library.enable(grid.id, true)
            }
            preconditionFailure("Expected a failed relayout")
        } catch {
            precondition(host.confirmed && !host.needsRecovery)
        }
        log.expect([.columns(5), .columns(4), bounce, curve])
        let customSnow = LaraEffect.snow(.init(flakes: 145, speed: 2.5, rgb: 0x0077AA))
        let customCurve = LaraEffect.cylinder(.init(rotation: 120, reverse: true))
        try await session.update {
            try $0.library.set("lara.snow", .flakes, "145")
            try $0.library.set("lara.snow", .speed, "2.5")
            try $0.library.set("lara.snow", .snowColor, "#0077aa")
            try $0.library.set("lara.bounce", .lift, "22")
            try $0.library.set("lara.cylinder", .rotation, "120")
            try $0.library.set("lara.cylinder", .reverse, "true")
        }
        log.expect([customSnow, .iconBounce(22), customCurve])
        try await session.update { try $0.library.set("lara.bounce", .bounce, "false") }
        try await session.update { try $0.library.set("lara.bounce", .bounce, "true") }
        log.expect([.iconBounce(nil), .iconBounce(22)])

        let override = try Recipe(id: "test.override", name: "Override", author: "Test", summary: "Color",
                                  params: ["@param:color|snowColor|Color|#00FF00"])
        try await session.update {
            try $0.library.install(override)
            $0.library.enable(override.id, true)
        }
        try await session.update { $0.library.enable(override.id, false) }
        log.expect([.snow(.init(flakes: 145, speed: 2.5, rgb: 0x00FF00)), customSnow])

        let offline = LaraTweakHost(defaults: defaults, runner: EffectLog())
        let reopened = try LoaderSession(host: offline, directory: directory)
        precondition(!offline.confirmed && offline.plugins == host.plugins)
        do {
            try await reopened.update { config in ids.forEach { config.library.enable($0, false) } }
            preconditionFailure("Expected offline removal to fail")
        } catch {
            precondition(reopened.configuration.snapshot.activeIDs.count == 3)
        }

        log.failNext = .iconBounce(nil)
        do {
            try await session.update { config in ids.forEach { config.library.enable($0, false) } }
            preconditionFailure("Expected removal rollback")
        } catch {
            precondition(host.confirmed && host.plugins == offline.plugins)
        }
        log.expect([.snow(nil), .iconBounce(nil), customSnow, .iconBounce(22)])
        let manifest = directory.appendingPathComponent("Library.plist")
        let backup = directory.appendingPathComponent("original")
        try FileManager.default.moveItem(at: manifest, to: backup)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        do {
            try await session.update { config in ids.forEach { config.library.enable($0, false) } }
            preconditionFailure("Expected a failed save")
        } catch {
            precondition(host.plugins == offline.plugins && host.confirmed)
            precondition(LaraTweakHost(defaults: defaults, runner: log).plugins == host.plugins)
        }
        log.expect([.snow(nil), .iconBounce(nil), .cylinder(nil), customSnow, .iconBounce(22), customCurve])
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.moveItem(at: backup, to: manifest)
        try await session.update { config in ids.forEach { config.library.enable($0, false) } }
        log.expect([.snow(nil), .iconBounce(nil), .cylinder(nil)])
        precondition(LaraTweakHost(defaults: defaults, runner: log).plugins == .init())

        // A replaced target cannot receive the compensating remove. Keep
        // that cleanup pending even though the saved recipe is disabled.
        log.duringCall = { log.target = NSObject() }
        do {
            try await session.update { $0.library.enable("lara.snow", true) }
            preconditionFailure("Expected an interrupted plugin apply")
        } catch {
            precondition(host.needsRecovery && !host.confirmed)
        }
        log.expect([customSnow])
        let recovery = LaraTweakHost(defaults: defaults, runner: log)
        precondition(recovery.needsRecovery)
        try await recovery.reapply(session.configuration.snapshot)
        log.expect([.snow(nil)])
        precondition(!recovery.needsRecovery && recovery.confirmed)
    }

    @MainActor static func draftAndApplyChecks(_ defaults: UserDefaults, _ directory: URL) async throws {
        let suiteDefaults = defaults
        let scaleKey = "ch_layout_home_scale"
        let labelsKey = "ch_sbc_hide_labels"
        let selectedKey = "SnowBoardLiteSelectedThemeID"
        let enabledKey = "SnowBoardLiteEnabled"
        defer {
            for key in [scaleKey, labelsKey, selectedKey, enabledKey,
                        LaraTweakHost.Preference.scale.recordKey,
                        LaraTweakHost.Preference.hideLabels.recordKey,
                        LaraTweakHost.Preference.theme.recordKey,
                        "TweakLoader.plugins", "TweakLoader.gravityOverride", "TweakLoader.pendingPluginCleanup"] {
                suiteDefaults.removeObject(forKey: key)
            }
        }
        suiteDefaults.set(91.0, forKey: scaleKey)
        suiteDefaults.set(true, forKey: labelsKey)

        let log = EffectLog()
        log.target = NSObject()
        let host = LaraTweakHost(defaults: suiteDefaults, runner: log)
        let session = try LoaderSession(host: host, directory: directory)
        // Opening never calls host or changes defaults.
        log.expect([])
        precondition(session.applied == nil && !host.confirmed && !session.hasUnappliedChanges)
        precondition(suiteDefaults.double(forKey: scaleKey) == 91 && suiteDefaults.bool(forKey: labelsKey))

        // Draft edits never call host or persist to disk.
        try session.edit {
            $0.library.enable("lara.shapes", true)
            try $0.library.set("lara.shapes", .scale, "1.2")
            try $0.library.set("lara.shapes", .hideLabels, "false")
            $0.library.enable("lara.snow", true)
        }
        log.expect([])
        precondition(session.hasUnappliedChanges && session.applied == nil && !host.confirmed)
        precondition(suiteDefaults.double(forKey: scaleKey) == 91 && suiteDefaults.bool(forKey: labelsKey))

        // Revert discards draft edits without calling host.
        session.revert()
        log.expect([])
        precondition(!session.hasUnappliedChanges && session.configuration.snapshot.activeIDs.isEmpty)

        // Edit again and explicitly Apply; manual scale preference is captured for rollback.
        try session.edit {
            $0.library.enable("lara.shapes", true)
            try $0.library.set("lara.shapes", .scale, "1.2")
            $0.library.enable("lara.snow", true)
        }
        log.expect([])
        try await session.apply()
        let snow = LaraEffect.snow(.init(flakes: 85, speed: 1, rgb: 0xFFFFFF))
        log.expect([.scale(1.2), .hideLabels(false), snow])
        precondition(!session.hasUnappliedChanges && session.isApplied && host.confirmed)
        precondition(suiteDefaults.double(forKey: scaleKey) == 120 && !suiteDefaults.bool(forKey: labelsKey))

        // Failed Apply rolls back host preferences/effects and preserves draft.
        try session.edit {
            $0.library.enable("lara.shapes", false)
            $0.library.enable("lara.snow", false)
        }
        log.failNext = .hideLabels(true)
        do {
            try await session.apply()
            preconditionFailure("Expected failed apply")
        } catch {
            precondition(session.hasUnappliedChanges)
            precondition(suiteDefaults.double(forKey: scaleKey) == 120 && !suiteDefaults.bool(forKey: labelsKey))
            precondition(host.plugins.snow != nil)
        }
        log.expect([.scale(0.91), .hideLabels(true), .scale(1.2), .hideLabels(false)])

        // Retrying Apply commits draft and restores manual original preferences.
        try await session.apply()
        log.expect([.scale(0.91), .hideLabels(true), .snow(nil)])
        precondition(!session.hasUnappliedChanges && suiteDefaults.double(forKey: scaleKey) == 91 && suiteDefaults.bool(forKey: labelsKey))

        // Explicit SnowBoard Lite link via update while draft has unapplied edits preserves the draft.
        suiteDefaults.set("theme-1", forKey: selectedKey)
        try session.edit { $0.library.enable("lara.snow", true) }
        log.expect([])
        try await session.update { $0.deviceThemeID = "theme-1" }
        log.expect([.theme("theme-1", enabled: true)])
        precondition(session.hasUnappliedChanges && session.configuration.deviceThemeID == "theme-1")
        precondition(session.saved.snapshot.activeIDs.isEmpty && host.plugins.snow == nil)
        try await session.update { $0.deviceThemeID = nil }
        log.expect([.theme("theme-1", enabled: false)])
        session.revert()
        precondition(!session.hasUnappliedChanges)

        // Changing columns or scale while a theme is linked reapplies the theme
        // after the layout rebuild so themed icons are preserved on iOS 26+.
        try await session.update { $0.deviceThemeID = "theme-1" }
        log.expect([.theme("theme-1", enabled: true)])
        try await session.update {
            $0.library.enable("lara.shapes", true)
            try $0.library.set("lara.shapes", .scale, "1.1")
        }
        log.expect([.scale(1.1), .hideLabels(false), .theme("theme-1", enabled: true)])
        try await session.update {
            $0.library.enable("lara.shapes", false)
            $0.deviceThemeID = nil
        }
        log.expect([.scale(0.91), .hideLabels(true), .theme("theme-1", enabled: false)])
    }
}
