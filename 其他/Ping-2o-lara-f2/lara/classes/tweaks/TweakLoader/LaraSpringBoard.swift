import Foundation
import TweakCore

/// Keep the device boundary in the app. The loader never creates or repairs
/// a session. CyanideHomeRuntime binds the current process on its worker.
@MainActor
struct LaraSpringBoard: LaraEffectRunner {
    let mgr: laramgr
    var target: AnyObject? {
        guard mgr.rcready, let proc = mgr.sbProc, !proc.isBroken else { return nil }
        return proc
    }

    func run(_ effect: LaraEffect) async throws {
        guard let process = target else { throw LoaderError("SpringBoard is unavailable.") }
        let d = UserDefaults.standard
        func number(_ key: String, _ fallback: Double = 0) -> Double {
            (d.object(forKey: key) as? NSNumber)?.doubleValue ?? fallback
        }
        let name: String
        let work: (RemoteCall) -> Bool
        switch effect {
        case .columns(let columns):
            name = "Home columns"
            let dock = Int32(clamping: d.object(forKey: "ch_sbc_dock") as? Int ?? 4)
            let rows = Int32(clamping: d.object(forKey: "ch_sbc_rows") as? Int ?? 6)
            work = { _ in
                // Keep label ownership separate. The grid's hide option has
                // no matching show option. Never arrange pages or move apps.
                ch_sbcustomizer_apply(dock, Int32(clamping: columns), rows, false,
                                      false, 24, 24, false, nil)
            }
        case .scale(let scale):
            name = "Home icon scale"
            ch_layout_prepare_device_info()
            let left = number("ch_layout_left"), right = number("ch_layout_right")
            let top = number("ch_layout_top"), bottom = number("ch_layout_bottom")
            let dockLeft = number("ch_layout_dock_left"), dockRight = number("ch_layout_dock_right")
            let dockScale = number("ch_layout_dock_scale", 100) / 100
            work = { _ in
                // The combined entry point selects the iOS 26 transform path.
                ch_layout_apply_in_session(left, right, top, bottom, dockLeft, dockRight, scale, dockScale)
            }
        case .hideLabels(let hidden):
            name = "Home labels"
            work = { _ in ch_sbcustomizer_set_home_labels_hidden(hidden) }
        case .snow(let config):
            name = "Snow"
            work = { _ in lara_snow(config != nil, config?.flakes ?? 0, config?.speed ?? 1, config?.rgb ?? 0) }
        case .iconBounce(let lift):
            name = "IconBounce"
            work = { _ in lara_icon_bounce(lift != nil, lift ?? 0) }
        case .cylinder(let config):
            name = "Cylinder"
            work = { _ in lara_cylinder(config != nil, config?.rotation ?? 0, config?.reverse ?? false) }
        case .gravity(let config):
            name = "Gravity Lite"
            let dock = d.bool(forKey: "ch_gravity_dock")
            let rotation = d.object(forKey: "ch_gravity_rotation") as? Bool ?? true
            let bounce = number("ch_gravity_bounce", 0.25), friction = number("ch_gravity_friction", 0.1)
            let resistance = number("ch_gravity_resistance"), angular = number("ch_gravity_angular")
            let explosion = number("ch_gravity_explosion", 0.5)
            work = { _ in
                guard let config else { return ch_gravity_stop() }
                guard ch_gravity_apply_ex(dock, rotation, config.magnitude, bounce, friction,
                                          resistance, angular, explosion) else { return false }
                return ch_gravity_update_angle(config.angle, config.magnitude)
            }
        case .theme(let id, let enabled):
            name = "SnowBoard Lite"
            cySyncVarRW(mgr)
            guard mgr.sbProc != nil,
                  d.string(forKey: "SnowBoardLiteSelectedThemeID") == id,
                  !enabled || cy_sbl_has_selected() else {
                throw LoaderError("SnowBoard Lite selection unavailable. Check the selected theme.")
            }
            work = { proc in
                guard d.string(forKey: "SnowBoardLiteSelectedThemeID") == id,
                      d.bool(forKey: "SnowBoardLiteEnabled") == enabled else { return false }
                let raw = Unmanaged.passUnretained(proc).toOpaque()
                return enabled ? cy_sbl_apply(raw) : cy_sbl_stop(raw)
            }
        }
        let ok = await withCheckedContinuation { continuation in
            CyanideHomeRuntime.runSpringBoardWithSession(mgr, name: "Tweak Loader · " + name, work: work) {
                continuation.resume(returning: $0)
            }
        }
        guard process === target, ok else {
            if let detail = mgr.rcLastError, !detail.isEmpty {
                throw LoaderError("\(name): \(detail)")
            }
            throw LoaderError("\(name) failed or was partial. Check Lara’s log.")
        }
    }
}
