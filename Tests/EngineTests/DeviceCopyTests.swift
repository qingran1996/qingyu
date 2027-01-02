import XCTest
@testable import Engine

final class DeviceCopyTests: XCTestCase {
    private let fm = FileManager.default
    private let device = Device(name: "Original")
    private var root: URL!
    private var store: AVDStore { AVDStore(base: root) }
    private var source: URL { root.appendingPathComponent("Original.avd") }
    private var disk: URL { source.appendingPathComponent("userdata-qemu.img") }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: source.appendingPathComponent("data/nested"), withIntermediateDirectories: true)
        try Data("path=\(source.path)\ntarget=android-35\n".utf8).write(to: root.appendingPathComponent("Original.ini"))
        try Data("avd.name=Original\n".utf8).write(to: source.appendingPathComponent("config.ini"))
        try Data([1, 2, 3]).write(to: disk)
        try Data([4]).write(to: source.appendingPathComponent("data/nested/item"))
        try fm.createDirectory(at: source.appendingPathComponent("snapshots"), withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testTwoIndependentClonesAndNestedData() throws {
        for name in ["First", "Second"] {
            let result = try store.duplicate(device, as: name)
            XCTAssertEqual(result.cloned + result.copied, 2)
            if try root.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning == true {
                XCTAssertEqual(result.cloned, 2)
            }
            let dir = try store.directory(name)
            XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("snapshots").path))
            let file = dir.appendingPathComponent(disk.lastPathComponent)
            XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data([name == "First" ? 8 : 9]))
            try handle.close()
        }
        XCTAssertEqual(try Data(contentsOf: disk), Data([1, 2, 3]))
        try Data([0]).write(to: disk)
        XCTAssertEqual(try Data(contentsOf: store.directory("First").appendingPathComponent(disk.lastPathComponent)), Data([8, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: store.directory("Second").appendingPathComponent(disk.lastPathComponent)), Data([9, 2, 3]))
    }

    func testCrossVolumeAndUnsupportedCloningFallBack() throws {
        for (name, code) in [("Cross", POSIXErrorCode.EXDEV), ("Unsupported", .ENOTSUP)] {
            let result = try store.duplicate(device, as: name) { _, _ in throw POSIXError(code) }
            XCTAssertEqual(result.cloned, 0)
            XCTAssertEqual(result.copied, 2)
            let dir = try store.directory(name)
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(disk.lastPathComponent)), Data([1, 2, 3]))
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("data/nested/item")), Data([4]))
        }
    }

    func testSparseDiskFallbackPreservesHolesAndTrailingData() throws {
        let handle = try FileHandle(forWritingTo: disk)
        try handle.seek(toOffset: 16 * 1024 * 1024)
        try handle.write(contentsOf: Data([42]))
        try handle.close()
        let original = try disk.resourceValues(forKeys: [.fileAllocatedSizeKey, .fileSizeKey])
        try store.duplicate(device, as: "Sparse") { _, _ in throw POSIXError(.EXDEV) }
        let destination = try store.directory("Sparse").appendingPathComponent(disk.lastPathComponent)
        XCTAssertTrue(fm.contentsEqual(atPath: disk.path, andPath: destination.path))
        if let size = original.fileSize, let allocated = original.fileAllocatedSize, allocated < size / 2 {
            let copy = try destination.resourceValues(forKeys: [.fileAllocatedSizeKey])
            XCTAssertLessThan(try XCTUnwrap(copy.fileAllocatedSize), size / 2)
        }
    }

    func testCollisionDuringCopyPreservesOtherDescriptor() throws {
        let descriptor = root.appendingPathComponent("Failed.ini")
        let other = Data("another device".utf8)
        XCTAssertThrowsError(try store.duplicate(device, as: "Failed") { from, to in
            try self.fm.copyItem(at: from, to: to)
            if !self.fm.fileExists(atPath: descriptor.path) { try other.write(to: descriptor) }
        })
        XCTAssertEqual(try Data(contentsOf: descriptor), other)
        try fm.removeItem(at: descriptor)
        try checkUnpublished()
    }

    func testCopyFailureCleansPartialFilesWithoutRetrying() throws {
        for code in [POSIXErrorCode.ENOSPC, .EACCES, .EIO] {
            var count = 0
            XCTAssertThrowsError(try store.duplicate(device, as: "Failed") { from, to in
                count += 1
                if count == 2 { throw POSIXError(code) }
                try self.fm.copyItem(at: from, to: to)
            }) { XCTAssertEqual(($0 as? POSIXError)?.code, code) }
            XCTAssertEqual(count, 2)
            try checkUnpublished()
        }
    }

    func testNestedLinkAndChangedSourceAbort() throws {
        let link = source.appendingPathComponent("data/nested/link")
        try fm.createSymbolicLink(at: link, withDestinationURL: disk)
        XCTAssertThrowsError(try store.duplicate(device, as: "Failed"))
        try checkUnpublished()
        try fm.removeItem(at: link)
        XCTAssertThrowsError(try store.duplicate(device, as: "Failed") { from, to in
            try self.fm.copyItem(at: from, to: to)
            try Data("changed".utf8).write(to: self.source.appendingPathComponent("config.ini"))
        })
        try checkUnpublished()
    }

    private func checkUnpublished() throws {
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), ["Original.avd", "Original.ini"])
        XCTAssertEqual(try Data(contentsOf: disk), Data([1, 2, 3]))
    }
}
