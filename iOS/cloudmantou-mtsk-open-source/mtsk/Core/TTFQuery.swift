//
//  TTFQuery.swift
//  mtsk
//
//  TrueType glyph lookup used by Legado's queryTTF/replaceFont JS APIs.
//

import CryptoKit
import Foundation

final class TTFQuery: @unchecked Sendable {
    private struct TableDirectory {
        let offset: Int
        let length: Int
    }

    private struct HeadTable {
        let indexToLocFormat: Int16
    }

    private struct MaxpTable {
        let numGlyphs: Int
        let maxContours: Int
    }

    private let unicodeToGlyph: [Int: String]
    private let glyphToUnicode: [String: Int]
    private let unicodeToGlyphID: [Int: Int]

    init(data: Data) throws {
        var reader = BigEndianDataReader(data: data)
        _ = try reader.readUInt32()
        let tableCount = Int(try reader.readUInt16())
        _ = try reader.readUInt16()
        _ = try reader.readUInt16()
        _ = try reader.readUInt16()

        var directories: [String: TableDirectory] = [:]
        for _ in 0..<tableCount {
            let tag = try reader.readASCII(length: 4)
            _ = try reader.readUInt32()
            let offset = Int(try reader.readUInt32())
            let length = Int(try reader.readUInt32())
            guard offset >= 0, length >= 0, offset + length <= data.count else {
                continue
            }
            directories[tag] = TableDirectory(offset: offset, length: length)
        }

        let head = try Self.readHead(data: data, directories: directories)
        let maxp = try Self.readMaxp(data: data, directories: directories)
        let loca = try Self.readLoca(data: data, directories: directories, head: head)
        let unicodeToGlyphID = try Self.readCmap(data: data, directories: directories)
        let glyphs = try Self.readGlyphs(
            data: data,
            directories: directories,
            loca: loca,
            maxp: maxp
        )

        var unicodeToGlyph: [Int: String] = [:]
        var glyphToUnicode: [String: Int] = [:]
        for (unicode, glyphID) in unicodeToGlyphID where glyphID < glyphs.count {
            guard let glyphString = glyphs[glyphID] else { continue }
            unicodeToGlyph[unicode] = glyphString
            glyphToUnicode[glyphString] = unicode
        }

        self.unicodeToGlyph = unicodeToGlyph
        self.glyphToUnicode = glyphToUnicode
        self.unicodeToGlyphID = unicodeToGlyphID
    }

    func glyfIDByUnicode(_ unicode: Int) -> Int {
        unicodeToGlyphID[unicode] ?? 0
    }

    func glyfByUnicode(_ unicode: Int) -> String? {
        unicodeToGlyph[unicode]
    }

    func unicodeByGlyf(_ glyph: String?) -> Int {
        guard let glyph, !glyph.isEmpty else { return 0 }
        return glyphToUnicode[glyph] ?? 0
    }

    static func isBlankUnicode(_ unicode: Int) -> Bool {
        switch unicode {
        case 0x0009, 0x0020, 0x00A0, 0x2002, 0x2003, 0x2007,
             0x200A, 0x200B, 0x200C, 0x200D, 0x202F, 0x205F:
            return true
        default:
            return false
        }
    }

    private static func readHead(data: Data, directories: [String: TableDirectory]) throws -> HeadTable {
        let table = try requiredTable("head", in: directories)
        var reader = BigEndianDataReader(data: data, offset: table.offset)
        _ = try reader.readUInt16()
        _ = try reader.readUInt16()
        _ = try reader.readUInt32()
        _ = try reader.readUInt32()
        _ = try reader.readUInt32()
        _ = try reader.readUInt16()
        _ = try reader.readUInt16()
        _ = try reader.readUInt64()
        _ = try reader.readUInt64()
        _ = try reader.readInt16()
        _ = try reader.readInt16()
        _ = try reader.readInt16()
        _ = try reader.readInt16()
        _ = try reader.readUInt16()
        _ = try reader.readUInt16()
        _ = try reader.readInt16()
        let indexToLocFormat = try reader.readInt16()
        _ = try reader.readInt16()
        return HeadTable(indexToLocFormat: indexToLocFormat)
    }

    private static func readMaxp(data: Data, directories: [String: TableDirectory]) throws -> MaxpTable {
        let table = try requiredTable("maxp", in: directories)
        var reader = BigEndianDataReader(data: data, offset: table.offset)
        _ = try reader.readUInt32()
        let numGlyphs = Int(try reader.readUInt16())
        _ = try reader.readUInt16()
        let maxContours = Int(try reader.readUInt16())
        return MaxpTable(numGlyphs: numGlyphs, maxContours: maxContours)
    }

    private static func readLoca(
        data: Data,
        directories: [String: TableDirectory],
        head: HeadTable
    ) throws -> [Int] {
        let table = try requiredTable("loca", in: directories)
        var reader = BigEndianDataReader(data: data, offset: table.offset)
        if head.indexToLocFormat == 0 {
            let count = table.length / 2
            return try (0..<count).map { _ in Int(try reader.readUInt16()) * 2 }
        }
        let count = table.length / 4
        return try (0..<count).map { _ in Int(try reader.readInt32()) }
    }

    private static func readCmap(data: Data, directories: [String: TableDirectory]) throws -> [Int: Int] {
        let table = try requiredTable("cmap", in: directories)
        var reader = BigEndianDataReader(data: data, offset: table.offset)
        _ = try reader.readUInt16()
        let count = Int(try reader.readUInt16())
        var records: [(platformID: Int, encodingID: Int, offset: Int)] = []
        for _ in 0..<count {
            let platformID = Int(try reader.readUInt16())
            let encodingID = Int(try reader.readUInt16())
            let offset = Int(try reader.readUInt32())
            records.append((platformID, encodingID, offset))
        }

        let preferredRecords = records.sorted { lhs, rhs in
            cmapPriority(platformID: lhs.platformID, encodingID: lhs.encodingID)
                < cmapPriority(platformID: rhs.platformID, encodingID: rhs.encodingID)
        }

        var output: [Int: Int] = [:]
        var visitedOffsets = Set<Int>()
        for record in preferredRecords {
            guard visitedOffsets.insert(record.offset).inserted else { continue }
            let subtableOffset = table.offset + record.offset
            guard subtableOffset >= table.offset, subtableOffset < table.offset + table.length else { continue }
            var formatReader = BigEndianDataReader(data: data, offset: subtableOffset)
            let format = Int(try formatReader.readUInt16())
            let length: Int
            switch format {
            case 12, 13:
                _ = try formatReader.readUInt16()
                length = Int(try formatReader.readUInt32())
                _ = try formatReader.readUInt32()
            case 14:
                length = Int(try formatReader.readUInt32())
            default:
                length = Int(try formatReader.readUInt16())
                _ = try formatReader.readUInt16()
            }
            guard length >= 6, subtableOffset + length <= data.count else { continue }
            let mappings = try readCmapMappings(
                format: format,
                length: length,
                reader: &formatReader
            )
            for (unicode, glyphID) in mappings where glyphID != 0 {
                output[unicode] = glyphID
            }
        }
        return output
    }

    private static func readCmapMappings(
        format: Int,
        length: Int,
        reader: inout BigEndianDataReader
    ) throws -> [Int: Int] {
        switch format {
        case 0:
            let bytes = try reader.readUInt8Array(count: length - 6)
            return bytes.enumerated().reduce(into: [Int: Int]()) { partial, entry in
                if entry.element != 0 {
                    partial[entry.offset] = entry.element
                }
            }
        case 4:
            let segCountX2 = Int(try reader.readUInt16())
            let segCount = segCountX2 / 2
            _ = try reader.readUInt16()
            _ = try reader.readUInt16()
            _ = try reader.readUInt16()
            let endCode = try reader.readUInt16Array(count: segCount).map(Int.init)
            _ = try reader.readUInt16()
            let startCode = try reader.readUInt16Array(count: segCount).map(Int.init)
            let idDelta = try reader.readInt16Array(count: segCount).map(Int.init)
            let idRangeOffsets = try reader.readUInt16Array(count: segCount).map(Int.init)
            let glyphIDArrayLength = max((length - 16 - (segCount * 8)) / 2, 0)
            let glyphIDArray = try reader.readUInt16Array(count: glyphIDArrayLength).map(Int.init)

            var mappings: [Int: Int] = [:]
            for segmentIndex in 0..<segCount {
                let start = startCode[segmentIndex]
                let end = endCode[segmentIndex]
                guard start <= end, start != 0xFFFF else { continue }
                let delta = idDelta[segmentIndex]
                let rangeOffset = idRangeOffsets[segmentIndex]
                for unicode in start...end {
                    let glyphID: Int
                    if rangeOffset == 0 {
                        glyphID = (unicode + delta) & 0xFFFF
                    } else {
                        let index = (rangeOffset / 2) + unicode - start + segmentIndex - segCount
                        if index < 0 || index >= glyphIDArrayLength {
                            continue
                        }
                        let raw = glyphIDArray[index]
                        glyphID = raw == 0 ? 0 : (raw + delta) & 0xFFFF
                    }
                    if glyphID != 0 {
                        mappings[unicode] = glyphID
                    }
                }
            }
            return mappings
        case 6:
            let firstCode = Int(try reader.readUInt16())
            let entryCount = Int(try reader.readUInt16())
            let glyphIDs = try reader.readUInt16Array(count: entryCount).map(Int.init)
            return glyphIDs.enumerated().reduce(into: [Int: Int]()) { partial, entry in
                if entry.element != 0 {
                    partial[firstCode + entry.offset] = entry.element
                }
            }
        case 12:
            let groupCount = Int(try reader.readUInt32())
            var mappings: [Int: Int] = [:]
            for _ in 0..<groupCount {
                let startCode = Int(try reader.readUInt32())
                let endCode = Int(try reader.readUInt32())
                let startGlyphID = Int(try reader.readUInt32())
                guard startCode <= endCode, endCode <= 0x10FFFF, endCode - startCode <= 0x10FFFF else { continue }
                for unicode in startCode...endCode {
                    let glyphID = startGlyphID + unicode - startCode
                    if glyphID != 0 {
                        mappings[unicode] = glyphID
                    }
                }
            }
            return mappings
        case 13:
            let groupCount = Int(try reader.readUInt32())
            var mappings: [Int: Int] = [:]
            for _ in 0..<groupCount {
                let startCode = Int(try reader.readUInt32())
                let endCode = Int(try reader.readUInt32())
                let glyphID = Int(try reader.readUInt32())
                guard glyphID != 0, startCode <= endCode, endCode <= 0x10FFFF, endCode - startCode <= 0x10FFFF else { continue }
                for unicode in startCode...endCode {
                    mappings[unicode] = glyphID
                }
            }
            return mappings
        default:
            return [:]
        }
    }

    private static func readGlyphs(
        data: Data,
        directories: [String: TableDirectory],
        loca: [Int],
        maxp: MaxpTable
    ) throws -> [String?] {
        let table = try requiredTable("glyf", in: directories)
        var glyphs = Array<String?>(repeating: nil, count: maxp.numGlyphs)
        guard loca.count > maxp.numGlyphs else { return glyphs }

        for glyphID in 0..<maxp.numGlyphs {
            guard loca[glyphID] != loca[glyphID + 1] else { continue }
            let offset = table.offset + loca[glyphID]
            guard offset >= table.offset, offset < table.offset + table.length else { continue }
            var reader = BigEndianDataReader(data: data, offset: offset)
            let contourCount = Int(try reader.readInt16())
            if contourCount > maxp.maxContours {
                continue
            }
            _ = try reader.readInt16()
            _ = try reader.readInt16()
            _ = try reader.readInt16()
            _ = try reader.readInt16()

            if contourCount == 0 {
                continue
            }
            if contourCount > 0 {
                glyphs[glyphID] = try readSimpleGlyph(contourCount: contourCount, reader: &reader)
            } else {
                glyphs[glyphID] = try readCompositeGlyph(reader: &reader)
            }
        }
        return glyphs
    }

    private static func readSimpleGlyph(
        contourCount: Int,
        reader: inout BigEndianDataReader
    ) throws -> String? {
        let endPoints = try reader.readUInt16Array(count: contourCount).map(Int.init)
        guard let lastPoint = endPoints.last else { return nil }
        let instructionLength = Int(try reader.readUInt16())
        _ = try reader.readUInt8Array(count: instructionLength)
        let flagLength = lastPoint + 1
        guard flagLength >= 0 else { return nil }

        var flags = Array(repeating: 0, count: flagLength)
        var index = 0
        while index < flagLength {
            let flag = Int(try reader.readUInt8())
            flags[index] = flag
            if flag & 0x08 == 0x08 {
                let repeatCount = Int(try reader.readUInt8())
                if repeatCount > 0 {
                    for _ in 0..<repeatCount {
                        index += 1
                        guard index < flagLength else { break }
                        flags[index] = flag
                    }
                }
            }
            index += 1
        }

        var xCoordinates = Array(repeating: 0, count: flagLength)
        for pointIndex in 0..<flagLength {
            switch flags[pointIndex] & 0x12 {
            case 0x02:
                xCoordinates[pointIndex] = -Int(try reader.readUInt8())
            case 0x12:
                xCoordinates[pointIndex] = Int(try reader.readUInt8())
            case 0x10:
                xCoordinates[pointIndex] = 0
            case 0x00:
                xCoordinates[pointIndex] = Int(try reader.readInt16())
            default:
                break
            }
        }

        var yCoordinates = Array(repeating: 0, count: flagLength)
        for pointIndex in 0..<flagLength {
            switch flags[pointIndex] & 0x24 {
            case 0x04:
                yCoordinates[pointIndex] = -Int(try reader.readUInt8())
            case 0x24:
                yCoordinates[pointIndex] = Int(try reader.readUInt8())
            case 0x20:
                yCoordinates[pointIndex] = 0
            case 0x00:
                yCoordinates[pointIndex] = Int(try reader.readInt16())
            default:
                break
            }
        }

        return zip(xCoordinates, yCoordinates)
            .map { "\($0),\($1)" }
            .joined(separator: "|")
    }

    private static func readCompositeGlyph(reader: inout BigEndianDataReader) throws -> String {
        var components: [String] = []
        while true {
            let flags = Int(try reader.readUInt16())
            let glyphIndex = Int(try reader.readUInt16())
            let args = try readCompositeArguments(flags: flags, reader: &reader)
            var xScale: Float = 0
            var scale01: Float = 0
            var scale10: Float = 0
            var yScale: Float = 0

            switch flags & 0b11001000 {
            case 0b00001000:
                xScale = Float(try reader.readUInt16()) / 16384.0
                yScale = xScale
            case 0b01000000:
                xScale = Float(try reader.readUInt16()) / 16384.0
                yScale = Float(try reader.readUInt16()) / 16384.0
            case 0b10000000:
                xScale = Float(try reader.readUInt16()) / 16384.0
                scale01 = Float(try reader.readUInt16()) / 16384.0
                scale10 = Float(try reader.readUInt16()) / 16384.0
                yScale = Float(try reader.readUInt16()) / 16384.0
            default:
                break
            }

            components.append(
                "{flags:\(flags),glyphIndex:\(glyphIndex),arg1:\(args.0),arg2:\(args.1),xScale:\(xScale),scale01:\(scale01),scale10:\(scale10),yScale:\(yScale)}"
            )
            if flags & 0x20 == 0 {
                break
            }
        }
        return "[\(components.joined(separator: ","))]"
    }

    private static func readCompositeArguments(
        flags: Int,
        reader: inout BigEndianDataReader
    ) throws -> (Int, Int) {
        switch flags & 0b11 {
        case 0b00:
            return (Int(try reader.readUInt8()), Int(try reader.readUInt8()))
        case 0b10:
            return (Int(try reader.readInt8()), Int(try reader.readInt8()))
        case 0b01:
            return (Int(try reader.readUInt16()), Int(try reader.readUInt16()))
        case 0b11:
            return (Int(try reader.readInt16()), Int(try reader.readInt16()))
        default:
            return (0, 0)
        }
    }

    private static func requiredTable(_ tag: String, in directories: [String: TableDirectory]) throws -> TableDirectory {
        guard let table = directories[tag] else {
            throw ReaderError.parserFailure("TTF missing \(tag) table")
        }
        return table
    }

    private static func cmapPriority(platformID: Int, encodingID: Int) -> Int {
        switch (platformID, encodingID) {
        case (3, 10): return 0
        case (0, 4): return 1
        case (3, 1): return 2
        case (1, 0): return 3
        case (0, 3): return 4
        case (0, 1): return 5
        default: return 100
        }
    }
}

final class TTFQueryRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEntryCount = 32
    private var queries: [String: TTFQuery] = [:]
    private var keyToID: [String: String] = [:]
    private var accessOrder: [String] = []

    func queryID(for data: Data, cacheKey: String?, useCache: Bool) throws -> String {
        if useCache, let cacheKey {
            lock.lock()
            if let existingID = keyToID[cacheKey], let _ = queries[existingID] {
                touchLocked(existingID)
                lock.unlock()
                return existingID
            }
            lock.unlock()
        }

        let query = try TTFQuery(data: data)
        let id = cacheKey ?? Self.sha256Hex(data)

        lock.lock()
        queries[id] = query
        if useCache, let cacheKey {
            keyToID[cacheKey] = id
        }
        touchLocked(id)
        evictIfNeededLocked()
        lock.unlock()
        return id
    }

    func query(for id: String?) -> TTFQuery? {
        guard let id, !id.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let query = queries[id] else { return nil }
        touchLocked(id)
        return query
    }

    func replaceFont(text: String, errorID: String?, correctID: String?, filter: Bool) -> String {
        guard let errorQuery = query(for: errorID),
              let correctQuery = query(for: correctID) else {
            return text
        }

        var output = ""
        output.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let code = Int(scalar.value)
            if TTFQuery.isBlankUnicode(code) {
                output.unicodeScalars.append(scalar)
                continue
            }
            var glyph = errorQuery.glyfByUnicode(code)
            if errorQuery.glyfIDByUnicode(code) == 0 {
                glyph = nil
            }
            if filter, glyph == nil {
                continue
            }
            let replacementCode = correctQuery.unicodeByGlyf(glyph)
            if replacementCode != 0, let replacement = UnicodeScalar(replacementCode) {
                output.unicodeScalars.append(replacement)
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func touchLocked(_ id: String) {
        if let index = accessOrder.firstIndex(of: id) {
            accessOrder.remove(at: index)
        }
        accessOrder.append(id)
    }

    private func evictIfNeededLocked() {
        while accessOrder.count > maxEntryCount, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            queries[oldest] = nil
            keyToID = keyToID.filter { $0.value != oldest }
        }
    }
}

private struct BigEndianDataReader {
    private let data: Data
    private var offset: Int

    init(data: Data, offset: Int = 0) {
        self.data = data
        self.offset = offset
    }

    mutating func readUInt8() throws -> UInt8 {
        guard offset < data.count else {
            throw ReaderError.parserFailure("TTF read past end")
        }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func readInt8() throws -> Int8 {
        Int8(bitPattern: try readUInt8())
    }

    mutating func readUInt16() throws -> UInt16 {
        let bytes = try readBytes(count: 2)
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    mutating func readInt16() throws -> Int16 {
        Int16(bitPattern: try readUInt16())
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try readBytes(count: 4)
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    mutating func readInt32() throws -> Int32 {
        Int32(bitPattern: try readUInt32())
    }

    mutating func readUInt64() throws -> UInt64 {
        let high = UInt64(try readUInt32())
        let low = UInt64(try readUInt32())
        return (high << 32) | low
    }

    mutating func readASCII(length: Int) throws -> String {
        let bytes = try readBytes(count: length)
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    mutating func readUInt8Array(count: Int) throws -> [Int] {
        guard count >= 0 else { return [] }
        return try (0..<count).map { _ in Int(try readUInt8()) }
    }

    mutating func readUInt16Array(count: Int) throws -> [UInt16] {
        guard count >= 0 else { return [] }
        return try (0..<count).map { _ in try readUInt16() }
    }

    mutating func readInt16Array(count: Int) throws -> [Int16] {
        guard count >= 0 else { return [] }
        return try (0..<count).map { _ in try readInt16() }
    }

    private mutating func readBytes(count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= data.count else {
            throw ReaderError.parserFailure("TTF read past end")
        }
        let range = offset..<(offset + count)
        offset += count
        return Array(data[range])
    }
}
