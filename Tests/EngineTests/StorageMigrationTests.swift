import XCTest
@testable import Engine

final class StorageMigrationTests: XCTestCase {
    func testIsolatedMigrationBoot() throws {
        guard let path = ProcessInfo.processInfo.environment["ISLAND_MIGRATION_FIXTURE"],
              AVDStore.standard.base.path == path + "/avd" else {
            throw XCTSkip("需设置独立迁移测试目录与 ANDROID_AVD_HOME")
        }
        let device = Device(name: "Smoke33")
        let sdk = Android(root: Android.standard)
        let destination = ProcessInfo.processInfo.environment["ISLAND_MIGRATION_TARGET"] ?? path
        let folder = URL(fileURLWithPath: destination).appendingPathComponent("另一个目录 " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let old = try sdk.migrateStorage(for: device, to: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("userdata-qemu.img").path))
        XCTAssertEqual(try sdk.storageLocation(for: device).path, folder.appendingPathComponent("Smoke33.avd").standardizedFileURL.path)
    }
}

extension StorageMigrationTests {
    private func fixture(_ body: (AVDStore, Device, URL, URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = AVDStore(base: root.appendingPathComponent("avd"))
        let source = store.base.appendingPathComponent("Test.avd")
        let descriptor = store.base.appendingPathComponent("Test.ini")
        let parent = root.appendingPathComponent("destination")
        try fm.createDirectory(at: source.appendingPathComponent("snapshots/level"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data("path=\(source.path)\npath.rel=avd/Test.avd\ntarget=android-35\n".utf8).write(to: descriptor)
        for file in ["config.ini", "userdata-qemu.img", "snapshots/level/ram.bin", "cache.tmp"] {
            try Data(file.utf8).write(to: source.appendingPathComponent(file))
        }
        try body(store, Device(name: "Test"), source, descriptor, parent)
    }

    func testMigrationCommitsOnlyAfterVerification() throws {
        try fixture { store, device, source, descriptor, parent in
            let original = try Data(contentsOf: descriptor)
            let old = try store.migrate(device, to: parent) { target, updated in
                XCTAssertEqual(try Data(contentsOf: descriptor), original)
                XCTAssertFalse(String(decoding: updated, as: UTF8.self).contains("path.rel"))
                XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("cache.tmp").path))
                try Data("changed".utf8).write(to: target.appendingPathComponent("config.ini"))
            }
            let current = try store.directory(device.name)
            XCTAssertEqual(old.path, source.standardizedFileURL.path)
            XCTAssertEqual(current.path, parent.appendingPathComponent("Test.avd").standardizedFileURL.path)
            for path in ["config.ini", "userdata-qemu.img", "snapshots/level/ram.bin"] {
                XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent(path)), try Data(contentsOf: current.appendingPathComponent(path)))
            }
        }
    }

    func testFailureAndSourceChangesKeepOriginal() throws {
        try fixture { store, device, source, descriptor, parent in
            let original = try Data(contentsOf: descriptor)
            XCTAssertThrowsError(try store.migrate(device, to: parent) { _, _ in throw Issue("boot failed") })
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
            XCTAssertThrowsError(try store.migrate(device, to: parent) { _, _ in
                try Data("concurrent".utf8).write(to: source.appendingPathComponent("userdata-qemu.img"))
            })
            XCTAssertEqual(try Data(contentsOf: descriptor), original)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }

    func testMigrationRejectsLocksConflictsNestedAndLinks() throws {
        try fixture { store, device, source, _, parent in
            let fm = FileManager.default
            func reject(_ destination: URL) {
                XCTAssertThrowsError(try store.migrate(device, to: destination) { _, _ in XCTFail("不应启动验证") })
            }
            reject(source)
            reject(store.base)
            let lock = source.appendingPathComponent("hardware-qemu.ini.lock")
            try Data(String(getpid()).utf8).write(to: lock)
            reject(parent)
            try fm.removeItem(at: lock)
            try fm.createSymbolicLink(at: source.appendingPathComponent("external.img"), withDestinationURL: parent)
            reject(parent)
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }
}

extension StorageMigrationTests {
    func testReplacedDestinationIsNeverRemoved() throws {
        try fixture { store, device, _, descriptor, parent in
            let original = try Data(contentsOf: descriptor)
            let fm = FileManager.default
            let target = parent.appendingPathComponent("Test.avd")
            XCTAssertThrowsError(try store.migrate(device, to: parent) { dir, _ in
                try fm.moveItem(at: dir, to: parent.appendingPathComponent("disconnected"))
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                try Data("keep".utf8).write(to: dir.appendingPathComponent("sentinel"))
            })
            XCTAssertEqual(try Data(contentsOf: descriptor), original)
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("sentinel")), Data("keep".utf8))
        }
    }
}
