import XCTest
@testable import Engine

final class DeviceBackupTests: XCTestCase {
    private func makeExt4SuperblockHeader(blocks: UInt64, encrypted: Bool) -> Data {
        var data = Data(repeating: 0, count: 2048)
        let base = 1024
        func put16(_ offset: Int, _ val: UInt16) {
            data[base + offset] = UInt8(val & 0xFF)
            data[base + offset + 1] = UInt8((val >> 8) & 0xFF)
        }
        func put32(_ offset: Int, _ val: UInt32) {
            data[base + offset] = UInt8(val & 0xFF)
            data[base + offset + 1] = UInt8((val >> 8) & 0xFF)
            data[base + offset + 2] = UInt8((val >> 16) & 0xFF)
            data[base + offset + 3] = UInt8((val >> 24) & 0xFF)
        }
        put32(0x04, UInt32(blocks & 0xFFFF_FFFF))
        put32(0x18, 2) // 4096-byte blocks
        put16(0x38, Ext4Superblock.magicNumber)
        put16(0x3A, 0x0001) // clean state
        let incompat: UInt32 = encrypted ? (0x0242 | Ext4Superblock.incompatEncrypt) : 0x0242
        put32(0x60, incompat)
        for i in 0..<16 {
            data[base + 0x68 + i] = UInt8(0x10 + i)
        }
        return data
    }

    private func makeQcow2Header(backingPath: String?) -> Data {
        var data = Data(repeating: 0, count: 20)
        data.replaceSubrange(0..<4, with: [81, 70, 73, 251]) // QFI\xfb
        data[7] = 3 // version 3
        if let backingPath, !backingPath.isEmpty {
            let utf8 = Data(backingPath.utf8)
            data[15] = 20 // backing offset = 20
            let len = UInt32(utf8.count)
            data[16] = UInt8((len >> 24) & 0xFF)
            data[17] = UInt8((len >> 16) & 0xFF)
            data[18] = UInt8((len >> 8) & 0xFF)
            data[19] = UInt8(len & 0xFF)
            data.append(utf8)
        }
        return data
    }

    func testSparseAwareChunkedSHA256MatchesDenseZeroFilledFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let emptyURL = dir.appendingPathComponent("empty.bin")
        try Data().write(to: emptyURL)
        let emptyHash = try ChunkedSHA256.hash(fileAt: emptyURL)
        XCTAssertEqual(emptyHash.logicalBytes, 0)
        XCTAssertEqual(emptyHash.sha256.count, 64)

        // 10 MiB file: [0..<4096] = 0xAA, [4 MiB..<8 MiB] = full 4 MiB zero hole, [10 MiB - 100..<10 MiB] = 0xBB
        let totalSize = 10 * 1024 * 1024
        let sparseURL = dir.appendingPathComponent("sparse.img")
        try Data(repeating: 0xAA, count: 4096).write(to: sparseURL)
        let sparseHandle = try FileHandle(forWritingTo: sparseURL)
        try sparseHandle.seek(toOffset: UInt64(totalSize - 100))
        try sparseHandle.write(contentsOf: Data(repeating: 0xBB, count: 100))
        try sparseHandle.close()

        var denseBytes = Data(repeating: 0, count: totalSize)
        denseBytes.replaceSubrange(0..<4096, with: Data(repeating: 0xAA, count: 4096))
        denseBytes.replaceSubrange((totalSize - 100)..<totalSize, with: Data(repeating: 0xBB, count: 100))
        let denseURL = dir.appendingPathComponent("dense.img")
        try denseBytes.write(to: denseURL)

        let sparseResult = try ChunkedSHA256.hash(fileAt: sparseURL)
        let denseResult = try ChunkedSHA256.hash(fileAt: denseURL)
        XCTAssertEqual(sparseResult.logicalBytes, UInt64(totalSize))
        XCTAssertEqual(denseResult.logicalBytes, UInt64(totalSize))
        XCTAssertEqual(sparseResult.sha256, denseResult.sha256)

        // Flipping a single byte inside the middle 4 MiB chunk changes the root SHA-256.
        denseBytes[5 * 1024 * 1024 + 7] = 0x01
        let modifiedURL = dir.appendingPathComponent("modified.img")
        try denseBytes.write(to: modifiedURL)
        XCTAssertNotEqual(try ChunkedSHA256.hash(fileAt: modifiedURL).sha256, sparseResult.sha256)
    }

    func testFullOfflineBackupRecordsDisksSnapshotsConfigImageDependencyAndVerifiesManifest() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sdkRoot = root.appendingPathComponent("sdk", isDirectory: true)
        let avdBase = root.appendingPathComponent("avd", isDirectory: true)
        let outDir = root.appendingPathComponent("backups", isDirectory: true)
        try fm.createDirectory(at: avdBase, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sysImageDir = sdkRoot.appendingPathComponent("system-images/android-35/default/arm64-v8a", isDirectory: true)
        try fm.createDirectory(at: sysImageDir, withIntermediateDirectories: true)
        let sysImgFile = sysImageDir.appendingPathComponent("system.img")
        try Data("SYSIMG".utf8).write(to: sysImgFile)

        let avdDir = avdBase.appendingPathComponent("Island_1.avd", isDirectory: true)
        try fm.createDirectory(at: avdDir, withIntermediateDirectories: true)
        try "avd.ini.encoding=UTF-8\npath=\(avdDir.path)\ntarget=android-35\n".write(
            to: avdBase.appendingPathComponent("Island_1.ini"), atomically: true, encoding: .utf8
        )
        let configText = """
        avd.ini.displayname=Island_1
        abi.type=arm64-v8a
        disk.dataPartition.size=16G
        hw.lcd.density=240
        image.sysdir.1=system-images/android-35/default/arm64-v8a/
        """
        try configText.write(to: avdDir.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)
        try "2.12.0".write(to: avdDir.appendingPathComponent("qemu-version.txt"), atomically: true, encoding: .utf8)

        // 16 GiB sparse FBE userdata disk
        let diskBytes: UInt64 = 16 * 1_073_741_824
        let blocks = (diskBytes - 134_217_728) / 4096
        let userdataURL = avdDir.appendingPathComponent("userdata-qemu.img")
        try makeExt4SuperblockHeader(blocks: blocks, encrypted: true).write(to: userdataURL)
        let udHandle = try FileHandle(forWritingTo: userdataURL)
        try udHandle.truncate(atOffset: diskBytes)
        try udHandle.close()

        try makeQcow2Header(backingPath: "userdata-qemu.img")
            .write(to: avdDir.appendingPathComponent("userdata-qemu.img.qcow2"))
        try Data("FBE_KEY_DISK".utf8).write(to: avdDir.appendingPathComponent("encryptionkey.img"))
        try makeQcow2Header(backingPath: "encryptionkey.img")
            .write(to: avdDir.appendingPathComponent("encryptionkey.img.qcow2"))
        // Real SDK system.img.qcow2 pointing into SDK system-images
        try makeQcow2Header(backingPath: sysImgFile.path)
            .write(to: avdDir.appendingPathComponent("system.img.qcow2"))

        for snap in ["default_boot", "boss_stage"] {
            let snapDir = avdDir.appendingPathComponent("snapshots/\(snap)", isDirectory: true)
            try fm.createDirectory(at: snapDir, withIntermediateDirectories: true)
            try Data("RAM_\(snap)".utf8).write(to: snapDir.appendingPathComponent("ram.bin"))
        }

        // Transient files that must be excluded from archive
        try Data("junk".utf8).write(to: avdDir.appendingPathComponent(".DS_Store"))
        try Data("temp".utf8).write(to: avdDir.appendingPathComponent("transient.tmp"))

        var lib = Library()
        lib.assignPlayerNumbers(["Island_1"])
        try lib.setPlayerTitle("刷本主力", for: "Island_1")
        let grp = try lib.createGroup(name: "日常组")
        lib.assign(["Island_1"], to: grp.id)
        var profile = Profile()
        profile.cores = 6
        profile.memory = 4096
        profile.refresh = 30
        lib.profiles["Island_1"] = profile
        lib.favorites["Island_1"] = ["com.example.rpg"]
        lib.keyMaps["Island_1"] = ["A": .key(.back)]

        let store = AVDStore(base: avdBase)
        let engine = Android(root: sdkRoot)
        let archiveURL = outDir.appendingPathComponent("Island_1.islandbackup")

        let report = try engine.createDeviceBackup(
            for: Device(name: "Island_1"),
            to: archiveURL,
            library: lib,
            store: store
        )

        XCTAssertTrue(fm.fileExists(atPath: archiveURL.path))
        XCTAssertLessThan(report.archiveBytes, 1_048_576) // 16 GiB sparse disk compresses to < 1 MiB
        XCTAssertTrue(report.localImageInstalled)

        let mf = report.manifest
        XCTAssertEqual(mf.deviceName, "Island_1")
        XCTAssertEqual(mf.customTitle, "刷本主力")
        XCTAssertEqual(mf.groupName, "日常组")
        XCTAssertEqual(mf.configuredStorageGB, 16)
        XCTAssertTrue(mf.encryptedFBE)
        XCTAssertEqual(mf.filesystemUUID, "10111213-1415-1617-1819-1a1b1c1d1e1f")
        XCTAssertEqual(mf.imageDependency.targetAPI, "android-35")
        XCTAssertEqual(mf.imageDependency.systemImageID, Android.aospImage)
        XCTAssertEqual(mf.profile.cores, 6)
        XCTAssertEqual(mf.profile.memory, 4096)
        XCTAssertEqual(mf.profile.storageGB, 16)
        XCTAssertEqual(mf.keyMap["A"], .key(.back))
        XCTAssertEqual(mf.favorites, ["com.example.rpg"])
        XCTAssertEqual(Set(mf.snapshots.map(\.name)), Set(["default_boot", "boss_stage"]))

        let archivedPaths = Set(mf.files.map(\.relativePath))
        XCTAssertTrue(archivedPaths.contains("config.ini"))
        XCTAssertTrue(archivedPaths.contains("userdata-qemu.img"))
        XCTAssertTrue(archivedPaths.contains("userdata-qemu.img.qcow2"))
        XCTAssertTrue(archivedPaths.contains("encryptionkey.img"))
        XCTAssertTrue(archivedPaths.contains("system.img.qcow2"))
        XCTAssertTrue(archivedPaths.contains("snapshots/default_boot/ram.bin"))
        XCTAssertTrue(archivedPaths.contains("snapshots/boss_stage/ram.bin"))
        XCTAssertFalse(archivedPaths.contains(".DS_Store"))
        XCTAssertFalse(archivedPaths.contains("transient.tmp"))

        // Standalone re-verification succeeds
        let rechecked = try engine.verifyDeviceBackup(at: archiveURL)
        XCTAssertEqual(rechecked.manifest, mf)

        for path in ["emulator/emulator", "platform-tools/adb", "emulator/qemu-img"] {
            let url = sdkRoot.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: url.path, withDestinationPath: "/usr/bin/true")
        }
        let preview = try engine.previewRestore(at: archiveURL, store: store)
        let staged = try engine.stageRestore(preview, as: "Imported")
        try staged.publish(into: &lib)
        let imported = try store.directory("Imported")
        for path in ["userdata-qemu.img", "encryptionkey.img", "snapshots/boss_stage/ram.bin", "snapshots/default_boot/ram.bin"] {
            let hash = try ChunkedSHA256.hash(fileAt: imported.appendingPathComponent(path))
            XCTAssertEqual(hash.sha256, mf.files.first { $0.relativePath == path }?.sha256)
        }
        XCTAssertEqual(lib.profiles["Imported"], mf.profile)
        XCTAssertEqual(lib.groups.count, 1)
    }

    func testPreflightRejectsOnlineLockedSymlinkExternalPathAndSelfNestedDestination() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let avdBase = root.appendingPathComponent("avd", isDirectory: true)
        let outDir = root.appendingPathComponent("out", isDirectory: true)
        let avdDir = avdBase.appendingPathComponent("SafeTest.avd", isDirectory: true)
        try fm.createDirectory(at: avdDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try "path=\(avdDir.path)\ntarget=android-35\n".write(
            to: avdBase.appendingPathComponent("SafeTest.ini"), atomically: true, encoding: .utf8
        )
        try "avd.ini.displayname=SafeTest\ndisk.dataPartition.size=16G\n".write(
            to: avdDir.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8
        )
        try Data("DATA".utf8).write(to: avdDir.appendingPathComponent("userdata-qemu.img"))

        let store = AVDStore(base: avdBase)
        let engine = Android(root: root.appendingPathComponent("sdk"))
        let archiveURL = outDir.appendingPathComponent("SafeTest.islandbackup")

        // 1. Online device rejected
        XCTAssertThrowsError(
            try engine.createDeviceBackup(
                for: Device(name: "SafeTest", serial: "emulator-5560", ready: true),
                to: archiveURL,
                library: Library(),
                store: store
            )
        )

        // 2. Active PID lock rejected
        let lockFile = avdDir.appendingPathComponent("hardware-qemu.ini.lock")
        try "\(getpid())".write(to: lockFile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(
            try engine.createDeviceBackup(for: Device(name: "SafeTest"), to: archiveURL, library: Library(), store: store)
        )
        try fm.removeItem(at: lockFile)

        // 3. Destination inside AVD directory itself rejected
        let selfNested = avdDir.appendingPathComponent("nested.islandbackup")
        XCTAssertThrowsError(
            try engine.createDeviceBackup(for: Device(name: "SafeTest"), to: selfNested, library: Library(), store: store)
        )

        // 4. Symlink inside AVD rejected
        let outsideSecret = root.appendingPathComponent("secret.img")
        try Data("SECRET".utf8).write(to: outsideSecret)
        let symlinkDisk = avdDir.appendingPathComponent("sdcard.img")
        try fm.createSymbolicLink(at: symlinkDisk, withDestinationURL: outsideSecret)
        XCTAssertThrowsError(
            try engine.createDeviceBackup(for: Device(name: "SafeTest"), to: archiveURL, library: Library(), store: store)
        )
        try fm.removeItem(at: symlinkDisk)

        // 5. Unsafe external backing path in system.img.qcow2 rejected
        let badSysQcow = avdDir.appendingPathComponent("system.img.qcow2")
        try makeQcow2Header(backingPath: outsideSecret.path).write(to: badSysQcow)
        XCTAssertThrowsError(
            try engine.createDeviceBackup(for: Device(name: "SafeTest"), to: archiveURL, library: Library(), store: store)
        )
        try fm.removeItem(at: badSysQcow)

        // 6. Clean offline device now succeeds; writing over symlink destination is rejected without touching target
        _ = try engine.createDeviceBackup(for: Device(name: "SafeTest"), to: archiveURL, library: Library(), store: store)
        let originalArchiveBytes = try Data(contentsOf: archiveURL)
        let symlinkDest = outDir.appendingPathComponent("link.islandbackup")
        try fm.createSymbolicLink(at: symlinkDest, withDestinationURL: archiveURL)
        XCTAssertThrowsError(
            try engine.createDeviceBackup(for: Device(name: "SafeTest"), to: symlinkDest, library: Library(), store: store)
        )
        XCTAssertEqual(try Data(contentsOf: archiveURL), originalArchiveBytes)
    }

    func testTamperedArchiveOrUnlistedMemberFailsVerification() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let avdBase = root.appendingPathComponent("avd", isDirectory: true)
        let avdDir = avdBase.appendingPathComponent("VerifyLab.avd", isDirectory: true)
        try fm.createDirectory(at: avdDir.appendingPathComponent("snapshots/default_boot"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try "path=\(avdDir.path)\ntarget=android-35\n".write(
            to: avdBase.appendingPathComponent("VerifyLab.ini"), atomically: true, encoding: .utf8
        )
        try "avd.ini.displayname=VerifyLab\ndisk.dataPartition.size=16G\n".write(
            to: avdDir.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8
        )
        try Data("ORIGINAL_RAM_STATE".utf8).write(to: avdDir.appendingPathComponent("snapshots/default_boot/ram.bin"))

        let store = AVDStore(base: avdBase)
        let engine = Android(root: root.appendingPathComponent("sdk"))
        let archiveURL = root.appendingPathComponent("VerifyLab.islandbackup")
        _ = try engine.createDeviceBackup(for: Device(name: "VerifyLab"), to: archiveURL, library: Library(), store: store)

        // Extract archive, corrupt ram.bin by 1 byte, repack, and confirm SHA-256 verification catches it
        let unpackDir = root.appendingPathComponent("unpack", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        var tarEnv = ProcessInfo.processInfo.environment
        tarEnv["COPYFILE_DISABLE"] = "1"
        _ = try Android.runBinary(
            URL(fileURLWithPath: "/usr/bin/tar"),
            ["--no-xattrs", "-xzf", archiveURL.path, "-C", unpackDir.path],
            env: tarEnv
        )
        try Data("CORRUPTED_RAM_STATE".utf8).write(to: unpackDir.appendingPathComponent("snapshots/default_boot/ram.bin"))
        let tamperedURL = root.appendingPathComponent("Tampered.islandbackup")
        _ = try Android.runBinary(
            URL(fileURLWithPath: "/usr/bin/tar"),
            ["--no-xattrs", "-czf", tamperedURL.path, "-C", unpackDir.path,
             DeviceBackupManifest.manifestFileName, "config.ini", "snapshots/default_boot/ram.bin"],
            env: tarEnv
        )
        XCTAssertThrowsError(try engine.verifyDeviceBackup(at: tamperedURL)) { error in
            XCTAssertTrue(error.localizedDescription.contains("SHA-256") || error.localizedDescription.contains("字节大小"))
        }

        // Restore original ram.bin, inject an unlisted extra file, and confirm structural check catches it
        try Data("ORIGINAL_RAM_STATE".utf8).write(to: unpackDir.appendingPathComponent("snapshots/default_boot/ram.bin"))
        try Data("UNLISTED".utf8).write(to: unpackDir.appendingPathComponent("extra.bin"))
        let extraMemberURL = root.appendingPathComponent("Extra.islandbackup")
        _ = try Android.runBinary(
            URL(fileURLWithPath: "/usr/bin/tar"),
            ["--no-xattrs", "-czf", extraMemberURL.path, "-C", unpackDir.path,
             DeviceBackupManifest.manifestFileName, "config.ini", "snapshots/default_boot/ram.bin", "extra.bin"],
            env: tarEnv
        )
        XCTAssertThrowsError(try engine.inspectDeviceBackup(at: extraMemberURL)) { error in
            XCTAssertTrue(error.localizedDescription.contains("不一致"))
        }
    }

    func testManifestValidationRejectsTraversalVersionMismatchAndCorruptTotals() throws {
        let validEntry = DeviceBackupFileEntry(
            relativePath: "config.ini",
            category: .config,
            logicalBytes: 32,
            allocatedBytes: 4096,
            sha256: String(repeating: "a", count: 64)
        )
        let baseManifest = DeviceBackupManifest(
            format: DeviceBackupManifest.formatIdentifier,
            schemaVersion: 1,
            digestAlgorithm: ChunkedSHA256.algorithmIdentifier,
            createdAt: Date(),
            appVersion: "0.5.0",
            deviceName: "Island_1",
            customTitle: nil,
            groupName: nil,
            configuredStorageGB: 32,
            isBlank: false,
            encryptedFBE: true,
            filesystemUUID: "10111213-1415-1617-1819-1a1b1c1d1e1f",
            imageDependency: DeviceImageDependency(
                targetAPI: "android-35",
                systemImageID: Android.aospImage,
                systemImageRelPath: "system-images/android-35/default/arm64-v8a/",
                abi: "arm64-v8a"
            ),
            profile: Profile(),
            keyMap: [:],
            favorites: [],
            snapshots: [],
            files: [validEntry],
            totalLogicalBytes: 32,
            totalAllocatedBytes: 4096
        )
        XCTAssertNoThrow(try baseManifest.validate())

        var badVersion = baseManifest
        badVersion.schemaVersion = 2
        XCTAssertThrowsError(try badVersion.validate())

        var traversal = baseManifest
        traversal.files = [
            validEntry,
            DeviceBackupFileEntry(
                relativePath: "../escape.img",
                category: .disk,
                logicalBytes: 10,
                allocatedBytes: 10,
                sha256: String(repeating: "b", count: 64)
            )
        ]
        traversal.totalLogicalBytes = 42
        XCTAssertThrowsError(try traversal.validate())

        var badHash = baseManifest
        badHash.files = [
            DeviceBackupFileEntry(
                relativePath: "config.ini",
                category: .config,
                logicalBytes: 32,
                allocatedBytes: 4096,
                sha256: "not-a-sha256"
            )
        ]
        XCTAssertThrowsError(try badHash.validate())

        var badTotals = baseManifest
        badTotals.totalLogicalBytes = 999
        XCTAssertThrowsError(try badTotals.validate())
    }
}
