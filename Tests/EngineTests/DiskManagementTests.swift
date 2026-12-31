import XCTest
@testable import Engine

final class DiskManagementTests: XCTestCase {
    private var root: URL!
    private var avdBase: URL!
    private var store: AVDStore { AVDStore(base: avdBase) }
    private var sdk: Android { Android(root: root) }

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("DiskSDK-" + UUID().uuidString, isDirectory: true)
        avdBase = fm.temporaryDirectory.appendingPathComponent("DiskAVD-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: avdBase, withIntermediateDirectories: true)
        try installMockTools(e2fsVersion: "1.42.13")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: avdBase)
    }

    private func writeExecutable(_ url: URL, _ pythonOrBash: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pythonOrBash.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private func installMockTools(e2fsVersion: String, toolDir: URL? = nil) throws {
        let binDir = toolDir ?? root.appendingPathComponent("emulator/bin64", isDirectory: true)
        try writeExecutable(root.appendingPathComponent("emulator/emulator"), """
        #!/bin/bash
        if [[ "$1" == "-list-avds" ]]; then
          echo "Lab"
        else
          echo "$*" > "$ANDROID_HOME/boot_args"
        fi
        """)

        try writeExecutable(root.appendingPathComponent("platform-tools/adb"), """
        #!/bin/bash
        echo "$*" >> "$ANDROID_HOME/adb_log"
        shift 2
        case "$*" in
          "emu avd name"|"shell getprop ro.boot.qemu.avd_name") echo "Lab" ;;
          "shell pm list packages -3") printf 'package:com.example.app\\npackage:com.example.tool\\n' ;;
          "emu avd snapshot save "*)
            if [[ "$*" == *"fail"* ]]; then echo "KO: failed"; exit 0; fi
            echo "OK" ;;
          "emu avd snapshot load "*) echo "OK" ;;
          "emu avd snapshot delete "*) echo "OK" ;;
          "shell su 0 sm fstrim"*) echo "trimmed" ;;
          *) echo "OK" ;;
        esac
        """)

        // Mock qemu-img supporting info --output=json, dd, convert, resize, snapshot -d.
        try writeExecutable(root.appendingPathComponent("emulator/qemu-img"), """
        #!/usr/bin/env python3
        import json, os, sys

        def qcow_backing(path):
            with open(path, "rb") as f:
                hdr = f.read(256)
            if len(hdr) >= 20 and hdr[:4] == bytes([81, 70, 73, 251]):
                off = int.from_bytes(hdr[8:16], "big")
                ln = int.from_bytes(hdr[16:20], "big")
                if ln > 0 and off + ln <= len(hdr):
                    return hdr[off:off+ln].decode("utf-8")
            return None

        args = [a for a in sys.argv[1:] if a != "-U"]
        cmd = args[0]

        if cmd == "info":
            path = args[-1]
            meta_path = path + ".meta.json"
            meta = json.load(open(meta_path)) if os.path.exists(meta_path) else {}
            backing = qcow_backing(path) or meta.get("backing", "userdata-qemu.img")
            bpath = os.path.join(os.path.dirname(path), backing)
            vsize = meta.get("virtual_size") or (os.path.getsize(bpath) if os.path.exists(bpath) else os.path.getsize(path))
            out = {
                "virtual-size": vsize,
                "actual-size": os.path.getsize(path),
                "corrupt": meta.get("corrupt", False),
                "snapshots": [{"name": s, "date-sec": 1798690000} for s in meta.get("snapshots", [])]
            }
            print(json.dumps(out))
        elif cmd == "dd":
            src = [a[3:] for a in args if a.startswith("if=")][0]
            dst = [a[3:] for a in args if a.startswith("of=")][0]
            backing = qcow_backing(src)
            raw = os.path.join(os.path.dirname(src), backing) if backing else src
            with open(raw, "rb") as f:
                data = f.read(4096)
            with open(dst, "wb") as f:
                f.write(data)
        elif cmd == "convert":
            src = args[-2]
            dst = args[-1]
            backing = qcow_backing(src)
            if backing:
                raw = backing if os.path.exists(backing) else os.path.join(os.path.dirname(src), backing)
            else:
                raw = src
            with open(raw, "rb") as fin, open(dst, "wb") as fout:
                data = fin.read(8192)
                fout.write(data)
                fout.truncate(os.path.getsize(raw))
        elif cmd == "resize":
            target = args[-2]
            spec = args[-1].upper()
            mult = 1073741824 if spec.endswith("G") else (1048576 if spec.endswith("M") else 1)
            num = int(spec.rstrip("GMK"))
            with open(target, "r+b") as f:
                f.truncate(num * mult)
        elif cmd == "snapshot" and "-d" in args:
            idx = args.index("-d")
            tag = args[idx + 1]
            target = args[-1]
            meta_path = target + ".meta.json"
            if os.path.exists(meta_path):
                meta = json.load(open(meta_path))
                meta["snapshots"] = [s for s in meta.get("snapshots", []) if s != tag]
                json.dump(meta, open(meta_path, "w"))
        else:
            sys.exit(2)
        """)

        try writeExecutable(binDir.appendingPathComponent("e2fsck"), """
        #!/usr/bin/env python3
        import os, struct, sys
        if "-V" in sys.argv:
            print("e2fsck \(e2fsVersion) (test)")
            sys.exit(0)
        img = sys.argv[-1]
        if os.path.exists(os.path.join(os.path.dirname(img), "FAIL_FSCK")):
            print("Simulated fsck unrecoverable error", file=sys.stderr)
            sys.exit(8)
        with open(img, "r+b") as f:
            f.seek(1024)
            sb = bytearray(f.read(1024))
            magic = struct.unpack_from("<H", sb, 0x38)[0]
            if magic != 0xEF53:
                sys.exit(8)
            incompat = struct.unpack_from("<I", sb, 0x60)[0]
            if "\(e2fsVersion)".startswith("1.42") and (incompat & ~0x03FF) != 0:
                print("unsupported feature(s): FEATURE_I16", file=sys.stderr)
                sys.exit(8)
            # Clear orphan/recover and mark valid (simulate corrected exit 1 on first pass).
            struct.pack_into("<H", sb, 0x3A, 0x0001)
            f.seek(1024)
            f.write(sb)
        sys.exit(1)
        """)

        try writeExecutable(binDir.appendingPathComponent("resize2fs"), """
        #!/usr/bin/env python3
        import os, struct, sys
        img = sys.argv[-2]
        blocks = int(sys.argv[-1])
        if os.path.exists(os.path.join(os.path.dirname(img), "FAIL_RESIZE")):
            print("Simulated resize2fs failure", file=sys.stderr)
            sys.exit(1)
        with open(img, "r+b") as f:
            f.seek(1024)
            sb = bytearray(f.read(1024))
            incompat = struct.unpack_from("<I", sb, 0x60)[0]
            struct.pack_into("<I", sb, 0x04, blocks & 0xFFFFFFFF)
            if incompat & 0x0080:
                struct.pack_into("<I", sb, 0x150, (blocks >> 32) & 0xFFFFFFFF)
            f.seek(1024)
            f.write(sb)
        sys.exit(0)
        """)
    }

    private func makeExt4Header(blocks: UInt64, blockSizeLog: UInt32 = 2, state: UInt16 = 1,
                                incompat: UInt32 = 0x0242, roCompat: UInt32 = 0x007B,
                                uuidBytes: [UInt8] = Array(1...16)) -> Data {
        var img = Data(repeating: 0, count: 4096)
        func put16(_ off: Int, _ val: UInt16) {
            img[1024 + off] = UInt8(val & 0xFF)
            img[1024 + off + 1] = UInt8((val >> 8) & 0xFF)
        }
        func put32(_ off: Int, _ val: UInt32) {
            for i in 0..<4 { img[1024 + off + i] = UInt8((val >> (8 * i)) & 0xFF) }
        }
        put32(0x04, UInt32(blocks & 0xFFFFFFFF))
        put32(0x18, blockSizeLog)
        put16(0x38, 0xEF53)
        put16(0x3A, state)
        put32(0x60, incompat)
        put32(0x64, roCompat)
        for (i, b) in uuidBytes.prefix(16).enumerated() { img[1024 + 0x68 + i] = b }
        if (incompat & Ext4Superblock.incompat64Bit) != 0 {
            put32(0x150, UInt32((blocks >> 32) & 0xFFFFFFFF))
        }
        return img
    }

    private func makeQcowOverlay(at url: URL, backing: String = "userdata-qemu.img",
                                 snapshots: [String] = ["default_boot"]) throws {
        var header = Data(repeating: 0, count: 20)
        header.replaceSubrange(0..<4, with: [81, 70, 73, 251])
        header[15] = 20
        header[19] = UInt8(backing.utf8.count)
        header.append(Data(backing.utf8))
        header.append(Data(repeating: 0xAA, count: 4096))
        try header.write(to: url)
        let meta: [String: Any] = ["backing": backing, "snapshots": snapshots]
        let metaData = try JSONSerialization.data(withJSONObject: meta)
        try metaData.write(to: URL(fileURLWithPath: url.path + ".meta.json"))
    }

    @discardableResult
    private func createAVD(name: String = "Lab", sizeGB: Int = 16, reservedMiB: Int = 128,
                           encrypted: Bool = false, withKeyDisk: Bool = true,
                           snapshots: [String] = ["default_boot"]) throws -> URL {
        let fm = FileManager.default
        let dir = avdBase.appendingPathComponent("\(name).avd", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try "path=\(dir.path)\ntarget=android-35\n".write(
            to: avdBase.appendingPathComponent("\(name).ini"), atomically: true, encoding: .utf8
        )
        try "avd.ini.displayname=\(name)\ndisk.dataPartition.size=\(sizeGB)G\nhw.lcd.density=240\n".write(
            to: dir.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8
        )
        let diskBytes = UInt64(sizeGB) * 1_073_741_824
        let tailBytes = UInt64(reservedMiB) * 1_048_576
        let blocks = (diskBytes - tailBytes) / 4096
        let incompat: UInt32 = encrypted ? (0x0242 | Ext4Superblock.incompatEncrypt) : 0x0242
        let header = makeExt4Header(blocks: blocks, incompat: incompat)
        let rawURL = dir.appendingPathComponent("userdata-qemu.img")
        try header.write(to: rawURL)
        let handle = try FileHandle(forWritingTo: rawURL)
        try handle.truncate(atOffset: diskBytes)
        try handle.close()

        try makeQcowOverlay(at: dir.appendingPathComponent("userdata-qemu.img.qcow2"), snapshots: snapshots)
        if withKeyDisk {
            try Data("KEYDATA".utf8).write(to: dir.appendingPathComponent("encryptionkey.img"))
            try makeQcowOverlay(at: dir.appendingPathComponent("encryptionkey.img.qcow2"),
                                backing: "encryptionkey.img", snapshots: snapshots)
        }
        for snap in snapshots {
            let snapFolder = dir.appendingPathComponent("snapshots/\(snap)", isDirectory: true)
            try fm.createDirectory(at: snapFolder, withIntermediateDirectories: true)
            try Data(repeating: 0x55, count: 8192).write(to: snapFolder.appendingPathComponent("ram.bin"))
        }
        return dir
    }

    func testExt4SuperblockParsingFeaturesAndSubsequenceSafety() {
        let largeBlocks: UInt64 = 5_000_000_000
        let raw = makeExt4Header(
            blocks: largeBlocks,
            state: 0x0001,
            incompat: 0x0242 | Ext4Superblock.incompat64Bit | Ext4Superblock.incompatEncrypt
        )
        let parsedFromFull = Ext4Superblock.parse(from: raw)
        XCTAssertEqual(parsedFromFull?.blockSize, 4096)
        XCTAssertEqual(parsedFromFull?.blockCount, largeBlocks)
        XCTAssertEqual(parsedFromFull?.hasEncryptionFBE, true)
        XCTAssertEqual(parsedFromFull?.requiresModernE2fsprogs, true)
        XCTAssertEqual(parsedFromFull?.hasCleanState, true)
        XCTAssertEqual(parsedFromFull?.uuid, "01020304-0506-0708-090a-0b0c0d0e0f10")

        // Verify non-zero startIndex Data slice parses cleanly without trapping.
        let subslice = raw[1024..<2048]
        XCTAssertEqual(Ext4Superblock.parse(from: subslice), parsedFromFull)

        let errored = makeExt4Header(blocks: 4096, state: 0x0002)
        XCTAssertEqual(Ext4Superblock.parse(from: errored)?.hasCleanState, false)
        XCTAssertNil(Ext4Superblock.parse(from: Data(repeating: 0, count: 2048)))
    }

    func testPreflightChecksLocksEncryptionKeyAndEngineSelection() throws {
        let dir = try createAVD(sizeGB: 16, reservedMiB: 128, encrypted: true, withKeyDisk: false)
        let d = Device(name: "Lab")

        // Encrypted FBE without encryptionkey.img must fail layout preflight.
        let missingKeyReport = try sdk.inspectStorage(for: d, store: store, extraToolDirs: [])
        XCTAssertFalse(missingKeyReport.layoutValid)
        XCTAssertThrowsError(try missingKeyReport.validateExpansion(to: 32))

        // Restore encryptionkey.img; with only 1.42.13 and no system image, engine is unavailable.
        try Data("KEY".utf8).write(to: dir.appendingPathComponent("encryptionkey.img"))
        let noEngineReport = try sdk.inspectStorage(for: d, store: store, extraToolDirs: [])
        XCTAssertTrue(noEngineReport.layoutValid)
        XCTAssertEqual(noEngineReport.reservedTailBytes, 128 * 1_048_576)
        XCTAssertFalse(noEngineReport.engineMode.available)

        // Adding Android 15 system image enables guestMaintenance fallback.
        let sysImg = root.appendingPathComponent("system-images/android-35/default/arm64-v8a/system.img")
        try FileManager.default.createDirectory(at: sysImg.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: sysImg)
        let guestEngineReport = try sdk.inspectStorage(for: d, store: store, extraToolDirs: [])
        XCTAssertEqual(guestEngineReport.engineMode, .guestMaintenance)

        // Installing modern e2fsprogs >= 1.43 prefers direct host engine.
        let modernDir = root.appendingPathComponent("modern-e2fs/sbin", isDirectory: true)
        try installMockTools(e2fsVersion: "1.47.1", toolDir: modernDir)
        let modernReport = try sdk.inspectStorage(for: d, store: store, extraToolDirs: [modernDir])
        XCTAssertEqual(modernReport.engineMode, .hostDirect("e2fsprogs ≥ 1.43"))
        XCTAssertNoThrow(try modernReport.validateExpansion(to: 32))
        XCTAssertThrowsError(try modernReport.validateExpansion(to: 16))

        // Live lock file blocks expansion.
        let lock = dir.appendingPathComponent("hardware-qemu.ini.lock")
        try "\(getpid())".write(to: lock, atomically: true, encoding: .utf8)
        let lockedReport = try sdk.inspectStorage(for: d, store: store, extraToolDirs: [modernDir])
        XCTAssertFalse(lockedReport.isOffline)
        XCTAssertThrowsError(try lockedReport.validateExpansion(to: 32))
    }

    func testInPlaceExpansionPreservesReservedTailVerifiesGuestAndSupportsRollback() throws {
        let modernDir = root.appendingPathComponent("modern-e2fs/sbin", isDirectory: true)
        try installMockTools(e2fsVersion: "1.47.1", toolDir: modernDir)
        let dir = try createAVD(sizeGB: 16, reservedMiB: 128, encrypted: true, withKeyDisk: true)
        let d = Device(name: "Lab")

        let manifest = try sdk.expandStorage(to: 32, for: d, store: store, extraToolDirs: [modernDir])
        XCTAssertEqual(manifest.previousGB, 16)
        XCTAssertEqual(manifest.targetGB, 32)
        XCTAssertTrue(manifest.encryptedFBE)
        XCTAssertEqual(manifest.reservedTailBytes, 128 * 1_048_576)
        // (32 GiB - 128 MiB) / 4096 = 8,355,840 blocks
        XCTAssertEqual(manifest.targetBlocks, 8_355_840)
        XCTAssertFalse(manifest.verifiedInGuest)

        let afterSB = try XCTUnwrap(Ext4Superblock.read(fromRawFile: dir.appendingPathComponent("userdata-qemu.img")))
        XCTAssertEqual(afterSB.blockCount, 8_355_840)
        XCTAssertEqual(afterSB.uuid, manifest.filesystemUUID)
        XCTAssertEqual(try store.readProfile("Lab").storageGB, 32)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("userdata-qemu.img.qcow2").path))

        // Post-boot live Android capacity & package verification.
        let onlineDevice = Device(name: "Lab", serial: "emulator-5554", ready: true)
        let guest = GuestSample(storage: 31.34, free: 23.0, memoryMB: 1200, totalMemoryMB: 2048,
                                frames: nil, app: nil, volume: nil)
        let verified = try XCTUnwrap(sdk.verifyExpandedGuest(onlineDevice, guest: guest, store: store))
        XCTAssertTrue(verified.verifiedInGuest)
        XCTAssertEqual(verified.verifiedPackages, 2)
        XCTAssertNil(sdk.verifyExpandedGuest(onlineDevice, guest: guest, store: store))

        // Manual rollback restores 16 GB raw image, qcow2 overlay, snapshots, and config.ini.
        let restoredGB = try sdk.rollbackExpansion(for: d, store: store)
        XCTAssertEqual(restoredGB, 16)
        XCTAssertEqual(try store.readProfile("Lab").storageGB, 16)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("userdata-qemu.img.qcow2").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snapshots/default_boot/ram.bin").path))
        XCTAssertNil(sdk.readExpansionBackup(for: "Lab", store: store))
    }

    func testExpansionFailureAutomaticallyRollsBackWithoutDataLoss() throws {
        let dir = try createAVD(sizeGB: 16, reservedMiB: 128, encrypted: false)
        try Data().write(to: dir.appendingPathComponent("FAIL_RESIZE"))
        let d = Device(name: "Lab")

        XCTAssertThrowsError(try sdk.expandStorage(to: 32, for: d, store: store, extraToolDirs: [])) { err in
            XCTAssertTrue(err.localizedDescription.contains("已自动回滚"))
        }

        // Original 16 GB disk, superblock, qcow2 overlay, snapshots, and config.ini remain intact.
        XCTAssertEqual(try store.readProfile("Lab").storageGB, 16)
        let sb = try XCTUnwrap(Ext4Superblock.read(fromRawFile: dir.appendingPathComponent("userdata-qemu.img")))
        XCTAssertEqual(sb.blockCount, (16 * 1_073_741_824 - 128 * 1_048_576) / 4096)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("userdata-qemu.img.qcow2").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snapshots/default_boot/ram.bin").path))
        XCTAssertNil(sdk.readExpansionBackup(for: "Lab", store: store))
    }

    func testSnapshotManagementBootFlagAndSpaceReclamation() throws {
        for bad in ["", "../escape", "has space", "-flag", String(repeating: "a", count: 33)] {
            XCTAssertFalse(SnapshotEntry.validName(bad))
        }
        XCTAssertTrue(SnapshotEntry.validName("before_update_1"))

        let dir = try createAVD(sizeGB: 16, snapshots: ["default_boot", "boss_fight"])
        try Data(repeating: 0x33, count: 4096).write(to: dir.appendingPathComponent("cache.img.qcow2"))
        try Data(repeating: 0x22, count: 2048).write(to: dir.appendingPathComponent("stale.tmp"))

        let offline = Device(name: "Lab")
        let initialReport = try sdk.inspectStorage(for: offline, store: store, extraToolDirs: [])
        XCTAssertEqual(initialReport.snapshots.map(\.name), ["default_boot", "boss_fight"])

        // Offline boot from specific snapshot passes -snapshot <tag>; cold boot rejects snapshot override.
        let p = try sdk.boot(offline, cold: false, snapshot: "boss_fight", logDirectory: root)
        p.waitUntilExit()
        let bootArgs = try String(contentsOf: root.appendingPathComponent("boot_args"))
        XCTAssertTrue(bootArgs.contains("-snapshot boss_fight"))
        XCTAssertThrowsError(try sdk.boot(offline, cold: true, snapshot: "boss_fight", logDirectory: root))

        // Offline delete custom snapshot; qcow2 still kept while default_boot exists.
        try sdk.deleteSnapshot("boss_fight", on: offline, store: store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snapshots/boss_fight").path))
        _ = try sdk.reclaimDiskSpace(for: offline, clearQuickboot: false, store: store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("cache.img.qcow2").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("stale.tmp").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("userdata-qemu.img.qcow2").path))

        // Reclaiming with clearQuickboot removes default_boot and compacts userdata-qemu.img.qcow2 into base raw image.
        _ = try sdk.reclaimDiskSpace(for: offline, clearQuickboot: true, store: store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snapshots/default_boot").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("userdata-qemu.img.qcow2").path))

        // Online snapshot commands and TRIM verify device identity first.
        let online = Device(name: "Lab", serial: "emulator-5554", ready: true)
        try sdk.saveSnapshot("quick_save", on: online)
        XCTAssertThrowsError(try sdk.saveSnapshot("will_fail", on: online))
        try sdk.loadSnapshot("quick_save", on: online)
        try sdk.deleteSnapshot("quick_save", on: online, store: store)
        _ = try sdk.reclaimDiskSpace(for: online, store: store)
        let adbLog = try String(contentsOf: root.appendingPathComponent("adb_log"))
        XCTAssertTrue(adbLog.contains("emu avd snapshot save quick_save"))
        XCTAssertTrue(adbLog.contains("emu avd snapshot load quick_save"))
        XCTAssertTrue(adbLog.contains("sm fstrim"))
    }
}
