//
//  CylinderSpringBoardBridge.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Swift wrapper for the RemoteCall-only SpringBoard probe + visibility hook
//  (lara/classes/cylinder/CLSpringBoardBridge.m). Uses lara's existing
//  RemoteCall through the Cyanide Home CHRemote helper layer.
//

import Foundation

struct CylinderHookProbe: Identifiable, Decodable {
    let cls: String
    let selector: String
    let classFound: Bool
    let methodFound: Bool
    let imp: String

    var id: String { "\(cls).\(selector)" }
    var label: String { selector.isEmpty ? cls : "\(cls).\(selector)" }

    enum CodingKeys: String, CodingKey {
        case cls = "class"
        case selector, classFound, methodFound, imp
    }
}

@_silgen_name("cl_sb_probe_hooks_json")
private func cl_sb_probe_hooks_json(_ out: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32
@_silgen_name("cl_sb_visibility_install")
private func cl_sb_visibility_install(_ msg: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32
@_silgen_name("cl_sb_visibility_restore")
private func cl_sb_visibility_restore(_ msg: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32
@_silgen_name("cl_sb_visibility_installed")
private func cl_sb_visibility_installed() -> Int32

enum CylinderSpringBoardBridge {
    static func probe() -> [CylinderHookProbe] {
        var buf = [CChar](repeating: 0, count: 32768)
        let rc = buf.withUnsafeMutableBufferPointer { b in
            cl_sb_probe_hooks_json(b.baseAddress, Int32(b.count))
        }
        guard rc == 0 else { return [] }
        let data = Data(String(cString: buf).utf8)
        return (try? JSONDecoder().decode([CylinderHookProbe].self, from: data)) ?? []
    }

    static func installVisibilityHook() -> (code: Int32, message: String) {
        var buf = [CChar](repeating: 0, count: 512)
        let rc = buf.withUnsafeMutableBufferPointer { b in
            cl_sb_visibility_install(b.baseAddress, Int32(b.count))
        }
        return (rc, String(cString: buf))
    }

    static func restoreVisibilityHook() -> (code: Int32, message: String) {
        var buf = [CChar](repeating: 0, count: 512)
        let rc = buf.withUnsafeMutableBufferPointer { b in
            cl_sb_visibility_restore(b.baseAddress, Int32(b.count))
        }
        return (rc, String(cString: buf))
    }

    static var visibilityInstalled: Bool {
        cl_sb_visibility_installed() != 0
    }
}
