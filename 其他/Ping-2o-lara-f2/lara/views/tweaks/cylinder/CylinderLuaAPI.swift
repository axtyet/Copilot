//
//  CylinderLuaAPI.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Swift binding for the embedded Lua 5.5 engine + synthetic page model
//  (lara/classes/cylinder/CylinderLua.h). Uses @_silgen_name so no shared
//  bridging-header edit is needed.
//

import Foundation
import Darwin
import QuartzCore
import CoreGraphics

@_silgen_name("cl_engine_create")
private func cl_engine_create(_ paths: UnsafePointer<UnsafePointer<CChar>?>?,
                              _ count: Int32,
                              _ randomize: Int32) -> UnsafeMutableRawPointer?
@_silgen_name("cl_engine_destroy")
private func cl_engine_destroy(_ engine: UnsafeMutableRawPointer?)
@_silgen_name("cl_engine_loaded_count")
private func cl_engine_loaded_count(_ engine: UnsafeMutableRawPointer?) -> Int32
@_silgen_name("cl_engine_run_frame")
private func cl_engine_run_frame(_ engine: UnsafeMutableRawPointer?,
                                 _ pageWidth: Double, _ pageHeight: Double,
                                 _ cols: Int32, _ rows: Int32, _ iconCount: Int32,
                                 _ offset: Double, _ screenW: Double, _ screenH: Double,
                                 _ seed: UInt32) -> Int32
@_silgen_name("cl_engine_entry_count")
private func cl_engine_entry_count(_ engine: UnsafeMutableRawPointer?) -> Int32
@_silgen_name("cl_engine_entry_snapshot")
private func cl_engine_entry_snapshot(_ engine: UnsafeMutableRawPointer?,
                                      _ index: Int32,
                                      _ out26: UnsafeMutablePointer<Double>?) -> Int32
@_silgen_name("cl_engine_last_error")
private func cl_engine_last_error(_ engine: UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
@_silgen_name("cl_engine_error_log")
private func cl_engine_error_log(_ engine: UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
@_silgen_name("cl_engine_print_log")
private func cl_engine_print_log(_ engine: UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
@_silgen_name("cl_engine_clear_logs")
private func cl_engine_clear_logs(_ engine: UnsafeMutableRawPointer?)
@_silgen_name("cl_engine_validate_script")
private func cl_engine_validate_script(_ path: UnsafePointer<CChar>?,
                                       _ errBuf: UnsafeMutablePointer<CChar>?,
                                       _ errCap: Int32) -> Int32

struct CylinderLuaEntry {
    let isPage: Bool
    let transform: CATransform3D
    let position: CGPoint
    let frame: CGRect
    let alpha: Double
    let row: Int
    let col: Int
}

final class CylinderLuaEngine {
    private var handle: UnsafeMutableRawPointer?

    init?(paths: [String], randomize: Bool) {
        let cStrings: [UnsafeMutablePointer<CChar>?] = paths.map { strdup($0) }
        defer { for p in cStrings { if let p { free(UnsafeMutableRawPointer(p)) } } }
        let opaque: UnsafeMutableRawPointer? = cStrings.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return cl_engine_create(nil, 0, randomize ? 1 : 0)
            }
            return base.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { ptr in
                cl_engine_create(ptr, Int32(cStrings.count), randomize ? 1 : 0)
            }
        }
        guard let opaque else { return nil }
        handle = opaque
    }

    deinit {
        if let handle { cl_engine_destroy(handle) }
    }

    var loadedCount: Int {
        Int(cl_engine_loaded_count(handle))
    }

    @discardableResult
    func runFrame(pageWidth: Double = 390, pageHeight: Double = 844,
                  cols: Int = 4, rows: Int = 6, iconCount: Int = 24,
                  offset: Double, screenW: Double = 390, screenH: Double = 844,
                  seed: UInt32 = 1) -> Bool {
        cl_engine_run_frame(handle, pageWidth, pageHeight,
                            Int32(cols), Int32(rows), Int32(iconCount),
                            offset, screenW, screenH, seed) != 0
    }

    func entries() -> [CylinderLuaEntry] {
        let count = Int(cl_engine_entry_count(handle))
        guard count > 0 else { return [] }
        var out: [CylinderLuaEntry] = []
        out.reserveCapacity(count)
        var snapshot = [Double](repeating: 0, count: 26)
        for index in 0..<count {
            let ok = snapshot.withUnsafeMutableBufferPointer { buf in
                cl_engine_entry_snapshot(handle, Int32(index), buf.baseAddress)
            }
            guard ok != 0 else { continue }
            let t = CATransform3D(m11: snapshot[0], m12: snapshot[1], m13: snapshot[2], m14: snapshot[3],
                                  m21: snapshot[4], m22: snapshot[5], m23: snapshot[6], m24: snapshot[7],
                                  m31: snapshot[8], m32: snapshot[9], m33: snapshot[10], m34: snapshot[11],
                                  m41: snapshot[12], m42: snapshot[13], m43: snapshot[14], m44: snapshot[15])
            out.append(CylinderLuaEntry(
                isPage: snapshot[25] != 0,
                transform: t,
                position: CGPoint(x: snapshot[16], y: snapshot[17]),
                frame: CGRect(x: snapshot[18], y: snapshot[19],
                              width: snapshot[20], height: snapshot[21]),
                alpha: snapshot[22],
                row: Int(snapshot[23]),
                col: Int(snapshot[24])))
        }
        return out
    }

    var lastError: String {
        cl_engine_last_error(handle).map { String(cString: $0) } ?? ""
    }

    var errorLog: String {
        cl_engine_error_log(handle).map { String(cString: $0) } ?? ""
    }

    var printLog: String {
        cl_engine_print_log(handle).map { String(cString: $0) } ?? ""
    }

    func clearLogs() {
        cl_engine_clear_logs(handle)
    }
}

enum CylinderLuaValidator {
    /// Returns nil when the script loads and runs one synthetic frame cleanly.
    static func validate(path: String) -> String? {
        var buf = [CChar](repeating: 0, count: 1024)
        let rc = path.withCString { p in
            buf.withUnsafeMutableBufferPointer { b in
                cl_engine_validate_script(p, b.baseAddress, Int32(b.count))
            }
        }
        if rc == 0 { return nil }
        let msg = String(cString: buf)
        return msg.isEmpty ? "Script failed to load or run." : msg
    }
}
