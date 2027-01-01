import AppKit
import XCTest
import zlib
@testable import Engine

final class AppShortcutTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("IslandShortcutTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: - Test Helpers for Synthesizing Real Binary AXML / ARSC / ZIP APKs

    private func makeSolidPNG(size: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32
        ))
        let ptr = try XCTUnwrap(rep.bitmapData)
        for i in stride(from: 0, to: size * size * 4, by: 4) {
            ptr[i] = r; ptr[i + 1] = g; ptr[i + 2] = b; ptr[i + 3] = 255
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func u16LE(_ v: UInt16) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
    }

    private func u32LE(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }

    private func buildUTF8StringPool(_ strings: [String]) -> Data {
        var offsets = Data()
        var blob = Data()
        for s in strings {
            offsets.append(u32LE(UInt32(blob.count)))
            let utf16Len = s.utf16.count
            let utf8Bytes = Array(s.utf8)
            precondition(utf16Len < 128 && utf8Bytes.count < 128)
            blob.append(UInt8(utf16Len))
            blob.append(UInt8(utf8Bytes.count))
            blob.append(contentsOf: utf8Bytes)
            blob.append(0)
        }
        while blob.count % 4 != 0 { blob.append(0) }
        let headerSize: UInt16 = 28
        let stringsStart = UInt32(Int(headerSize) + offsets.count)
        let totalSize = stringsStart + UInt32(blob.count)
        var chunk = Data()
        chunk.append(u16LE(0x0001))
        chunk.append(u16LE(headerSize))
        chunk.append(u32LE(totalSize))
        chunk.append(u32LE(UInt32(strings.count)))
        chunk.append(u32LE(0)) // styleCount
        chunk.append(u32LE(0x00000100)) // UTF8_FLAG
        chunk.append(u32LE(stringsStart))
        chunk.append(u32LE(0)) // stylesStart
        chunk.append(offsets)
        chunk.append(blob)
        return chunk
    }

    private struct AXMLAttrSpec {
        let name: String
        let resID: UInt32
        let dataType: UInt8
        let data: UInt32
        let rawString: String?
    }

    private indirect enum AXMLElemSpec {
        case node(name: String, attrs: [AXMLAttrSpec], children: [AXMLElemSpec])
    }

    private func buildAXML(_ root: AXMLElemSpec) -> Data {
        // Attr names with resource IDs must sit at indices 0..<K of the string pool.
        var attrPairs = [(name: String, id: UInt32)]()
        var otherStrings = [String]()

        func collect(_ elem: AXMLElemSpec) {
            if case .node(let name, let attrs, let children) = elem {
                if !otherStrings.contains(name) { otherStrings.append(name) }
                for a in attrs {
                    if a.resID != 0 {
                        if !attrPairs.contains(where: { $0.name == a.name && $0.id == a.resID }) {
                            attrPairs.append((a.name, a.resID))
                        }
                    } else if !otherStrings.contains(a.name) {
                        otherStrings.append(a.name)
                    }
                    if let raw = a.rawString, !otherStrings.contains(raw) {
                        otherStrings.append(raw)
                    }
                }
                for child in children { collect(child) }
            }
        }
        collect(root)

        let allStrings = attrPairs.map(\.name) + otherStrings.filter { s in !attrPairs.contains(where: { $0.name == s }) }
        func index(of str: String) -> UInt32 {
            UInt32(allStrings.firstIndex(of: str)!)
        }

        let poolChunk = buildUTF8StringPool(allStrings)
        var resMapChunk = Data()
        if !attrPairs.isEmpty {
            resMapChunk.append(u16LE(0x0180))
            resMapChunk.append(u16LE(8))
            resMapChunk.append(u32LE(UInt32(8 + attrPairs.count * 4)))
            for pair in attrPairs { resMapChunk.append(u32LE(pair.id)) }
        }

        var body = Data()
        func emit(_ elem: AXMLElemSpec) {
            guard case .node(let name, let attrs, let children) = elem else { return }
            let startSize = UInt32(16 + 20 + attrs.count * 20)
            body.append(u16LE(0x0102))
            body.append(u16LE(16))
            body.append(u32LE(startSize))
            body.append(u32LE(1))
            body.append(u32LE(0xFFFFFFFF))
            // attrExt
            body.append(u32LE(0xFFFFFFFF)) // ns
            body.append(u32LE(index(of: name)))
            body.append(u16LE(20)) // attrStart
            body.append(u16LE(20)) // attrSize
            body.append(u16LE(UInt16(attrs.count)))
            body.append(u16LE(0)); body.append(u16LE(0)); body.append(u16LE(0))
            for a in attrs {
                let aIdx: UInt32
                if a.resID != 0, let pos = attrPairs.firstIndex(where: { $0.name == a.name && $0.id == a.resID }) {
                    aIdx = UInt32(pos)
                } else {
                    aIdx = index(of: a.name)
                }
                let rawIdx = a.rawString.map(index(of:)) ?? 0xFFFFFFFF
                let valData = a.dataType == 0x03 ? (a.rawString.map(index(of:)) ?? a.data) : a.data
                body.append(u32LE(0xFFFFFFFF))
                body.append(u32LE(aIdx))
                body.append(u32LE(rawIdx))
                body.append(u16LE(8))
                body.append(Data([0, a.dataType]))
                body.append(u32LE(valData))
            }
            for child in children { emit(child) }
            body.append(u16LE(0x0103))
            body.append(u16LE(16))
            body.append(u32LE(24))
            body.append(u32LE(1))
            body.append(u32LE(0xFFFFFFFF))
            body.append(u32LE(0xFFFFFFFF))
            body.append(u32LE(index(of: name)))
        }
        emit(root)

        let total = UInt32(8 + poolChunk.count + resMapChunk.count + body.count)
        var doc = Data()
        doc.append(u16LE(0x0003))
        doc.append(u16LE(8))
        doc.append(u32LE(total))
        doc.append(poolChunk)
        doc.append(resMapChunk)
        doc.append(body)
        return doc
    }

    private struct ARSCEntrySpec {
        let typeID: UInt8
        let entryIndex: UInt16
        let language: String
        let region: String
        let density: UInt16
        let dataType: UInt8
        let intValue: UInt32
        let stringValue: String?
        let compact: Bool
    }

    private func buildARSC(entries: [ARSCEntrySpec]) -> Data {
        var valueStrings = [String]()
        for e in entries {
            if let s = e.stringValue, !valueStrings.contains(s) {
                valueStrings.append(s)
            }
        }
        if valueStrings.isEmpty { valueStrings.append("") }
        let globalPool = buildUTF8StringPool(valueStrings)

        var typeChunks = Data()
        for e in entries {
            let count = Int(e.entryIndex) + 1
            let configSize: UInt32 = 20
            let headerSize = UInt16(20 + configSize)
            var config = Data()
            config.append(u32LE(configSize))
            config.append(u32LE(0)) // imsi
            let langBytes = Array(e.language.utf8.prefix(2))
            config.append(contentsOf: langBytes + Array(repeating: 0, count: 2 - langBytes.count))
            let regBytes = Array(e.region.utf8.prefix(2))
            config.append(contentsOf: regBytes + Array(repeating: 0, count: 2 - regBytes.count))
            config.append(contentsOf: [0, 0]) // orientation, touchscreen
            config.append(u16LE(e.density))
            config.append(u32LE(0))

            let valData: UInt32 = {
                if e.dataType == 0x03, let s = e.stringValue, let idx = valueStrings.firstIndex(of: s) {
                    return UInt32(idx)
                }
                return e.intValue
            }()

            var offsetsTable = Data()
            for i in 0..<count {
                offsetsTable.append(u32LE(i == Int(e.entryIndex) ? 0 : 0xFFFFFFFF))
            }

            var entryPayload = Data()
            if e.compact {
                let compactFlags: UInt16 = 0x0008 | (UInt16(e.dataType) << 8)
                entryPayload.append(u16LE(0)) // key index
                entryPayload.append(u16LE(compactFlags))
                entryPayload.append(u32LE(valData))
            } else {
                entryPayload.append(u16LE(8)) // entry header size
                entryPayload.append(u16LE(0)) // flags
                entryPayload.append(u32LE(0)) // key index
                entryPayload.append(u16LE(8)) // Res_value size
                entryPayload.append(Data([0, e.dataType]))
                entryPayload.append(u32LE(valData))
            }

            let entriesStart = UInt32(Int(headerSize) + offsetsTable.count)
            let chunkSize = entriesStart + UInt32(entryPayload.count)
            var tChunk = Data()
            tChunk.append(u16LE(0x0201))
            tChunk.append(u16LE(headerSize))
            tChunk.append(u32LE(chunkSize))
            tChunk.append(Data([e.typeID, 0, 0, 0]))
            tChunk.append(u32LE(UInt32(count)))
            tChunk.append(u32LE(entriesStart))
            tChunk.append(config)
            tChunk.append(offsetsTable)
            tChunk.append(entryPayload)
            typeChunks.append(tChunk)
        }

        let pkgHeaderSize: UInt16 = 288
        let pkgTotal = UInt32(Int(pkgHeaderSize) + typeChunks.count)
        var pkg = Data()
        pkg.append(u16LE(0x0200))
        pkg.append(u16LE(pkgHeaderSize))
        pkg.append(u32LE(pkgTotal))
        pkg.append(u32LE(0x7F))
        pkg.append(Data(count: Int(pkgHeaderSize) - 12))
        pkg.append(typeChunks)

        let total = UInt32(12 + globalPool.count + pkg.count)
        var arsc = Data()
        arsc.append(u16LE(0x0002))
        arsc.append(u16LE(12))
        arsc.append(u32LE(total))
        arsc.append(u32LE(1))
        arsc.append(globalPool)
        arsc.append(pkg)
        return arsc
    }

    private func rawDeflate(_ input: Data) -> Data {
        var stream = z_stream()
        precondition(deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8,
                                   Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        var out = Data(count: input.count + 128)
        let written: Int = input.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: src.bindMemory(to: Bytef.self).baseAddress!)
                stream.avail_in = uInt(input.count)
                stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress!
                stream.avail_out = uInt(dst.count)
                let rc = zlib.deflate(&stream, Z_FINISH)
                precondition(rc == Z_STREAM_END)
                return Int(stream.total_out)
            }
        }
        out.count = written
        return out
    }

    private func buildZIP(_ files: [(name: String, data: Data, deflate: Bool)]) -> Data {
        var archive = Data()
        var central = Data()
        var entryCount: UInt16 = 0

        for file in files {
            let localOffset = UInt32(archive.count)
            let nameBytes = Data(file.name.utf8)
            let method: UInt16 = file.deflate ? 8 : 0
            let payload = file.deflate ? rawDeflate(file.data) : file.data
            let crc = file.data.withUnsafeBytes { buf -> UInt32 in
                guard let base = buf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(zlib.crc32(0, base, uInt(file.data.count)))
            }

            archive.append(u32LE(0x04034b50))
            archive.append(u16LE(20))
            archive.append(u16LE(0))
            archive.append(u16LE(method))
            archive.append(u16LE(0)); archive.append(u16LE(0))
            archive.append(u32LE(crc))
            archive.append(u32LE(UInt32(payload.count)))
            archive.append(u32LE(UInt32(file.data.count)))
            archive.append(u16LE(UInt16(nameBytes.count)))
            archive.append(u16LE(0))
            archive.append(nameBytes)
            archive.append(payload)

            central.append(u32LE(0x02014b50))
            central.append(u16LE(20)); central.append(u16LE(20))
            central.append(u16LE(0))
            central.append(u16LE(method))
            central.append(u16LE(0)); central.append(u16LE(0))
            central.append(u32LE(crc))
            central.append(u32LE(UInt32(payload.count)))
            central.append(u32LE(UInt32(file.data.count)))
            central.append(u16LE(UInt16(nameBytes.count)))
            central.append(u16LE(0)); central.append(u16LE(0))
            central.append(u16LE(0)); central.append(u16LE(0))
            central.append(u32LE(0))
            central.append(u32LE(localOffset))
            central.append(nameBytes)
            entryCount += 1
        }

        let cdOffset = UInt32(archive.count)
        archive.append(central)
        archive.append(u32LE(0x06054b50))
        archive.append(u16LE(0)); archive.append(u16LE(0))
        archive.append(u16LE(entryCount)); archive.append(u16LE(entryCount))
        archive.append(u32LE(UInt32(central.count)))
        archive.append(u32LE(cdOffset))
        archive.append(u16LE(0))
        return archive
    }

    // MARK: - Tests

    func testBinaryAPKExtractionPrefersChineseLocaleAndHighDensityIcon() throws {
        // 0x7f010000 = app_name, 0x7f020000 = ic_launcher
        let manifest = buildAXML(.node(
            name: "manifest",
            attrs: [.init(name: "package", resID: 0, dataType: 0x03, data: 0, rawString: "com.miHoYo.hkrpg")],
            children: [
                .node(
                    name: "application",
                    attrs: [
                        .init(name: "label", resID: 0x01010001, dataType: 0x01, data: 0x7F010000, rawString: nil),
                        .init(name: "icon", resID: 0x01010002, dataType: 0x01, data: 0x7F020000, rawString: nil)
                    ],
                    children: [
                        .node(
                            name: "activity",
                            attrs: [.init(name: "name", resID: 0x01010003, dataType: 0x03, data: 0, rawString: "com.miHoYo.hkrpg.MainActivity")],
                            children: [
                                .node(name: "intent-filter", attrs: [], children: [
                                    .node(name: "action", attrs: [.init(name: "name", resID: 0x01010003, dataType: 0x03, data: 0, rawString: "android.intent.action.MAIN")], children: []),
                                    .node(name: "category", attrs: [.init(name: "name", resID: 0x01010003, dataType: 0x03, data: 0, rawString: "android.intent.category.LAUNCHER")], children: [])
                                ])
                            ]
                        )
                    ]
                )
            ]
        ))

        let arsc = buildARSC(entries: [
            .init(typeID: 1, entryIndex: 0, language: "", region: "", density: 0,
                  dataType: 0x03, intValue: 0, stringValue: "Honkai: Star Rail", compact: false),
            .init(typeID: 1, entryIndex: 0, language: "zh", region: "CN", density: 0,
                  dataType: 0x03, intValue: 0, stringValue: "崩坏：星穹铁道", compact: false),
            .init(typeID: 2, entryIndex: 0, language: "", region: "", density: 160,
                  dataType: 0x03, intValue: 0, stringValue: "res/mipmap-mdpi/ic_launcher.png", compact: false),
            .init(typeID: 2, entryIndex: 0, language: "", region: "", density: 480,
                  dataType: 0x03, intValue: 0, stringValue: "res/mipmap-xxhdpi/ic_launcher.png", compact: false)
        ])

        let lowIcon = try makeSolidPNG(size: 48, r: 90, g: 90, b: 90)
        let hdIcon = try makeSolidPNG(size: 144, r: 30, g: 168, b: 220)
        let apkData = buildZIP([
            ("AndroidManifest.xml", manifest, true),
            ("resources.arsc", arsc, false),
            ("res/mipmap-mdpi/ic_launcher.png", lowIcon, false),
            ("res/mipmap-xxhdpi/ic_launcher.png", hdIcon, true)
        ])

        let extracted = APKMetadata.extract(from: [apkData])
        XCTAssertEqual(extracted.package, "com.miHoYo.hkrpg")
        XCTAssertEqual(extracted.title, "崩坏：星穹铁道")
        let iconBytes = try XCTUnwrap(extracted.iconPNG)
        XCTAssertTrue(MediaCapture.validatePNG(iconBytes))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: iconBytes))
        XCTAssertEqual(rep.pixelsWide, 144)
        XCTAssertEqual(rep.pixelsHigh, 144)
    }

    func testAdaptiveVectorIconAndSplitAPKCompactResourceMerge() throws {
        // Base APK uses compact ARSC entries and an adaptive-icon XML backed by a VectorDrawable foreground.
        let manifest = buildAXML(.node(
            name: "manifest",
            attrs: [.init(name: "package", resID: 0, dataType: 0x03, data: 0, rawString: "com.miHoYo.nap")],
            children: [
                .node(
                    name: "application",
                    attrs: [
                        .init(name: "label", resID: 0x01010001, dataType: 0x01, data: 0x7F010000, rawString: nil),
                        .init(name: "icon", resID: 0x01010002, dataType: 0x01, data: 0x7F020000, rawString: nil)
                    ],
                    children: []
                )
            ]
        ))

        let adaptiveXML = buildAXML(.node(
            name: "adaptive-icon",
            attrs: [],
            children: [
                .node(name: "background", attrs: [.init(name: "drawable", resID: 0x01010199, dataType: 0x1c, data: 0xFF14283C, rawString: nil)], children: []),
                .node(name: "foreground", attrs: [.init(name: "drawable", resID: 0x01010199, dataType: 0x01, data: 0x7F020001, rawString: nil)], children: [])
            ]
        ))

        let vectorXML = buildAXML(.node(
            name: "vector",
            attrs: [
                .init(name: "viewportWidth", resID: 0x01010402, dataType: 0x10, data: 108, rawString: nil),
                .init(name: "viewportHeight", resID: 0x01010403, dataType: 0x10, data: 108, rawString: nil)
            ],
            children: [
                .node(name: "path", attrs: [
                    .init(name: "fillColor", resID: 0x01010404, dataType: 0x1c, data: 0xFFFF9900, rawString: nil),
                    .init(name: "pathData", resID: 0x01010405, dataType: 0x03, data: 0, rawString: "M30,30 L78,30 L78,78 L30,78 Z")
                ], children: [])
            ]
        ))

        let baseARSC = buildARSC(entries: [
            .init(typeID: 1, entryIndex: 0, language: "en", region: "US", density: 0,
                  dataType: 0x03, intValue: 0, stringValue: "Zenless Zone Zero", compact: true),
            .init(typeID: 2, entryIndex: 0, language: "", region: "", density: 0xFFFE,
                  dataType: 0x03, intValue: 0, stringValue: "res/mipmap-anydpi-v26/ic_launcher.xml", compact: true),
            .init(typeID: 2, entryIndex: 1, language: "", region: "", density: 0,
                  dataType: 0x03, intValue: 0, stringValue: "res/drawable/ic_fg.xml", compact: true)
        ])

        let zhSplitARSC = buildARSC(entries: [
            .init(typeID: 1, entryIndex: 0, language: "zh", region: "", density: 0,
                  dataType: 0x03, intValue: 0, stringValue: "绝区零", compact: true)
        ])

        let baseAPK = buildZIP([
            ("AndroidManifest.xml", manifest, true),
            ("resources.arsc", baseARSC, true),
            ("res/mipmap-anydpi-v26/ic_launcher.xml", adaptiveXML, true),
            ("res/drawable/ic_fg.xml", vectorXML, true)
        ])
        let zhSplitAPK = buildZIP([
            ("resources.arsc", zhSplitARSC, true)
        ])

        let extracted = APKMetadata.extract(from: [baseAPK, zhSplitAPK])
        XCTAssertEqual(extracted.package, "com.miHoYo.nap")
        XCTAssertEqual(extracted.title, "绝区零")
        let iconPNG = try XCTUnwrap(extracted.iconPNG)
        XCTAssertTrue(MediaCapture.validatePNG(iconPNG))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: iconPNG))
        XCTAssertEqual(rep.pixelsWide, 256)
        XCTAssertEqual(rep.pixelsHigh, 256)
        // Center pixel should show the orange vector foreground (#FF9900), corner should show dark navy background.
        let centerColor = try XCTUnwrap(rep.colorAt(x: 128, y: 128)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(centerColor.redComponent, 0.85)
        let cornerColor = try XCTUnwrap(rep.colorAt(x: 12, y: 12)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(cornerColor.redComponent, 0.25)
    }

    func testCatalogCachesAcrossRefreshesAndInvalidatesOnAppUpdate() throws {
        let sdkRoot = tempRoot.appendingPathComponent("sdk", isDirectory: true)
        let catalogDir = tempRoot.appendingPathComponent("catalog", isDirectory: true)
        let remoteStore = tempRoot.appendingPathComponent("remote", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteStore, withIntermediateDirectories: true)

        func writeDemoAPK(title: String, red: UInt8) throws {
            let manifest = buildAXML(.node(
                name: "manifest",
                attrs: [.init(name: "package", resID: 0, dataType: 0x03, data: 0, rawString: "com.demo.quest")],
                children: [
                    .node(name: "application", attrs: [
                        .init(name: "label", resID: 0x01010001, dataType: 0x03, data: 0, rawString: title),
                        .init(name: "icon", resID: 0x01010002, dataType: 0x03, data: 0, rawString: "res/mipmap/icon.png")
                    ], children: [])
                ]
            ))
            let icon = try makeSolidPNG(size: 128, r: red, g: 120, b: 200)
            let apk = buildZIP([
                ("AndroidManifest.xml", manifest, true),
                ("res/mipmap/icon.png", icon, false)
            ])
            try apk.write(to: remoteStore.appendingPathComponent("base.apk"), options: .atomic)
        }

        try writeDemoAPK(title: "青屿冒险 v1", red: 40)
        try Data("1700000001:4096".utf8).write(to: remoteStore.appendingPathComponent("stat"))

        func writeScript(_ rel: String, _ body: String) throws {
            let f = sdkRoot.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ("#!/bin/bash\nset -e\n" + body).write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }

        try writeScript("emulator/emulator", #"if [[ "$1" == -list-avds ]]; then echo Island_1; fi"#)
        try writeScript("platform-tools/adb", """
        if [[ "$1" == devices ]]; then
          printf 'List of devices attached\\nemulator-5560\\tdevice\\n'
          exit 0
        fi
        shift 2
        case "$*" in
          "emu avd name") echo Island_1; echo OK ;;
          "shell getprop ro.boot.qemu.avd_name") echo Island_1 ;;
          "shell getprop sys.boot_completed; getprop ro.boot.qemu.avd_name") printf '1\\nIsland_1\\n' ;;
          "shell for p in com.demo.quest;"*)
            echo "===PKG:com.demo.quest"
            echo "package:/data/app/~~v1/com.demo.quest-abc==/base.apk"
            echo "===STAT:$(cat '\(remoteStore.path)/stat')" ;;
          "pull /data/app/~~v1/com.demo.quest-abc==/base.apk "*)
            echo pull >> '\(remoteStore.path)/pulls'
            cp '\(remoteStore.path)/base.apk' "$3" ;;
          *) exit 4 ;;
        esac
        """)

        let sdk = Android(root: sdkRoot)
        let catalog = AppCatalog(directory: catalogDir)
        let device = try XCTUnwrap(try sdk.devices().first)

        let first = try sdk.installedApps(for: ["com.demo.quest"], on: device, catalog: catalog)
        XCTAssertEqual(first["com.demo.quest"]?.title, "青屿冒险 v1")
        let iconPath1 = try XCTUnwrap(first["com.demo.quest"]?.iconPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconPath1))
        let pullsAfterFirst = try String(contentsOf: remoteStore.appendingPathComponent("pulls"))
            .split(whereSeparator: \.isNewline).count
        XCTAssertEqual(pullsAfterFirst, 1)

        // Second refresh with same stat fingerprint must hit disk cache with zero new pulls.
        let reloadedCatalog = AppCatalog(directory: catalogDir)
        let second = try sdk.installedApps(for: ["com.demo.quest"], on: device, catalog: reloadedCatalog)
        XCTAssertEqual(second["com.demo.quest"], first["com.demo.quest"])
        let pullsAfterSecond = try String(contentsOf: remoteStore.appendingPathComponent("pulls"))
            .split(whereSeparator: \.isNewline).count
        XCTAssertEqual(pullsAfterSecond, 1)

        // Simulate in-place APK update: stat mtime/size changes -> cache invalidates and refreshes.
        try writeDemoAPK(title: "青屿冒险 v2", red: 230)
        try Data("1700000099:8192".utf8).write(to: remoteStore.appendingPathComponent("stat"))
        let third = try sdk.installedApps(for: ["com.demo.quest"], on: device, catalog: reloadedCatalog)
        XCTAssertEqual(third["com.demo.quest"]?.title, "青屿冒险 v2")
        XCTAssertNotEqual(third["com.demo.quest"]?.iconPath, iconPath1)
        let pullsAfterUpdate = try String(contentsOf: remoteStore.appendingPathComponent("pulls"))
            .split(whereSeparator: \.isNewline).count
        XCTAssertEqual(pullsAfterUpdate, 2)
    }

    func testShortcutURLRoundTripAndSecurityValidation() throws {
        let req = try ShortcutLaunchRequest(
            deviceName: "Island_2",
            package: "org.supertuxkart.stk",
            appTitle: "动力卡丁车 🏎️",
            autoBoot: true
        )
        let urlWithNonce = URL(string: req.launchURL.absoluteString + "&nonce=1700_42")!
        let parsed = try ShortcutLaunchRequest(url: urlWithNonce)
        XCTAssertEqual(parsed.deviceName, "Island_2")
        XCTAssertEqual(parsed.package, "org.supertuxkart.stk")
        XCTAssertEqual(parsed.appTitle, "动力卡丁车 🏎️")
        XCTAssertTrue(parsed.autoBoot)
        XCTAssertEqual(parsed.nonce, "1700_42")

        for badURL in [
            "https://example.com/launch?device=Island_1&package=com.a",
            "island://other?device=Island_1&package=com.a",
            "island://launch?device=../evil&package=com.a",
            "island://launch?device=Island_1&package=com.a;id",
            "island://launch?device=Island_1"
        ] {
            XCTAssertThrowsError(try ShortcutLaunchRequest(url: URL(string: badURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? badURL)!))
        }
    }

    func testMultiInstanceShortcutsIsolateNamesBadgesAndProtectUnrelatedBundles() throws {
        let shortcutsDir = tempRoot.appendingPathComponent("DesktopShortcuts", isDirectory: true)
        let launcher = tempRoot.appendingPathComponent("ShortcutLauncher")

        // Compile the real ShortcutLauncher.c to verify end-to-end Mach-O signing as well.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let cSource = repoRoot.appendingPathComponent("Scripts/ShortcutLauncher.c")
        let clang = Process()
        clang.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        clang.arguments = ["-Os", "-Wall", "-Wextra", "-Werror", "-mmacosx-version-min=14.0",
                           cSource.path, "-o", launcher.path]
        try clang.run()
        clang.waitUntilExit()
        XCTAssertEqual(clang.terminationStatus, 0)

        var library = Library()
        library.assignPlayerNumbers((1...10).map { "Island_\($0)" })
        try library.setPlayerTitle("主力号", for: "Island_1")

        let appIcon = try makeSolidPNG(size: 192, r: 18, g: 183, b: 106)
        let req1 = try ShortcutLaunchRequest(deviceName: "Island_1", package: "com.tencent.mm", appTitle: "微信")
        let req10 = try ShortcutLaunchRequest(deviceName: "Island_10", package: "com.tencent.mm", appTitle: "微信", autoBoot: true)

        let s1 = try AppShortcut.create(
            request: req1,
            identity: library.players["Island_1"],
            iconPNG: appIcon,
            customDirectory: shortcutsDir.path,
            launcherExecutable: launcher,
            hostAppBundleURL: URL(fileURLWithPath: "/Applications/青屿.app")
        )
        let s10 = try AppShortcut.create(
            request: req10,
            identity: library.players["Island_10"],
            iconPNG: appIcon,
            customDirectory: shortcutsDir.path,
            launcherExecutable: launcher,
            hostAppBundleURL: URL(fileURLWithPath: "/Applications/青屿.app")
        )

        XCTAssertEqual(s1.bundleURL.lastPathComponent, "微信 · 01 主力号.app")
        XCTAssertEqual(s10.bundleURL.lastPathComponent, "微信 · 10 Island_10.app")
        XCTAssertNotEqual(s1.bundleIdentifier, s10.bundleIdentifier)

        // Verify ICNS artwork is valid and visually distinct due to 01 vs 10 badge.
        let icon1Data = try Data(contentsOf: s1.bundleURL.appendingPathComponent("Contents/Resources/ShortcutIcon.icns"))
        let icon10Data = try Data(contentsOf: s10.bundleURL.appendingPathComponent("Contents/Resources/ShortcutIcon.icns"))
        XCTAssertNotEqual(icon1Data, icon10Data)
        XCTAssertEqual(NSImage(data: icon1Data)?.isValid, true)
        XCTAssertEqual(NSImage(data: icon10Data)?.isValid, true)

        // Verify strict macOS code signature on generated shortcut app bundles.
        for bundle in [s1.bundleURL, s10.bundleURL] {
            let verify = Process()
            verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            verify.arguments = ["--verify", "--strict", bundle.path]
            try verify.run()
            verify.waitUntilExit()
            XCTAssertEqual(verify.terminationStatus, 0)
        }

        // Re-creating the same (Island_1, com.tencent.mm) updates in-place instead of duplicating.
        let s1Updated = try AppShortcut.create(
            request: try ShortcutLaunchRequest(deviceName: "Island_1", package: "com.tencent.mm", appTitle: "微信", autoBoot: true),
            identity: library.players["Island_1"],
            iconPNG: nil,
            customDirectory: shortcutsDir.path,
            launcherExecutable: launcher
        )
        XCTAssertEqual(s1Updated.bundleURL, s1.bundleURL)
        let cfg = try String(contentsOf: s1Updated.bundleURL.appendingPathComponent("Contents/Resources/launch.cfg"))
        XCTAssertTrue(cfg.contains("boot=auto"))

        // Different package with identical display title on Island_1 must NOT overwrite com.tencent.mm's bundle.
        let otherPkg = try AppShortcut.create(
            request: try ShortcutLaunchRequest(deviceName: "Island_1", package: "com.clone.mm", appTitle: "微信"),
            identity: library.players["Island_1"],
            iconPNG: nil,
            customDirectory: shortcutsDir.path,
            launcherExecutable: launcher
        )
        XCTAssertEqual(otherPkg.bundleURL.lastPathComponent, "微信 · 01 主力号 2.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: s1.bundleURL.path))

        // Reject symlink and plain file target directories.
        let plainFile = tempRoot.appendingPathComponent("plain.txt")
        try Data("x".utf8).write(to: plainFile)
        let symlinkDir = tempRoot.appendingPathComponent("linkDir")
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: shortcutsDir)
        XCTAssertThrowsError(try AppShortcut.prepareDirectory(customPath: plainFile.path))
        XCTAssertThrowsError(try AppShortcut.prepareDirectory(customPath: symlinkDir.path))
        XCTAssertThrowsError(try AppShortcut.prepareDirectory(customPath: "/tmp/../etc"))
    }

    func testLibraryShortcutPreferencesRoundTripAndLegacyCompatibility() throws {
        let legacy = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
        XCTAssertNil(legacy.shortcutDirectory)
        XCTAssertNil(legacy.shortcutAutoBoot)

        var updated = legacy
        updated.shortcutDirectory = "/Users/demo/Desktop/Games"
        updated.shortcutAutoBoot = true
        let data = try JSONEncoder().encode(updated)
        let restored = try JSONDecoder().decode(Library.self, from: data)
        XCTAssertEqual(restored.shortcutDirectory, "/Users/demo/Desktop/Games")
        XCTAssertEqual(restored.shortcutAutoBoot, true)
    }
}
