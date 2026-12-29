//
//  PlistEditorModel.swift
//  lara
//
//  Structured plist document model (ported from Cyanide
//  PlistEditorViewController.m, adapted to SwiftUI + lara write primitives).
//

import Foundation
import Combine

enum PlistKey: Hashable {
    case key(String)
    case index(Int)
}

enum PlistValueType: String, CaseIterable, Identifiable {
    case bool = "Boolean"
    case string = "String"
    case integer = "Integer"
    case real = "Real"
    case data = "Data"
    case date = "Date"

    var id: String { rawValue }

    var defaultValue: Any {
        switch self {
        case .bool: return NSNumber(value: false)
        case .string: return ""
        case .integer: return NSNumber(value: 0)
        case .real: return NSNumber(value: 0.0)
        case .data: return Data()
        case .date: return Date()
        }
    }
}

final class PlistDocument: ObservableObject {
    let path: String
    var root: Any = NSMutableDictionary()
    var format: PropertyListSerialization.PropertyListFormat = .xml
    var originalData = Data()
    var loadError: String?

    @Published var revision = 0
    @Published var dirty = false
    @Published var saveMessage: String?

    static let maxBytes = 10 * 1024 * 1024

    init(path: String) {
        self.path = path
        loadInitial()
    }

    var canWrite: Bool {
        laramgr.shared.sbxready || laramgr.shared.vfsready
    }

    var formatName: String {
        switch format {
        case .binary: return "Binary"
        case .xml: return "XML"
        case .openStep: return "OpenStep"
        default: return "Plist"
        }
    }

    private func readData() -> Data? {
        if let direct = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            return direct
        }
        if laramgr.shared.vfsready {
            return laramgr.shared.vfsread(path: path, maxSize: PlistDocument.maxBytes)
        }
        return nil
    }

    private func parse(_ data: Data) -> (Any, PropertyListSerialization.PropertyListFormat)? {
        var fmt = PropertyListSerialization.PropertyListFormat.xml
        guard let parsed = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: &fmt) else {
            return nil
        }
        if let dict = parsed as? NSMutableDictionary {
            return (dict, fmt)
        }
        if let arr = parsed as? NSMutableArray {
            return (arr, fmt)
        }
        if let dict = parsed as? [String: Any] {
            return (NSMutableDictionary(dictionary: dict), fmt)
        }
        if let arr = parsed as? [Any] {
            return (NSMutableArray(array: arr), fmt)
        }
        return nil
    }

    private func loadInitial() {
        guard let data = readData() else {
            loadError = "Unable to read file at \(path). Sandbox escape or VFS is required."
            return
        }
        guard !data.isEmpty, data.count <= PlistDocument.maxBytes else {
            loadError = "File is empty or larger than 10 MB."
            return
        }
        guard let (parsed, fmt) = parse(data) else {
            loadError = "This file is not a dictionary or array plist."
            return
        }
        root = parsed
        format = fmt
        originalData = data
        loadError = nil
    }

    func reload() -> Bool {
        guard let data = readData(), let (parsed, fmt) = parse(data) else {
            saveMessage = "Reload failed."
            return false
        }
        root = parsed
        format = fmt
        originalData = data
        dirty = false
        saveMessage = "Reloaded from disk."
        revision &+= 1
        return true
    }

    func container(at path: [PlistKey]) -> Any? {
        var current: Any = root
        for comp in path {
            switch comp {
            case .key(let k):
                guard let dict = current as? NSMutableDictionary, let next = dict[k] else { return nil }
                current = next
            case .index(let i):
                guard let arr = current as? NSMutableArray, i >= 0, i < arr.count else { return nil }
                current = arr[i]
            }
        }
        return current
    }

    func value(at path: [PlistKey]) -> Any? {
        guard !path.isEmpty else { return root }
        return container(at: path)
    }

    private func parentContainer(for path: [PlistKey]) -> Any? {
        guard path.count > 1 else { return root }
        return container(at: Array(path.dropLast()))
    }

    func setValue(_ value: Any, at path: [PlistKey]) {
        guard let last = path.last, let parent = parentContainer(for: path) else { return }
        switch last {
        case .key(let k):
            (parent as? NSMutableDictionary)?[k] = value
        case .index(let i):
            if let arr = parent as? NSMutableArray, i >= 0, i < arr.count {
                arr[i] = value
            }
        }
        dirty = true
        revision &+= 1
    }

    func remove(at path: [PlistKey]) {
        guard let last = path.last, let parent = parentContainer(for: path) else { return }
        switch last {
        case .key(let k):
            (parent as? NSMutableDictionary)?.removeObject(forKey: k)
        case .index(let i):
            if let arr = parent as? NSMutableArray, i >= 0, i < arr.count {
                arr.removeObject(at: i)
            }
        }
        dirty = true
        revision &+= 1
    }

    func addKey(to path: [PlistKey], key: String, value: Any) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Key name cannot be empty." }
        guard let dict = container(at: path) as? NSMutableDictionary else { return "Target is not a dictionary." }
        guard dict[trimmed] == nil else { return "A key with that name already exists." }
        dict[trimmed] = value
        dirty = true
        revision &+= 1
        return nil
    }

    func addItem(to path: [PlistKey], value: Any) {
        guard let arr = container(at: path) as? NSMutableArray else { return }
        arr.add(value)
        dirty = true
        revision &+= 1
    }

    func renameKey(at path: [PlistKey], to newKey: String) -> String? {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Key name cannot be empty." }
        guard let last = path.last, case .key(let oldKey) = last,
              let parent = parentContainer(for: path) as? NSMutableDictionary,
              let value = parent[oldKey] else { return "Key not found." }
        if oldKey == trimmed { return nil }
        guard parent[trimmed] == nil else { return "A key with that name already exists." }
        parent.removeObject(forKey: oldKey)
        parent[trimmed] = value
        dirty = true
        revision &+= 1
        return nil
    }

    func serializedData() -> Data? {
        let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
        return try? PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
    }

    func save() -> Bool {
        guard canWrite else {
            saveMessage = "Sandbox escape or VFS is not ready."
            return false
        }
        guard let data = serializedData() else {
            saveMessage = "Could not serialize plist."
            return false
        }
        let backup = CyanideAppScanner.plistWriteBackup(path: path, data: originalData)
        let result = laramgr.shared.lara_overwritefile(target: path, data: data)
        if result.ok {
            originalData = data
            dirty = false
            saveMessage = backup.map { "Saved. Backup: \($0)" } ?? "Saved."
            cyLog("PlistEditor saved \(path) (\(data.count) bytes)")
            revision &+= 1
            return true
        } else {
            saveMessage = "Save failed: \(result.message)"
            cyLog("PlistEditor save failed \(path): \(result.message)")
            return false
        }
    }

    static func type(of value: Any) -> PlistValueType? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool }
            let objCType = String(cString: number.objCType)
            if objCType == "f" || objCType == "d" { return .real }
            return .integer
        }
        if value is String || value is NSString { return .string }
        if value is Data || value is NSData { return .data }
        if value is Date || value is NSDate { return .date }
        return nil
    }

    static func describe(_ value: Any) -> String {
        if value is NSMutableDictionary || value is NSDictionary {
            let count = (value as? NSDictionary)?.count ?? 0
            return "Dictionary (\(count) key(s))"
        }
        if value is NSMutableArray || value is NSArray {
            let count = (value as? NSArray)?.count ?? 0
            return "Array (\(count) item(s))"
        }
        if let t = type(of: value) {
            switch t {
            case .bool:
                return ((value as? NSNumber)?.boolValue ?? false) ? "true" : "false"
            case .string:
                return (value as? String) ?? (value as? NSString).map(String.init) ?? ""
            case .integer:
                return (value as? NSNumber)?.stringValue ?? "0"
            case .real:
                return (value as? NSNumber)?.stringValue ?? "0"
            case .data:
                let data = (value as? Data) ?? (value as? NSData).map { $0 as Data } ?? Data()
                return "<\(data.count) bytes>"
            case .date:
                let date = (value as? Date) ?? (value as? NSDate).map { $0 as Date } ?? Date()
                return ISO8601DateFormatter().string(from: date)
            }
        }
        return String(describing: value)
    }

    static func convert(_ value: Any, to target: PlistValueType) -> Any? {
        switch target {
        case .bool:
            if let n = value as? NSNumber { return NSNumber(value: n.boolValue) }
            if let s = value as? String {
                let v = s.lowercased()
                return NSNumber(value: v == "true" || v == "1" || v == "yes")
            }
            return NSNumber(value: false)
        case .string:
            return describe(value)
        case .integer:
            if let n = value as? NSNumber { return NSNumber(value: n.int64Value) }
            if let s = value as? String { return NSNumber(value: Int64(s) ?? 0) }
            return NSNumber(value: 0)
        case .real:
            if let n = value as? NSNumber { return NSNumber(value: n.doubleValue) }
            if let s = value as? String { return NSNumber(value: Double(s) ?? 0) }
            return NSNumber(value: 0.0)
        case .data:
            if let d = value as? Data { return d }
            if let s = value as? String { return parseHex(s) ?? Data() }
            return Data()
        case .date:
            if let d = value as? Date { return d }
            return Date()
        }
    }

    static func parseHex(_ text: String) -> Data? {
        let cleaned = text.filter { $0.isHexDigit }
        guard cleaned.count % 2 == 0 else { return nil }
        var data = Data()
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}
