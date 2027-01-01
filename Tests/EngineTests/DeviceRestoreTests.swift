import XCTest
@testable import Engine

final class DeviceRestoreTests: XCTestCase {
    func testIsolatedEmulatorRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["ISLAND_RESTORE_FIXTURE"] else {
            throw XCTSkip("需要独立的 Smoke33 测试 AVD")
        }
        let root = URL(fileURLWithPath: path)
        let store = AVDStore(base: root.appendingPathComponent("avd"))
        let engine = Android(root: Android.standard)
        let archive = root.appendingPathComponent(UUID().uuidString + ".islandbackup")
        defer { try? FileManager.default.removeItem(at: archive) }
        var library = Library()
        library.assignPlayerNumbers(["Smoke33"])
        _ = try engine.createDeviceBackup(for: Device(name: "Smoke33"), to: archive, library: library, store: store)
        let destination = AVDStore(base: root.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: destination.base) }
        let preview = try engine.previewRestore(at: archive, store: destination)
        let staged = try engine.stageRestore(preview, as: "Restored33")
        try staged.publish(into: &library)
        XCTAssertNotEqual(library.players["Smoke33"]?.number, library.players["Restored33"]?.number)
    }
}

extension DeviceRestoreTests {
    private func withFixture(_ body: (Android, AVDStore, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sdk = root.appendingPathComponent("sdk")
        let store = AVDStore(base: root.appendingPathComponent("avd"))
        let dir = store.base.appendingPathComponent("Original.avd")
        let image = "system-images/android-35/default/arm64-v8a/"
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for tool in ["emulator/emulator", "platform-tools/adb", image + "system.img"] {
            let url = sdk.appendingPathComponent(tool)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        try Data("path=\(dir.path)\ntarget=android-35\n".utf8).write(to: store.base.appendingPathComponent("Original.ini"))
        let config = "avd.id=Original\nimage.sysdir.1=\(image)\nabi.type=arm64-v8a\ndisk.dataPartition.size=16G\n"
        try Data(config.utf8).write(to: dir.appendingPathComponent("config.ini"))
        try Data("stale".utf8).write(to: dir.appendingPathComponent("hardware-qemu.ini"))
        try Data("userdata".utf8).write(to: dir.appendingPathComponent("userdata-qemu.img"))
        let archive = root.appendingPathComponent("fixture.islandbackup")
        let engine = Android(root: sdk)
        var library = Library()
        library.assignPlayerNumbers(["Original"])
        try library.setPlayerTitle("测试", for: "Original")
        library.favorites["Original"] = ["com.example.app"]
        library.keyMaps["Original"] = ["A": .key(.back)]
        let group = try library.createGroup(name: "测试组")
        library.assign(["Original"], to: group.id)
        _ = try engine.createDeviceBackup(for: Device(name: "Original"), to: archive, library: library, store: store)
        try body(engine, store, archive)
    }

    func testImportRenamesAndRestoresLibrary() throws {
        try withFixture { engine, store, archive in
            let preview = try engine.previewRestore(at: archive, store: store)
            var library = Library()
            library.assignPlayerNumbers(["Original", "Reserved"])
            XCTAssertThrowsError(try preview.checkName("reserved", library: library))
            XCTAssertThrowsError(try engine.stageRestore(preview, as: "Original"))
            let stage = try engine.stageRestore(preview, as: "Imported")
            try stage.publish(into: &library)
            let dir = try store.directory("Imported")
            let config = try store.values(dir.appendingPathComponent("config.ini"))
            XCTAssertEqual(config["avd.id"], "Imported")
            XCTAssertEqual(config["avd.ini.displayname"], "Imported")
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("hardware-qemu.ini").path))
            XCTAssertEqual(library.players["Imported"]?.number, 3)
            XCTAssertEqual(library.players["Imported"]?.title, "测试")
            XCTAssertEqual(library.group(for: "Imported")?.name, "测试组")
            XCTAssertEqual(library.favorites["Imported"], ["com.example.app"])
            XCTAssertEqual(library.keyMaps["Imported"]?["A"], .key(.back))
        }
    }

    func testLateConflictPreservesDescriptorAndLibrary() throws {
        try withFixture { engine, store, archive in
            let preview = try engine.previewRestore(at: archive, store: store)
            var library = Library()
            let descriptor = store.base.appendingPathComponent("New.ini")
            do {
                let stage = try engine.stageRestore(preview, as: "New")
                try Data("concurrent".utf8).write(to: descriptor)
                XCTAssertThrowsError(try stage.publish(into: &library))
            }
            XCTAssertEqual(try Data(contentsOf: descriptor), Data("concurrent".utf8))
            XCTAssertNil(library.players["New"])
            let names = try FileManager.default.contentsOfDirectory(atPath: store.base.path)
            XCTAssertFalse(names.contains("New.avd"))
            XCTAssertFalse(names.contains { $0.hasPrefix(".island-restore-") })
        }
    }

    func testMissingImageAndChangedArchive() throws {
        try withFixture { engine, store, archive in
            let preview = try engine.previewRestore(at: archive, store: store)
            try FileManager.default.removeItem(at: engine.root.appendingPathComponent("system-images"))
            XCTAssertThrowsError(try engine.previewRestore(at: archive, store: store)) {
                XCTAssertTrue($0.localizedDescription.contains(Android.aospImage))
            }
            try Data("broken".utf8).write(to: archive)
            XCTAssertThrowsError(try engine.stageRestore(preview, as: "New"))
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: store.base.path).contains { $0.hasPrefix(".island-restore-") })
        }
    }
}

extension DeviceRestoreTests {
    func testRebaseSystemAndVendorToAnotherSDK() throws {
        let tool = Android.standard.appendingPathComponent("emulator/qemu-img")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: tool.path) else { throw XCTSkip("需要 SDK qemu-img") }
        try withFixture { engine, store, archive in
            let source = try store.directory("Original")
            let image = "system-images/android-35/default/arm64-v8a/"
            try fm.createSymbolicLink(at: engine.root.appendingPathComponent("emulator/qemu-img"), withDestinationURL: tool)
            for base in ["system.img", "vendor.img"] {
                let file = engine.root.appendingPathComponent(image + base)
                try Data(repeating: 0, count: 65536).write(to: file)
                try Android.runBinary(tool, ["create", "-f", "qcow2", "-F", "raw", "-b", file.path,
                                              source.appendingPathComponent(base + ".qcow2").path])
            }
            let url = archive.deletingLastPathComponent().appendingPathComponent("cross.islandbackup")
            _ = try engine.createDeviceBackup(for: Device(name: "Original"), to: url, library: Library(), store: store)
            let moved = Android(root: engine.root.deletingLastPathComponent().appendingPathComponent("another-sdk"))
            try fm.moveItem(at: engine.root, to: moved.root)
            let preview = try moved.previewRestore(at: url, store: store)
            let stage = try moved.stageRestore(preview, as: "Cross")
            var library = Library()
            try stage.publish(into: &library)
            for base in ["system.img", "vendor.img"] {
                let file = try store.directory("Cross").appendingPathComponent(base + ".qcow2")
                let info = try Android.runBinary(tool, ["info", "--output=json", file.path])
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(info.utf8)) as? [String: Any])
                XCTAssertEqual(json["backing-filename"] as? String, moved.root.appendingPathComponent(image + base).path)
            }
        }
    }
}

extension DeviceRestoreTests {
    func testExclusiveDescriptorFailureRollsBackPublishedDirectory() throws {
        try withFixture { engine, store, archive in
            let preview = try engine.previewRestore(at: archive, store: store)
            let stage = try engine.stageRestore(preview, as: "New")
            let fm = FileManager.default
            let link = store.base.appendingPathComponent("New.ini")
            // A dangling link passes fileExists but must never be replaced by the final rename.
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "missing")
            var library = Library()
            XCTAssertThrowsError(try stage.publish(into: &library)) {
                XCTAssertTrue($0.localizedDescription.contains("注册设备失败"))
            }
            XCTAssertNil(library.players["New"])
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "missing")
            XCTAssertFalse(fm.fileExists(atPath: store.base.appendingPathComponent("New.avd").path))
        }
    }
}
