//
//  SystemInfoLogic.swift
//  lara
//
//  Device/battery/storage/app-size readers (ported from Cyanide
//  SystemInfoViewController.m, adapted to lara primitives).
//

import Foundation
import UIKit
import Darwin

struct SystemInfoRow: Identifiable {
    let id = UUID()
    let label: String
    let value: String
}

struct SystemInfoApp: Identifiable {
    let id: String
    let name: String
    let bundleID: String
    let icon: UIImage?
    let appBytes: UInt64
    let dataBytes: UInt64
    let incomplete: Bool
    var totalBytes: UInt64 { appBytes + dataBytes }
}

enum SystemInfoLogic {
    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    static func deviceRows(mgr: laramgr) -> [SystemInfoRow] {
        var rows: [SystemInfoRow] = []
        let device = UIDevice.current
        rows.append(SystemInfoRow(label: "Model", value: sysctlString("hw.machine") ?? device.model))
        rows.append(SystemInfoRow(label: device.systemName.isEmpty ? "iOS" : device.systemName,
                                  value: "\(device.systemVersion) (\(sysctlString("kern.osversion") ?? "?"))"))
        var boot = timeval()
        var len = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &len, nil, 0) == 0, boot.tv_sec > 0 {
            let bootDate = Date(timeIntervalSince1970: TimeInterval(boot.tv_sec))
            let interval = Date().timeIntervalSince(bootDate)
            rows.append(SystemInfoRow(label: "Uptime", value: formatDuration(interval)))
            rows.append(SystemInfoRow(label: "Last restart", value: DateFormatter.localizedString(from: bootDate, dateStyle: .medium, timeStyle: .short)))
        }
        return rows
    }

    static func kernelRows(mgr: laramgr) -> [SystemInfoRow] {
        var rows: [SystemInfoRow] = []
        rows.append(SystemInfoRow(label: "Kernel R/W", value: mgr.dsready ? "Active" : (mgr.dsrunning ? "Running" : "Not ready")))
        rows.append(SystemInfoRow(label: "VFS", value: mgr.vfsready ? "Ready" : (mgr.vfsrunning ? "Initializing" : "Not ready")))
        rows.append(SystemInfoRow(label: "Sandbox escape", value: mgr.sbxready ? "Ready" : (mgr.sbxrunning ? "Escaping" : "Not ready")))
        rows.append(SystemInfoRow(label: "RemoteCall", value: mgr.rcready ? "Open" : (mgr.rcrunning ? "Initializing" : "Closed")))
        if mgr.dsready {
            rows.append(SystemInfoRow(label: "kernel_base", value: String(format: "0x%llx", mgr.kernbase)))
            rows.append(SystemInfoRow(label: "kernel_slide", value: String(format: "0x%llx", mgr.kernslide)))
        }
        return rows
    }

    static func storageRows() -> [SystemInfoRow] {
        var fs = statfs()
        guard statfs("/private/var", &fs) == 0 else {
            return [SystemInfoRow(label: "Storage", value: "Unavailable")]
        }
        let total = UInt64(fs.f_blocks) * UInt64(fs.f_bsize)
        let avail = UInt64(fs.f_bavail) * UInt64(fs.f_bsize)
        return [
            SystemInfoRow(label: "Capacity", value: cyFormatBytes(total)),
            SystemInfoRow(label: "Used", value: cyFormatBytes(total > avail ? total - avail : 0)),
            SystemInfoRow(label: "Available", value: cyFormatBytes(avail))
        ]
    }

    static func formatDuration(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h \(minutes)m" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    // MARK: - Battery

    private static func loadIOKit() -> UnsafeMutableRawPointer? {
        let path = "/System/Library/Frameworks/IOKit.framework/IOKit"
        if let h = dlopen(path, RTLD_LAZY | RTLD_GLOBAL) { return h }
        return dlopen(path, RTLD_LAZY)
    }

    static func localBatteryProps() -> [String: Any]? {
        guard let handle = loadIOKit() else { return nil }
        typealias MatchingFn = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
        typealias GetServiceFn = @convention(c) (mach_port_t, UnsafeRawPointer?) -> mach_port_t
        typealias CreatePropsFn = @convention(c) (mach_port_t, UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeRawPointer?, UInt32) -> kern_return_t
        typealias ReleaseFn = @convention(c) (mach_port_t) -> kern_return_t
        guard let symMatch = dlsym(handle, "IOServiceMatching"),
              let symGet = dlsym(handle, "IOServiceGetMatchingService"),
              let symCreate = dlsym(handle, "IORegistryEntryCreateCFProperties"),
              let symRelease = dlsym(handle, "IOObjectRelease") else { return nil }
        let matching = unsafeBitCast(symMatch, to: MatchingFn.self)
        let getService = unsafeBitCast(symGet, to: GetServiceFn.self)
        let createProps = unsafeBitCast(symCreate, to: CreatePropsFn.self)
        let release = unsafeBitCast(symRelease, to: ReleaseFn.self)
        guard let dictPtr = "AppleSmartBattery".withCString({ matching($0) }) else { return nil }
        let service = getService(0, dictPtr)
        guard service != 0 else { return nil }
        var propsPtr: UnsafeMutableRawPointer?
        let kr = createProps(service, &propsPtr, nil, 0)
        _ = release(service)
        guard kr == KERN_SUCCESS, let propsPtr else { return nil }
        let cf = Unmanaged<CFDictionary>.fromOpaque(propsPtr).takeRetainedValue()
        return cf as NSDictionary as? [String: Any]
    }

    static func springBoardBatteryProps(mgr: laramgr) -> [String: Any]? {
        guard mgr.dsready, mgr.rcready, let proc = mgr.sbProc else { return nil }
        _ = loadIOKit()
        cyRemoteLock.lock()
        defer { cyRemoteLock.unlock() }
        let namePtr = "AppleSmartBattery".withCString { remote_alloc_str(proc, $0) }
        guard namePtr != 0 else { return nil }
        let matching = mgr.rccall(name: "IOServiceMatching", args: [namePtr])
        _ = mgr.rccall(name: "free", args: [namePtr])
        guard matching != 0 else { return nil }
        let service = UInt32(truncatingIfNeeded: mgr.rccall(name: "IOServiceGetMatchingService", args: [0, matching]))
        guard service != 0 else { return nil }
        let out = mgr.rccall(name: "calloc", args: [1, 8])
        guard out != 0 else { return nil }
        let kr = mgr.rccall(name: "IORegistryEntryCreateCFProperties", args: [UInt64(service), out, 0, 0])
        guard kr == 0 else {
            _ = mgr.rccall(name: "free", args: [out])
            return nil
        }
        var props: UInt64 = 0
        let readOK = withUnsafeMutablePointer(to: &props) { ptr in
            proc.remoteRead(out, to: ptr, size: UInt64(MemoryLayout<UInt64>.size))
        }
        _ = mgr.rccall(name: "free", args: [out])
        guard readOK, props != 0 else { return nil }
        defer { _ = mgr.rccall(name: "CFRelease", args: [props]) }
        // kCFPropertyListBinaryFormat_v1_0 = 200
        let data = mgr.rccall(name: "CFPropertyListCreateData", args: [0, props, 200, 0, 0])
        guard data != 0 else { return nil }
        defer { _ = mgr.rccall(name: "CFRelease", args: [data]) }
        let length = mgr.rccall(name: "CFDataGetLength", args: [data])
        guard length > 0, length < 4 * 1024 * 1024 else { return nil }
        let bytes = mgr.rccall(name: "CFDataGetBytePtr", args: [data])
        guard bytes != 0 else { return nil }
        var local = Data(count: Int(length))
        let ok = local.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return proc.remoteRead(bytes, to: base, size: length)
        }
        guard ok else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: local, options: [], format: nil),
              let dict = plist as? [String: Any] else { return nil }
        return dict
    }

    static func batteryRows(from b: [String: Any]) -> [SystemInfoRow] {
        var rows: [SystemInfoRow] = []
        let batteryData = b["BatteryData"] as? [String: Any]
        func num(_ key: String) -> NSNumber? {
            if let v = b[key] as? NSNumber { return v }
            if let v = batteryData?[key] as? NSNumber { return v }
            return nil
        }
        if let cycles = num("CycleCount") {
            rows.append(SystemInfoRow(label: "Cycle count", value: cycles.stringValue))
        }
        let design = num("DesignCapacity")
        let full = num("NominalChargeCapacity") ?? num("AppleRawMaxCapacity")
        let applePct = num("MaximumCapacityPercent")
        if let pct = applePct {
            rows.append(SystemInfoRow(label: "Maximum capacity", value: "\(pct)%"))
        }
        if let design, design.doubleValue > 0, let full {
            let pct = 100.0 * full.doubleValue / design.doubleValue
            rows.append(SystemInfoRow(label: applePct != nil ? "Measured capacity" : "Maximum capacity",
                                      value: String(format: "%.1f%% (%@ of %@ mAh)", pct, full.stringValue, design.stringValue)))
        }
        if let charge = num("CurrentCapacity") {
            rows.append(SystemInfoRow(label: "Charge", value: "\(charge)%"))
        }
        if let temp = num("Temperature") {
            rows.append(SystemInfoRow(label: "Temperature", value: String(format: "%.1f °C", temp.doubleValue / 100.0)))
        }
        if let voltage = num("Voltage") {
            rows.append(SystemInfoRow(label: "Voltage", value: String(format: "%.2f V", voltage.doubleValue / 1000.0)))
        }
        if let amps = num("InstantAmperage") ?? num("Amperage") {
            rows.append(SystemInfoRow(label: "Current", value: "\(amps.intValue) mA"))
        }
        let charging = num("IsCharging")
        let external = num("ExternalConnected")
        if charging != nil || external != nil {
            let power: String
            if charging?.boolValue == true { power = "Charging" }
            else if external?.boolValue == true { power = "Connected, not charging" }
            else { power = "On battery" }
            rows.append(SystemInfoRow(label: "Power", value: power))
        }
        return rows
    }

    static func batteryRows(mgr: laramgr) -> (rows: [SystemInfoRow], source: String) {
        if let props = localBatteryProps() {
            let rows = batteryRows(from: props)
            if rows.contains(where: { $0.label == "Cycle count" }) {
                return (rows, "this process")
            }
        }
        if let props = springBoardBatteryProps(mgr: mgr) {
            let rows = batteryRows(from: props)
            if !rows.isEmpty { return (rows, "SpringBoard") }
        }
        return ([], "unavailable")
    }

    // MARK: - Apps

    static func scanApps() -> [SystemInfoApp] {
        let apps = CyanideAppScanner.scanInstalledApps(includeIcons: true)
        var out: [SystemInfoApp] = []
        for app in apps {
            let appSize = CyanideAppScanner.directorySize(app.bundlePath, maxEntries: 80000, maxSeconds: 4.0)
            var dataBytes: UInt64 = 0
            var complete = appSize.complete
            if let dataPath = app.dataPath {
                let dataSize = CyanideAppScanner.directorySize(dataPath, maxEntries: 80000, maxSeconds: 4.0)
                dataBytes = dataSize.bytes
                complete = complete && dataSize.complete
            }
            out.append(SystemInfoApp(id: app.id, name: app.name, bundleID: app.bundleID,
                                     icon: app.icon, appBytes: appSize.bytes, dataBytes: dataBytes,
                                     incomplete: !complete))
        }
        return out
    }
}
