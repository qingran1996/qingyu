import AppKit
import CoreGraphics
import Foundation
import ImageIO
import zlib

public struct InstalledApp: Equatable, Codable, Sendable {
    public let package: String
    public let title: String
    public let iconPath: String?

    public init(package: String, title: String, iconPath: String? = nil) {
        self.package = package
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? package : trimmed
        self.iconPath = iconPath
    }
}

public struct ExtractedAPKInfo: Equatable, Sendable {
    public let package: String?
    public let title: String?
    public let iconPNG: Data?

    public init(package: String?, title: String?, iconPNG: Data?) {
        self.package = package
        self.title = title
        self.iconPNG = iconPNG
    }
}

// MARK: - Alignment-Safe Little-Endian Binary Slice

struct BinarySlice {
    let data: Data

    var count: Int { data.count }

    func u8(_ offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.startIndex + offset]
    }

    func u16(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    func u64(_ offset: Int) -> UInt64? {
        guard let lo = u32(offset), let hi = u32(offset + 4) else { return nil }
        return UInt64(lo) | (UInt64(hi) << 32)
    }

    func subdata(_ offset: Int, _ length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset + length <= data.count else { return nil }
        let start = data.startIndex + offset
        return Data(data[start ..< start + length])
    }
}

// MARK: - Minimal Memory-Mapped ZIP / APK Archive Reader

struct APKZipArchive {
    struct Entry {
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let slice: BinarySlice
    private(set) var entries: [String: Entry] = [:]

    init?(url: URL) {
        guard let mapped = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        self.init(data: mapped)
    }

    init?(data: Data) {
        guard data.count >= 22 else { return nil }
        let s = BinarySlice(data: data)
        self.slice = s

        let minEOCD = max(0, data.count - 22 - 65535)
        var eocdOffset: Int?
        for pos in stride(from: data.count - 22, through: minEOCD, by: -1) {
            guard s.u32(pos) == 0x06054b50,
                  let commentLen = s.u16(pos + 20),
                  pos + 22 + Int(commentLen) <= data.count else { continue }
            eocdOffset = pos
            break
        }
        guard let eocd = eocdOffset,
              let rawCDSize = s.u32(eocd + 12),
              let rawCDOffset = s.u32(eocd + 16) else { return nil }

        var cdSize = Int(rawCDSize)
        var cdOffset = Int(rawCDOffset)
        if rawCDSize == 0xFFFFFFFF || rawCDOffset == 0xFFFFFFFF {
            let locator = eocd - 20
            if locator >= 0, s.u32(locator) == 0x07064b50,
               let z64Offset = s.u64(locator + 8),
               z64Offset <= UInt64(Int.max),
               s.u32(Int(z64Offset)) == 0x06064b50,
               let size64 = s.u64(Int(z64Offset) + 40),
               let off64 = s.u64(Int(z64Offset) + 48),
               size64 <= UInt64(Int.max), off64 <= UInt64(Int.max) {
                cdSize = Int(size64)
                cdOffset = Int(off64)
            }
        }
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= data.count else { return nil }

        var cursor = cdOffset
        let cdEnd = cdOffset + cdSize
        var map = [String: Entry]()
        while cursor + 46 <= cdEnd {
            guard s.u32(cursor) == 0x02014b50,
                  let method = s.u16(cursor + 10),
                  let comp32 = s.u32(cursor + 20),
                  let uncomp32 = s.u32(cursor + 24),
                  let nameLen = s.u16(cursor + 28),
                  let extraLen = s.u16(cursor + 30),
                  let commentLen = s.u16(cursor + 32),
                  let local32 = s.u32(cursor + 42) else { break }

            let next = cursor + 46 + Int(nameLen) + Int(extraLen) + Int(commentLen)
            guard next <= cdEnd,
                  let nameBytes = s.subdata(cursor + 46, Int(nameLen)) else { break }
            let name = String(decoding: nameBytes, as: UTF8.self)

            var compSize = Int(comp32)
            var uncompSize = Int(uncomp32)
            var localOff = Int(local32)
            if comp32 == 0xFFFFFFFF || uncomp32 == 0xFFFFFFFF || local32 == 0xFFFFFFFF {
                var ePos = cursor + 46 + Int(nameLen)
                let eEnd = ePos + Int(extraLen)
                while ePos + 4 <= eEnd {
                    guard let tag = s.u16(ePos), let sz = s.u16(ePos + 2) else { break }
                    var field = ePos + 4
                    let fieldEnd = min(eEnd, field + Int(sz))
                    if tag == 0x0001 {
                        if uncomp32 == 0xFFFFFFFF, let v = s.u64(field), field + 8 <= fieldEnd {
                            uncompSize = Int(clamping: v); field += 8
                        }
                        if comp32 == 0xFFFFFFFF, let v = s.u64(field), field + 8 <= fieldEnd {
                            compSize = Int(clamping: v); field += 8
                        }
                        if local32 == 0xFFFFFFFF, let v = s.u64(field), field + 8 <= fieldEnd {
                            localOff = Int(clamping: v)
                        }
                        break
                    }
                    ePos = fieldEnd
                }
            }
            if !name.isEmpty, !name.hasSuffix("/") {
                map[name] = Entry(method: method, compressedSize: compSize,
                                  uncompressedSize: uncompSize, localHeaderOffset: localOff)
            }
            cursor = next
        }
        self.entries = map
    }

    func contains(_ path: String) -> Bool {
        entries[path] != nil
    }

    func extract(_ path: String, maxBytes: Int = 64 * 1024 * 1024) -> Data? {
        guard let entry = entries[path],
              entry.compressedSize >= 0, entry.uncompressedSize >= 0,
              entry.compressedSize <= maxBytes, entry.uncompressedSize <= maxBytes,
              slice.u32(entry.localHeaderOffset) == 0x04034b50,
              let localNameLen = slice.u16(entry.localHeaderOffset + 26),
              let localExtraLen = slice.u16(entry.localHeaderOffset + 28) else { return nil }
        let payloadOffset = entry.localHeaderOffset + 30 + Int(localNameLen) + Int(localExtraLen)
        guard let raw = slice.subdata(payloadOffset, entry.compressedSize) else { return nil }

        switch entry.method {
        case 0:
            return raw
        case 8:
            return Self.inflateRawDeflate(raw, expectedSize: entry.uncompressedSize, maxBytes: maxBytes)
        default:
            return nil
        }
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int, maxBytes: Int) -> Data? {
        if compressed.isEmpty { return expectedSize == 0 ? Data() : nil }
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }

        let initialCapacity = min(max(expectedSize, compressed.count * 2, 4096), maxBytes)
        var output = Data(count: initialCapacity)
        var totalWritten = 0

        let status: Int32 = compressed.withUnsafeBytes { srcBuf in
            guard let srcBase = srcBuf.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
            stream.avail_in = uInt(compressed.count)

            while true {
                if totalWritten >= output.count {
                    guard output.count < maxBytes else { return Z_MEM_ERROR }
                    output.count = min(maxBytes, max(output.count * 2, 4096))
                }
                let currentCount = output.count
                let step = output.withUnsafeMutableBytes { dstBuf -> Int32 in
                    guard let dstBase = dstBuf.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = dstBase.advanced(by: totalWritten)
                    stream.avail_out = uInt(currentCount - totalWritten)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                totalWritten = Int(stream.total_out)
                if step == Z_STREAM_END { return Z_STREAM_END }
                if step != Z_OK { return step }
                if stream.avail_in == 0 && stream.avail_out > 0 { break }
            }
            return Z_STREAM_END
        }
        guard status == Z_STREAM_END else { return nil }
        output.count = totalWritten
        return output
    }
}

// MARK: - Android AXML / ARSC String Pool & Binary XML

struct AXMLStringPool {
    private let slice: BinarySlice
    private let chunkStart: Int
    private let chunkEnd: Int
    private let stringCount: Int
    private let offsetsStart: Int
    private let stringsStart: Int
    private let isUTF8: Bool

    init?(slice: BinarySlice, offset: Int) {
        guard slice.u16(offset) == 0x0001,
              let headerSize = slice.u16(offset + 2), headerSize >= 28,
              let chunkSize = slice.u32(offset + 4),
              let count = slice.u32(offset + 8),
              let flags = slice.u32(offset + 16),
              let strStart = slice.u32(offset + 20) else { return nil }
        let end = offset + Int(chunkSize)
        guard end <= slice.count,
              offset + Int(headerSize) + Int(count) * 4 <= end else { return nil }
        self.slice = slice
        self.chunkStart = offset
        self.chunkEnd = end
        self.stringCount = Int(count)
        self.offsetsStart = offset + Int(headerSize)
        self.stringsStart = offset + Int(strStart)
        self.isUTF8 = (flags & 0x00000100) != 0
    }

    func string(at index: Int) -> String? {
        guard index >= 0, index < stringCount,
              let rel = slice.u32(offsetsStart + index * 4) else { return nil }
        var pos = stringsStart + Int(rel)
        guard pos >= chunkStart, pos < chunkEnd else { return nil }

        if isUTF8 {
            guard let c0 = slice.u8(pos) else { return nil }
            pos += (c0 & 0x80) != 0 ? 2 : 1
            guard let b0 = slice.u8(pos) else { return nil }
            let byteLen: Int
            if (b0 & 0x80) != 0 {
                guard let b1 = slice.u8(pos + 1) else { return nil }
                byteLen = ((Int(b0) & 0x7F) << 8) | Int(b1)
                pos += 2
            } else {
                byteLen = Int(b0)
                pos += 1
            }
            guard let bytes = slice.subdata(pos, byteLen) else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        } else {
            guard let u0 = slice.u16(pos) else { return nil }
            let charLen: Int
            if (u0 & 0x8000) != 0 {
                guard let u1 = slice.u16(pos + 2) else { return nil }
                charLen = ((Int(u0) & 0x7FFF) << 16) | Int(u1)
                pos += 4
            } else {
                charLen = Int(u0)
                pos += 2
            }
            guard charLen >= 0, pos + charLen * 2 <= chunkEnd else { return nil }
            var units = [UInt16]()
            units.reserveCapacity(charLen)
            for i in 0..<charLen {
                guard let unit = slice.u16(pos + i * 2) else { return nil }
                units.append(unit)
            }
            return String(utf16CodeUnits: units, count: units.count)
        }
    }
}

struct AXMLDocument {
    struct Attribute {
        let name: String
        let resourceID: UInt32
        let rawString: String?
        let dataType: UInt8
        let data: UInt32

        func matches(_ attrName: String, id: UInt32 = 0) -> Bool {
            (id != 0 && resourceID == id) || name == attrName
        }

        func stringValue(in pool: AXMLStringPool) -> String? {
            if dataType == 0x03 {
                return pool.string(at: Int(data)) ?? rawString
            }
            return rawString
        }

        var referenceID: UInt32? {
            (dataType == 0x01 && data != 0) ? data : nil
        }

        var boolValue: Bool? {
            if dataType == 0x12 { return data != 0 }
            if let s = rawString?.lowercased() {
                if s == "true" { return true }
                if s == "false" { return false }
            }
            return nil
        }

        var colorARGB: UInt32? {
            if (0x1c...0x1f).contains(dataType) { return data }
            if let raw = rawString, let parsed = APKMetadata.parseHexColor(raw) { return parsed }
            return nil
        }

        func floatValue(in pool: AXMLStringPool) -> CGFloat? {
            if dataType == 0x04 {
                return CGFloat(Float(bitPattern: data))
            }
            if dataType == 0x05 {
                // Android complex dimension float mantissa in upper 24 bits, radix in bits 4..5.
                let radixShift: [CGFloat] = [23, 15, 7, 0]
                let radix = Int((data >> 4) & 0x3)
                let mantissa = Int32(bitPattern: data & 0xFFFFFF00) >> 8
                return CGFloat(mantissa) / pow(2.0, radixShift[radix])
            }
            if dataType == 0x10 || dataType == 0x11 {
                return CGFloat(Int32(bitPattern: data))
            }
            if let str = stringValue(in: pool) {
                let clean = str.replacingOccurrences(of: "dp", with: "")
                    .replacingOccurrences(of: "dip", with: "")
                    .replacingOccurrences(of: "px", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if let val = Double(clean) { return CGFloat(val) }
            }
            return nil
        }
    }

    struct Node {
        let name: String
        let attributes: [Attribute]
        var children: [Node] = []

        func attribute(_ attrName: String, id: UInt32 = 0) -> Attribute? {
            attributes.first { $0.matches(attrName, id: id) }
        }
    }

    let pool: AXMLStringPool
    let root: Node

    init?(data: Data) {
        let s = BinarySlice(data: data)
        guard s.u16(0) == 0x0003,
              let rootHeader = s.u16(2), rootHeader >= 8,
              let totalSize = s.u32(4) else { return nil }
        let end = min(s.count, Int(totalSize))
        var cursor = Int(rootHeader)
        var stringPool: AXMLStringPool?
        var resourceMap = [UInt32]()
        var stack = [Node]()
        var finishedRoot: Node?

        while cursor + 8 <= end {
            guard let chunkType = s.u16(cursor),
                  let headerSize = s.u16(cursor + 2),
                  let chunkSize = s.u32(cursor + 4),
                  chunkSize >= 8, cursor + Int(chunkSize) <= end else { break }

            switch chunkType {
            case 0x0001:
                stringPool = AXMLStringPool(slice: s, offset: cursor)
            case 0x0180:
                let count = max(0, (Int(chunkSize) - Int(headerSize)) / 4)
                resourceMap.removeAll(keepingCapacity: true)
                for i in 0..<count {
                    resourceMap.append(s.u32(cursor + Int(headerSize) + i * 4) ?? 0)
                }
            case 0x0102:
                guard let pool = stringPool else { break }
                let ext = cursor + Int(headerSize)
                guard let nameIdx = s.u32(ext + 4),
                      let attrStart = s.u16(ext + 8),
                      let attrSize = s.u16(ext + 10), attrSize >= 20,
                      let attrCount = s.u16(ext + 12) else { break }
                let elemName = pool.string(at: Int(nameIdx)) ?? ""
                var attrs = [Attribute]()
                attrs.reserveCapacity(Int(attrCount))
                for i in 0..<Int(attrCount) {
                    let aBase = ext + Int(attrStart) + i * Int(attrSize)
                    guard aBase + 20 <= cursor + Int(chunkSize),
                          let aNameIdx = s.u32(aBase + 4),
                          let rawIdx = s.u32(aBase + 8),
                          let dType = s.u8(aBase + 15),
                          let dVal = s.u32(aBase + 16) else { continue }
                    let aName = pool.string(at: Int(aNameIdx)) ?? ""
                    let resID = Int(aNameIdx) < resourceMap.count ? resourceMap[Int(aNameIdx)] : 0
                    let rawStr = rawIdx == 0xFFFFFFFF ? nil : pool.string(at: Int(rawIdx))
                    attrs.append(Attribute(name: aName, resourceID: resID, rawString: rawStr, dataType: dType, data: dVal))
                }
                stack.append(Node(name: elemName, attributes: attrs))
            case 0x0103:
                guard let popped = stack.popLast() else { break }
                if stack.isEmpty {
                    finishedRoot = popped
                } else {
                    stack[stack.count - 1].children.append(popped)
                }
            default:
                break
            }
            cursor += Int(chunkSize)
        }
        while stack.count > 1, let popped = stack.popLast() {
            stack[stack.count - 1].children.append(popped)
        }
        if finishedRoot == nil { finishedRoot = stack.last }
        guard let pool = stringPool, let rootNode = finishedRoot else { return nil }
        self.pool = pool
        self.root = rootNode
    }
}

// MARK: - Android resources.arsc Lookup

struct ARSCResourceTable {
    struct Config {
        let language: String
        let region: String
        let script: String
        let density: UInt16

        var localeScore: Int {
            let lang = language.lowercased()
            let reg = region.uppercased()
            let scr = script.lowercased()
            if lang == "zh" {
                if scr == "hans" || reg == "CN" || reg == "SG" { return 100 }
                if scr.isEmpty && reg.isEmpty { return 95 }
                return 85
            }
            if lang.isEmpty { return 70 }
            if lang == "en" { return 60 }
            return 40
        }

        var densityScore: Int {
            switch density {
            case 640: return 100 // xxxhdpi
            case 480: return 95  // xxhdpi
            case 560, 420, 400, 360: return 90
            case 320: return 85  // xhdpi
            case 280, 240: return 75 // hdpi
            case 213, 160: return 65 // tvdpi / mdpi
            case 0: return 60    // default
            case 120: return 50  // ldpi
            case 0xFFFE: return 45 // anydpi
            default: return 40
            }
        }
    }

    struct ResolvedValue {
        let config: Config
        let dataType: UInt8
        let data: UInt32
        let stringValue: String?
    }

    private struct PackageSlice {
        let id: UInt32
        let subchunksStart: Int
        let packageEnd: Int
    }

    private let slice: BinarySlice
    private let valuePool: AXMLStringPool
    private let packages: [PackageSlice]

    init?(data: Data) {
        let s = BinarySlice(data: data)
        guard s.u16(0) == 0x0002,
              let headerSize = s.u16(2), headerSize >= 12,
              let totalSize = s.u32(4) else { return nil }
        let end = min(s.count, Int(totalSize))
        var cursor = Int(headerSize)
        var pool: AXMLStringPool?
        var pkgs = [PackageSlice]()

        while cursor + 8 <= end {
            guard let cType = s.u16(cursor),
                  let cHeader = s.u16(cursor + 2),
                  let cSize = s.u32(cursor + 4),
                  cSize >= 8, cursor + Int(cSize) <= end else { break }
            if cType == 0x0001, pool == nil {
                pool = AXMLStringPool(slice: s, offset: cursor)
            } else if cType == 0x0200, let pkgID = s.u32(cursor + 8) {
                pkgs.append(PackageSlice(id: pkgID, subchunksStart: cursor + Int(cHeader), packageEnd: cursor + Int(cSize)))
            }
            cursor += Int(cSize)
        }
        guard let globalPool = pool else { return nil }
        self.slice = s
        self.valuePool = globalPool
        self.packages = pkgs
    }

    func lookup(_ resID: UInt32) -> [ResolvedValue] {
        let targetPkg = (resID >> 24) & 0xFF
        let targetType = UInt8((resID >> 16) & 0xFF)
        let targetEntry = UInt16(resID & 0xFFFF)
        guard targetPkg != 0, targetType != 0 else { return [] }

        var results = [ResolvedValue]()
        for pkg in packages where pkg.id == targetPkg {
            var cursor = pkg.subchunksStart
            while cursor + 8 <= pkg.packageEnd {
                guard let cType = slice.u16(cursor),
                      let cHeader = slice.u16(cursor + 2),
                      let cSize = slice.u32(cursor + 4),
                      cSize >= 8, cursor + Int(cSize) <= pkg.packageEnd else { break }
                if cType == 0x0201, slice.u8(cursor + 8) == targetType {
                    if let hit = readEntry(inTypeChunk: cursor, headerSize: Int(cHeader),
                                           chunkEnd: cursor + Int(cSize), entryIndex: targetEntry) {
                        results.append(hit)
                    }
                }
                cursor += Int(cSize)
            }
        }
        return results
    }

    private func readEntry(inTypeChunk chunk: Int, headerSize: Int, chunkEnd: Int, entryIndex: UInt16) -> ResolvedValue? {
        guard let flags = slice.u8(chunk + 9),
              let entryCount = slice.u32(chunk + 12),
              let entriesStart = slice.u32(chunk + 16) else { return nil }
        let config = parseConfig(at: chunk + 20, limit: chunk + headerSize)
        let tableStart = chunk + headerSize
        let dataArea = chunk + Int(entriesStart)
        guard tableStart <= dataArea, dataArea <= chunkEnd else { return nil }

        let isSparse = (flags & 0x01) != 0
        let isOffset16 = (flags & 0x02) != 0
        var entryOffset: Int?

        if isSparse {
            let count = Int(entryCount)
            guard tableStart + count * 4 <= dataArea else { return nil }
            for i in 0..<count {
                let itemPos = tableStart + i * 4
                guard let idx = slice.u16(itemPos), let off16 = slice.u16(itemPos + 2) else { break }
                if idx == entryIndex {
                    entryOffset = dataArea + Int(off16) * 4
                    break
                }
                if idx > entryIndex { break }
            }
        } else if isOffset16 {
            guard UInt32(entryIndex) < entryCount else { return nil }
            guard let rel16 = slice.u16(tableStart + Int(entryIndex) * 2), rel16 != 0xFFFF else { return nil }
            entryOffset = dataArea + Int(rel16) * 4
        } else {
            guard UInt32(entryIndex) < entryCount else { return nil }
            guard let rel32 = slice.u32(tableStart + Int(entryIndex) * 4), rel32 != 0xFFFFFFFF else { return nil }
            entryOffset = dataArea + Int(rel32)
        }

        guard let ePos = entryOffset, ePos + 8 <= chunkEnd,
              let eSize = slice.u16(ePos),
              let eFlags = slice.u16(ePos + 2) else { return nil }

        let dataType: UInt8
        let dataVal: UInt32
        if (eFlags & 0x0008) != 0 {
            // Compact entry (aapt2 --enable-compact-entries)
            dataType = UInt8((eFlags >> 8) & 0xFF)
            guard let v = slice.u32(ePos + 4) else { return nil }
            dataVal = v
        } else {
            // Skip bag / complex map entries (eFlags & 0x0001 != 0)
            guard (eFlags & 0x0001) == 0 else { return nil }
            let valPos = ePos + max(8, Int(eSize))
            guard valPos + 8 <= chunkEnd,
                  let t = slice.u8(valPos + 3),
                  let v = slice.u32(valPos + 4) else { return nil }
            dataType = t
            dataVal = v
        }

        let str = dataType == 0x03 ? valuePool.string(at: Int(dataVal)) : nil
        return ResolvedValue(config: config, dataType: dataType, data: dataVal, stringValue: str)
    }

    private func parseConfig(at offset: Int, limit: Int) -> Config {
        guard let cfgSize = slice.u32(offset), cfgSize >= 16, offset + 16 <= limit else {
            return Config(language: "", region: "", script: "", density: 0)
        }
        let lang = unpackLocaleCode(b0: slice.u8(offset + 8) ?? 0, b1: slice.u8(offset + 9) ?? 0, base: 0x61)
        let reg = unpackLocaleCode(b0: slice.u8(offset + 10) ?? 0, b1: slice.u8(offset + 11) ?? 0, base: 0x30)
        let density = slice.u16(offset + 14) ?? 0
        var script = ""
        if cfgSize >= 40, offset + 40 <= limit, let scriptBytes = slice.subdata(offset + 36, 4) {
            let trimmed = scriptBytes.prefix { $0 != 0 }
            if !trimmed.isEmpty { script = String(decoding: trimmed, as: UTF8.self) }
        }
        return Config(language: lang, region: reg, script: script, density: density)
    }

    private func unpackLocaleCode(b0: UInt8, b1: UInt8, base: UInt8) -> String {
        if b0 == 0 { return "" }
        if (b0 & 0x80) != 0 {
            let c1 = base + (b1 & 0x1F)
            let c2 = base + (((b1 & 0xE0) >> 5) | ((b0 & 0x03) << 3))
            let c3 = base + ((b0 & 0x7C) >> 2)
            return String(bytes: [c1, c2, c3], encoding: .ascii) ?? ""
        }
        let bytes = [b0, b1].filter { $0 != 0 }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}

// MARK: - High-Level APK Metadata & Adaptive / Raster Icon Extractor

public enum APKMetadata {
    private enum ValueRef: Equatable {
        case literal(String)
        case resource(UInt32)
        case color(UInt32)
    }

    private struct APKUnit {
        let archive: APKZipArchive
        let table: ARSCResourceTable?
    }

    public static func extract(from apkURLs: [URL]) -> ExtractedAPKInfo {
        let units: [APKUnit] = apkURLs.compactMap { url in
            guard let archive = APKZipArchive(url: url) else { return nil }
            let arsc = archive.extract("resources.arsc").flatMap(ARSCResourceTable.init(data:))
            return APKUnit(archive: archive, table: arsc)
        }
        return extract(units: units)
    }

    public static func extract(from apkDataList: [Data]) -> ExtractedAPKInfo {
        let units: [APKUnit] = apkDataList.compactMap { data in
            guard let archive = APKZipArchive(data: data) else { return nil }
            let arsc = archive.extract("resources.arsc").flatMap(ARSCResourceTable.init(data:))
            return APKUnit(archive: archive, table: arsc)
        }
        return extract(units: units)
    }

    private static func extract(units: [APKUnit]) -> ExtractedAPKInfo {
        guard !units.isEmpty else { return ExtractedAPKInfo(package: nil, title: nil, iconPNG: nil) }
        guard let manifestData = units.lazy.compactMap({ $0.archive.extract("AndroidManifest.xml", maxBytes: 8 * 1024 * 1024) }).first,
              let doc = AXMLDocument(data: manifestData),
              doc.root.name == "manifest" else {
            return ExtractedAPKInfo(package: nil, title: nil, iconPNG: nil)
        }

        let pkg = doc.root.attribute("package")?.stringValue(in: doc.pool)
        guard let appNode = doc.root.children.first(where: { $0.name == "application" }) else {
            return ExtractedAPKInfo(package: pkg, title: nil, iconPNG: nil)
        }

        let appLabel = valueRef(from: appNode.attribute("label", id: 0x01010001), pool: doc.pool)
        let appIcon = valueRef(from: appNode.attribute("icon", id: 0x01010002), pool: doc.pool)
        let appRoundIcon = valueRef(from: appNode.attribute("roundIcon", id: 0x0101052c), pool: doc.pool)

        var launcherLabel: ValueRef?
        var launcherIcon: ValueRef?
        var launcherRoundIcon: ValueRef?
        var foundPrimaryLauncher = false

        for child in appNode.children where child.name == "activity" || child.name == "activity-alias" {
            if child.attribute("enabled", id: 0x0101000e)?.boolValue == false { continue }
            var isMainLauncher = false
            var isLeanback = false
            for filter in child.children where filter.name == "intent-filter" {
                let hasMain = filter.children.contains {
                    $0.name == "action" && $0.attribute("name", id: 0x01010003)?.stringValue(in: doc.pool) == "android.intent.action.MAIN"
                }
                guard hasMain else { continue }
                let categories = filter.children.filter { $0.name == "category" }
                    .compactMap { $0.attribute("name", id: 0x01010003)?.stringValue(in: doc.pool) }
                if categories.contains("android.intent.category.LAUNCHER") {
                    isMainLauncher = true
                    break
                } else if categories.contains("android.intent.category.LEANBACK_LAUNCHER") {
                    isLeanback = true
                }
            }
            if isMainLauncher || (!foundPrimaryLauncher && isLeanback) {
                launcherLabel = valueRef(from: child.attribute("label", id: 0x01010001), pool: doc.pool)
                launcherIcon = valueRef(from: child.attribute("icon", id: 0x01010002), pool: doc.pool)
                launcherRoundIcon = valueRef(from: child.attribute("roundIcon", id: 0x0101052c), pool: doc.pool)
                if isMainLauncher {
                    foundPrimaryLauncher = true
                    break
                }
            }
        }

        let resolvedAppTitle = appLabel.flatMap { resolveString($0, units: units) }
        let resolvedLauncherTitle = launcherLabel.flatMap { resolveString($0, units: units) }
        let finalTitle = chooseDisplayTitle(appTitle: resolvedAppTitle, launcherTitle: resolvedLauncherTitle, package: pkg)

        var iconCandidates = [ValueRef]()
        for candidate in [launcherIcon, appIcon, launcherRoundIcon, appRoundIcon].compactMap({ $0 }) {
            if !iconCandidates.contains(candidate) { iconCandidates.append(candidate) }
        }
        var finalIcon: Data?
        for ref in iconCandidates {
            if let png = resolveIconPNG(ref, units: units) {
                finalIcon = png
                break
            }
        }

        return ExtractedAPKInfo(package: pkg, title: finalTitle, iconPNG: finalIcon)
    }

    private static func chooseDisplayTitle(appTitle: String?, launcherTitle: String?, package: String?) -> String? {
        let cleanApp = appTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        let cleanLauncher = launcherTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        if let l = cleanLauncher {
            // Prefer application title if the activity label is a raw Java class name.
            if let a = cleanApp, (l.contains(".") && !a.contains(".")) || l == package {
                return a
            }
            return l
        }
        return cleanApp
    }

    private static func valueRef(from attr: AXMLDocument.Attribute?, pool: AXMLStringPool) -> ValueRef? {
        guard let attr else { return nil }
        if let id = attr.referenceID { return .resource(id) }
        if let color = attr.colorARGB { return .color(color) }
        if let str = attr.stringValue(in: pool)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            return .literal(str)
        }
        return nil
    }

    private static func resolveTerminalValues(_ ref: ValueRef, units: [APKUnit], depth: Int = 0) -> [ARSCResourceTable.ResolvedValue] {
        guard depth < 7 else { return [] }
        switch ref {
        case .literal(let text):
            let cfg = ARSCResourceTable.Config(language: "", region: "", script: "", density: 0)
            return [ARSCResourceTable.ResolvedValue(config: cfg, dataType: 0x03, data: 0, stringValue: text)]
        case .color(let argb):
            let cfg = ARSCResourceTable.Config(language: "", region: "", script: "", density: 0)
            return [ARSCResourceTable.ResolvedValue(config: cfg, dataType: 0x1c, data: argb, stringValue: nil)]
        case .resource(let resID):
            let direct = units.flatMap { $0.table?.lookup(resID) ?? [] }
            var out = [ARSCResourceTable.ResolvedValue]()
            for item in direct {
                if item.dataType == 0x01, item.data != 0, item.data != resID {
                    out.append(contentsOf: resolveTerminalValues(.resource(item.data), units: units, depth: depth + 1))
                } else {
                    out.append(item)
                }
            }
            return out
        }
    }

    private static func resolveString(_ ref: ValueRef, units: [APKUnit]) -> String? {
        let candidates = resolveTerminalValues(ref, units: units)
            .compactMap { entry -> (score: Int, value: String)? in
                guard let s = entry.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
                    return nil
                }
                return (entry.config.localeScore, s)
            }
            .sorted { $0.score > $1.score }
        return candidates.first?.value
    }

    private static func extractFile(_ path: String, units: [APKUnit]) -> Data? {
        for unit in units {
            if let bytes = unit.archive.extract(path, maxBytes: 16 * 1024 * 1024) {
                return bytes
            }
        }
        return nil
    }

    private static func resolveIconPNG(_ ref: ValueRef, units: [APKUnit]) -> Data? {
        let entries = resolveTerminalValues(ref, units: units)
        var rasterPaths = [(score: Int, path: String)]()
        var xmlPaths = [String]()

        for entry in entries {
            guard let path = entry.stringValue, !path.isEmpty else { continue }
            let lower = path.lowercased()
            if lower.hasSuffix(".9.png") { continue }
            if lower.hasSuffix(".png") || lower.hasSuffix(".webp") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
                rasterPaths.append((entry.config.densityScore, path))
            } else if lower.hasSuffix(".xml") {
                if !xmlPaths.contains(path) { xmlPaths.append(path) }
            }
        }

        rasterPaths.sort { $0.score > $1.score }
        var fallbackImage: CGImage?
        for item in rasterPaths {
            guard let bytes = extractFile(item.path, units: units),
                  let cg = decodeCGImage(from: bytes) else { continue }
            if cg.width >= 96 && cg.height >= 96 {
                return encodeNormalizedPNG(cg, maxDimension: 256)
            }
            if fallbackImage == nil || cg.width > (fallbackImage?.width ?? 0) {
                fallbackImage = cg
            }
        }

        for xmlPath in xmlPaths {
            guard let xmlBytes = extractFile(xmlPath, units: units),
                  let xmlDoc = AXMLDocument(data: xmlBytes),
                  let rendered = renderXMLDrawable(doc: xmlDoc, units: units, canvasSize: 256, depth: 0) else {
                continue
            }
            return encodeNormalizedPNG(rendered, maxDimension: 256)
        }

        if let fallbackImage {
            return encodeNormalizedPNG(fallbackImage, maxDimension: 256)
        }
        return nil
    }

    // MARK: - Adaptive Icon / Drawable XML Rendering

    private static func renderDrawableRef(_ ref: ValueRef, units: [APKUnit], canvasSize: Int, depth: Int) -> CGImage? {
        guard depth < 6 else { return nil }
        let entries = resolveTerminalValues(ref, units: units)
        if let colorEntry = entries.first(where: { (0x1c...0x1f).contains($0.dataType) }) {
            return renderSolidColor(colorEntry.data, size: canvasSize)
        }
        let sorted = entries.sorted { $0.config.densityScore > $1.config.densityScore }
        for entry in sorted {
            guard let path = entry.stringValue else { continue }
            let lower = path.lowercased()
            if lower.hasSuffix(".9.png") { continue }
            if lower.hasSuffix(".png") || lower.hasSuffix(".webp") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
                if let bytes = extractFile(path, units: units), let img = decodeCGImage(from: bytes) {
                    return img
                }
            } else if lower.hasSuffix(".xml") {
                if let bytes = extractFile(path, units: units),
                   let doc = AXMLDocument(data: xmlBytes(bytes)),
                   let img = renderXMLDrawable(doc: doc, units: units, canvasSize: canvasSize, depth: depth + 1) {
                    return img
                }
            }
        }
        return nil
    }

    private static func xmlBytes(_ data: Data) -> Data { data }

    private static func renderXMLDrawable(doc: AXMLDocument, units: [APKUnit], canvasSize: Int, depth: Int) -> CGImage? {
        guard depth < 6 else { return nil }
        switch doc.root.name {
        case "adaptive-icon":
            let bgLayer = doc.root.children.first { $0.name == "background" }
                .flatMap { renderLayerNode($0, pool: doc.pool, units: units, canvasSize: canvasSize, depth: depth + 1) }
            let fgLayer = doc.root.children.first { $0.name == "foreground" }
                .flatMap { renderLayerNode($0, pool: doc.pool, units: units, canvasSize: canvasSize, depth: depth + 1) }
            guard bgLayer != nil || fgLayer != nil else { return nil }
            return compositeAdaptiveIcon(background: bgLayer, foreground: fgLayer, size: canvasSize)

        case "inset", "bitmap", "nine-patch":
            if let ref = valueRef(from: doc.root.attribute("drawable", id: 0x01010199) ?? doc.root.attribute("src", id: 0x01010119), pool: doc.pool) {
                return renderDrawableRef(ref, units: units, canvasSize: canvasSize, depth: depth + 1)
            }
            if let child = doc.root.children.first {
                return renderInlineDrawableNode(child, pool: doc.pool, units: units, canvasSize: canvasSize, depth: depth + 1)
            }
            return nil

        case "layer-list":
            guard let ctx = makeBitmapContext(size: canvasSize) else { return nil }
            var drewAny = false
            for item in doc.root.children where item.name == "item" {
                if let img = renderLayerNode(item, pool: doc.pool, units: units, canvasSize: canvasSize, depth: depth + 1) {
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
                    drewAny = true
                }
            }
            return drewAny ? ctx.makeImage() : nil

        default:
            return renderInlineDrawableNode(doc.root, pool: doc.pool, units: units, canvasSize: canvasSize, depth: depth)
        }
    }

    private static func renderLayerNode(_ node: AXMLDocument.Node, pool: AXMLStringPool,
                                        units: [APKUnit], canvasSize: Int, depth: Int) -> CGImage? {
        if let ref = valueRef(from: node.attribute("drawable", id: 0x01010199) ?? node.attribute("src", id: 0x01010119), pool: pool) {
            return renderDrawableRef(ref, units: units, canvasSize: canvasSize, depth: depth + 1)
        }
        if let child = node.children.first {
            return renderInlineDrawableNode(child, pool: pool, units: units, canvasSize: canvasSize, depth: depth + 1)
        }
        return nil
    }

    private static func renderInlineDrawableNode(_ node: AXMLDocument.Node, pool: AXMLStringPool,
                                                 units: [APKUnit], canvasSize: Int, depth: Int) -> CGImage? {
        switch node.name {
        case "color":
            if let ref = valueRef(from: node.attribute("color", id: 0x010101a5), pool: pool),
               let argb = resolveColor(ref, units: units) {
                return renderSolidColor(argb, size: canvasSize)
            }
            return nil
        case "shape":
            if let solid = node.children.first(where: { $0.name == "solid" }),
               let ref = valueRef(from: solid.attribute("color", id: 0x010101a5), pool: pool),
               let argb = resolveColor(ref, units: units) {
                return renderSolidColor(argb, size: canvasSize)
            }
            if let grad = node.children.first(where: { $0.name == "gradient" }) {
                let startC = valueRef(from: grad.attribute("startColor", id: 0x0101019d), pool: pool)
                    .flatMap { resolveColor($0, units: units) }
                let endC = valueRef(from: grad.attribute("endColor", id: 0x0101019e), pool: pool)
                    .flatMap { resolveColor($0, units: units) }
                if let s = startC ?? endC {
                    return renderGradientColor(start: s, end: endC ?? s, size: canvasSize)
                }
            }
            return nil
        case "vector":
            return VectorDrawableRenderer.render(vectorNode: node, pool: pool, size: canvasSize) { attr in
                guard let ref = valueRef(from: attr, pool: pool) else { return nil }
                return resolveColor(ref, units: units)
            }
        case "inset", "bitmap":
            return renderLayerNode(node, pool: pool, units: units, canvasSize: canvasSize, depth: depth + 1)
        default:
            return nil
        }
    }

    private static func resolveColor(_ ref: ValueRef, units: [APKUnit]) -> UInt32? {
        for entry in resolveTerminalValues(ref, units: units) {
            if (0x1c...0x1f).contains(entry.dataType) { return entry.data }
            if let str = entry.stringValue, let c = parseHexColor(str) { return c }
        }
        return nil
    }

    static func parseHexColor(_ raw: String) -> UInt32? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let hex = String(trimmed.dropFirst())
        guard let value = UInt32(hex, radix: 16) else { return nil }
        switch hex.count {
        case 6: return 0xFF000000 | value
        case 8: return value
        case 3:
            let r = (value >> 8) & 0xF, g = (value >> 4) & 0xF, b = value & 0xF
            return 0xFF000000 | (r * 17 << 16) | (g * 17 << 8) | (b * 17)
        case 4:
            let a = (value >> 12) & 0xF, r = (value >> 8) & 0xF, g = (value >> 4) & 0xF, b = value & 0xF
            return (a * 17 << 24) | (r * 17 << 16) | (g * 17 << 8) | (b * 17)
        default:
            return nil
        }
    }

    private static func compositeAdaptiveIcon(background: CGImage?, foreground: CGImage?, size: Int) -> CGImage? {
        guard let ctx = makeBitmapContext(size: size) else { return nil }
        let s = CGFloat(size)
        // Android Adaptive Icons use a 108dp canvas with central ~78dp visible mask window.
        let fullSpan = s * (108.0 / 78.0)
        let inset = (s - fullSpan) / 2.0
        let layerRect = CGRect(x: inset, y: inset, width: fullSpan, height: fullSpan)
        ctx.interpolationQuality = .high
        if let background {
            ctx.draw(background, in: layerRect)
        } else {
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        }
        if let foreground {
            ctx.draw(foreground, in: layerRect)
        }
        return ctx.makeImage()
    }

    private static func renderSolidColor(_ argb: UInt32, size: Int) -> CGImage? {
        guard let ctx = makeBitmapContext(size: size) else { return nil }
        ctx.setFillColor(cgColor(fromARGB: argb))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return ctx.makeImage()
    }

    private static func renderGradientColor(start: UInt32, end: UInt32, size: Int) -> CGImage? {
        guard let ctx = makeBitmapContext(size: size),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(colorsSpace: space,
                                        colors: [cgColor(fromARGB: start), cgColor(fromARGB: end)] as CFArray,
                                        locations: [0, 1]) else { return nil }
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: 0, y: CGFloat(size)),
                               end: CGPoint(x: CGFloat(size), y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        return ctx.makeImage()
    }

    static func cgColor(fromARGB argb: UInt32, alphaMultiplier: CGFloat = 1.0) -> CGColor {
        let a = CGFloat((argb >> 24) & 0xFF) / 255.0 * alphaMultiplier
        let r = CGFloat((argb >> 16) & 0xFF) / 255.0
        let g = CGFloat((argb >> 8) & 0xFF) / 255.0
        let b = CGFloat(argb & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    fileprivate static func makeBitmapContext(size: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func decodeCGImage(from data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width > 0, img.height > 0 else { return nil }
        return img
    }

    private static func encodeNormalizedPNG(_ image: CGImage, maxDimension: Int) -> Data? {
        let longest = max(image.width, image.height)
        let targetW: Int
        let targetH: Int
        if longest > maxDimension {
            let ratio = Double(maxDimension) / Double(longest)
            targetW = max(1, Int((Double(image.width) * ratio).rounded()))
            targetH = max(1, Int((Double(image.height) * ratio).rounded()))
        } else {
            targetW = image.width
            targetH = image.height
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: targetW, height: targetH, bitsPerComponent: 8,
                                  bytesPerRow: targetW * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let scaled = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: scaled)
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - Minimal Android VectorDrawable Renderer

private enum VectorDrawableRenderer {
    static func render(vectorNode: AXMLDocument.Node, pool: AXMLStringPool, size: Int,
                       resolveColor: (AXMLDocument.Attribute?) -> UInt32?) -> CGImage? {
        let vpWidth = vectorNode.attribute("viewportWidth", id: 0x01010402)?.floatValue(in: pool) ?? 108
        let vpHeight = vectorNode.attribute("viewportHeight", id: 0x01010403)?.floatValue(in: pool) ?? 108
        guard vpWidth > 0, vpHeight > 0, let ctx = APKMetadata.makeBitmapContext(size: size) else { return nil }

        // Flip Y so Android's top-left viewport coordinates render naturally in CoreGraphics.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: CGFloat(size) / vpWidth, y: -CGFloat(size) / vpHeight)

        var drew = false
        func drawChildren(of parent: AXMLDocument.Node) {
            for child in parent.children {
                if child.name == "group" {
                    ctx.saveGState()
                    let pivotX = child.attribute("pivotX", id: 0x010101b5)?.floatValue(in: pool) ?? 0
                    let pivotY = child.attribute("pivotY", id: 0x010101b6)?.floatValue(in: pool) ?? 0
                    let tx = child.attribute("translateX", id: 0x01010455)?.floatValue(in: pool) ?? 0
                    let ty = child.attribute("translateY", id: 0x01010456)?.floatValue(in: pool) ?? 0
                    let sx = child.attribute("scaleX", id: 0x01010324)?.floatValue(in: pool) ?? 1
                    let sy = child.attribute("scaleY", id: 0x01010325)?.floatValue(in: pool) ?? 1
                    let rot = child.attribute("rotation", id: 0x01010326)?.floatValue(in: pool) ?? 0
                    ctx.translateBy(x: tx + pivotX, y: ty + pivotY)
                    if rot != 0 { ctx.rotate(by: rot * .pi / 180.0) }
                    if sx != 1 || sy != 1 { ctx.scaleBy(x: sx, y: sy) }
                    ctx.translateBy(x: -pivotX, y: -pivotY)
                    drawChildren(of: child)
                    ctx.restoreGState()
                } else if child.name == "path" {
                    guard let pathStr = child.attribute("pathData", id: 0x01010405)?.stringValue(in: pool),
                          let cgPath = parseSVGPath(pathStr) else { continue }
                    if let fillARGB = resolveColor(child.attribute("fillColor", id: 0x01010404)),
                       (fillARGB >> 24) != 0 {
                        let alpha = child.attribute("fillAlpha", id: 0x0101040c)?.floatValue(in: pool) ?? 1.0
                        let evenOdd = (child.attribute("fillType", id: 0x0101051e)?.data ?? 0) == 1
                        ctx.saveGState()
                        ctx.addPath(cgPath)
                        ctx.setFillColor(APKMetadata.cgColor(fromARGB: fillARGB, alphaMultiplier: alpha))
                        ctx.drawPath(using: evenOdd ? .eoFill : .fill)
                        ctx.restoreGState()
                        drew = true
                    }
                    if let strokeARGB = resolveColor(child.attribute("strokeColor", id: 0x01010406)),
                       (strokeARGB >> 24) != 0,
                       let strokeWidth = child.attribute("strokeWidth", id: 0x01010407)?.floatValue(in: pool),
                       strokeWidth > 0 {
                        let alpha = child.attribute("strokeAlpha", id: 0x0101040b)?.floatValue(in: pool) ?? 1.0
                        ctx.saveGState()
                        ctx.addPath(cgPath)
                        ctx.setStrokeColor(APKMetadata.cgColor(fromARGB: strokeARGB, alphaMultiplier: alpha))
                        ctx.setLineWidth(strokeWidth)
                        ctx.drawPath(using: .stroke)
                        ctx.restoreGState()
                        drew = true
                    }
                }
            }
        }
        drawChildren(of: vectorNode)
        return drew ? ctx.makeImage() : nil
    }

    private static func parseSVGPath(_ input: String) -> CGPath? {
        let path = CGMutablePath()
        let chars = Array(input.utf8)
        let n = chars.count
        var idx = 0

        func skipSeparators() {
            while idx < n {
                let c = chars[idx]
                if c == 32 || c == 44 || c == 9 || c == 10 || c == 13 { idx += 1 } else { break }
            }
        }

        func nextNumber() -> CGFloat? {
            skipSeparators()
            guard idx < n else { return nil }
            let start = idx
            if chars[idx] == 43 || chars[idx] == 45 { idx += 1 }
            var hasDigits = false
            while idx < n, chars[idx] >= 48 && chars[idx] <= 57 { idx += 1; hasDigits = true }
            if idx < n, chars[idx] == 46 {
                idx += 1
                while idx < n, chars[idx] >= 48 && chars[idx] <= 57 { idx += 1; hasDigits = true }
            }
            guard hasDigits else { idx = start; return nil }
            if idx < n, chars[idx] == 101 || chars[idx] == 69 {
                let expPos = idx
                idx += 1
                if idx < n, chars[idx] == 43 || chars[idx] == 45 { idx += 1 }
                var expDigits = false
                while idx < n, chars[idx] >= 48 && chars[idx] <= 57 { idx += 1; expDigits = true }
                if !expDigits { idx = expPos }
            }
            let token = String(decoding: chars[start..<idx], as: UTF8.self)
            return Double(token).map { CGFloat($0) }
        }

        func nextFlag() -> Bool? {
            skipSeparators()
            guard idx < n else { return nil }
            if chars[idx] == 48 { idx += 1; return false }
            if chars[idx] == 49 { idx += 1; return true }
            return nil
        }

        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl: CGPoint?
        var cmd: UInt8 = 0
        var hasElements = false

        while true {
            skipSeparators()
            if idx >= n { break }
            let byte = chars[idx]
            let isLetter = (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
            if isLetter {
                cmd = byte
                idx += 1
            } else if cmd == 0 {
                break
            }

            let rel = cmd >= 97
            let upper = rel ? cmd - 32 : cmd
            switch upper {
            case 77: // M
                guard let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                current = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                subpathStart = current
                path.move(to: current)
                hasElements = true
                lastControl = nil
                cmd = rel ? 108 : 76 // Subsequent pairs are implicit L/l
            case 76: // L
                guard let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                current = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: current)
                hasElements = true
                lastControl = nil
            case 72: // H
                guard let x = nextNumber() else { return hasElements ? path : nil }
                current.x = rel ? current.x + x : x
                path.addLine(to: current)
                hasElements = true
                lastControl = nil
            case 86: // V
                guard let y = nextNumber() else { return hasElements ? path : nil }
                current.y = rel ? current.y + y : y
                path.addLine(to: current)
                hasElements = true
                lastControl = nil
            case 67: // C
                guard let x1 = nextNumber(), let y1 = nextNumber(),
                      let x2 = nextNumber(), let y2 = nextNumber(),
                      let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: end, control1: c1, control2: c2)
                current = end
                lastControl = c2
                hasElements = true
            case 83: // S
                guard let x2 = nextNumber(), let y2 = nextNumber(),
                      let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: end, control1: c1, control2: c2)
                current = end
                lastControl = c2
                hasElements = true
            case 81: // Q
                guard let x1 = nextNumber(), let y1 = nextNumber(),
                      let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: end, control: c1)
                current = end
                lastControl = c1
                hasElements = true
            case 84: // T
                guard let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: end, control: c1)
                current = end
                lastControl = c1
                hasElements = true
            case 65: // A (elliptical arc approximated into cubic segments)
                guard let rx = nextNumber(), let ry = nextNumber(),
                      let rot = nextNumber(),
                      let largeArc = nextFlag(), let sweep = nextFlag(),
                      let x = nextNumber(), let y = nextNumber() else { return hasElements ? path : nil }
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                addSVGArc(to: path, from: current, end: end, rx: abs(rx), ry: abs(ry),
                          xAxisRotationDeg: rot, largeArc: largeArc, sweep: sweep)
                current = end
                lastControl = nil
                hasElements = true
            case 90: // Z
                path.closeSubpath()
                current = subpathStart
                lastControl = nil
                cmd = 0
            default:
                return hasElements ? path : nil
            }
        }
        return hasElements ? path : nil
    }

    private static func addSVGArc(to path: CGMutablePath, from p1: CGPoint, end p2: CGPoint,
                                  rx rawRx: CGFloat, ry rawRy: CGFloat,
                                  xAxisRotationDeg: CGFloat, largeArc: Bool, sweep: Bool) {
        guard p1 != p2 else { return }
        guard rawRx > 0.0001, rawRy > 0.0001 else {
            path.addLine(to: p2)
            return
        }
        let phi = xAxisRotationDeg * .pi / 180.0
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx2 = (p1.x - p2.x) / 2.0, dy2 = (p1.y - p2.y) / 2.0
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rx = rawRx, ry = rawRy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let s = sqrt(lambda)
            rx *= s; ry *= s
        }
        let rxSq = rx * rx, rySq = ry * ry
        let x1pSq = x1p * x1p, y1pSq = y1p * y1p
        let num = max(0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let den = rxSq * y1pSq + rySq * x1pSq
        let factor = (den > 0 ? sqrt(num / den) : 0) * (largeArc == sweep ? -1 : 1)
        let cxp = factor * (rx * y1p / ry)
        let cyp = factor * (-ry * x1p / rx)
        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) / 2.0
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) / 2.0

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            let a = len > 0 ? acos(min(1, max(-1, dot / len))) : 0
            return (ux * vy - uy * vx) < 0 ? -a : a
        }

        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dTheta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        else if sweep && dTheta < 0 { dTheta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(dTheta) / (.pi / 2.0))))
        let step = dTheta / CGFloat(segments)
        let alpha = (4.0 / 3.0) * tan(step / 4.0)

        func mapPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: cosPhi * rx * x - sinPhi * ry * y + cx,
                    y: sinPhi * rx * x + cosPhi * ry * y + cy)
        }
        func mapDeriv(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
            CGPoint(x: cosPhi * rx * dx - sinPhi * ry * dy,
                    y: sinPhi * rx * dx + cosPhi * ry * dy)
        }

        var t = theta1
        for _ in 0..<segments {
            let t2 = t + step
            let pStart = mapPoint(cos(t), sin(t))
            let pEnd = mapPoint(cos(t2), sin(t2))
            let d1 = mapDeriv(-sin(t), cos(t))
            let d2 = mapDeriv(-sin(t2), cos(t2))
            let c1 = CGPoint(x: pStart.x + alpha * d1.x, y: pStart.y + alpha * d1.y)
            let c2 = CGPoint(x: pEnd.x - alpha * d2.x, y: pEnd.y - alpha * d2.y)
            path.addCurve(to: pEnd, control1: c1, control2: c2)
            t = t2
        }
    }
}

private extension String {
    var nilIfBlank: String? { isEmpty ? nil : self }
}
