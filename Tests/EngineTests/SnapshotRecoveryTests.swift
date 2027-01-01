import XCTest
@testable import Engine

final class SnapshotRecoveryTests: XCTestCase {
    private let errorLog = """
    INFO | Loading snapshot 'checkpoint'...
    WARNING | Error -1 from the snapshot callback
    WARNING | Failed to load snapshot 'checkpoint'
    """

    func testOnlyExplicitFailureOfSelectedSnapshotQualifies() {
        for log in ["", "Failed to save snapshot 'checkpoint'", "Failed to load snapshot 'other'",
                    "Boot timed out", "Loading snapshot 'checkpoint'...\nGPU crashed"] {
            XCTAssertEqual(SnapshotAttempt.classify(log, name: "checkpoint"), .unknown)
        }
        XCTAssertEqual(SnapshotAttempt.classify(errorLog, name: "checkpoint"),
                       .failed(reason: "快照加载失败", nativeColdBoot: false))
        XCTAssertEqual(SnapshotAttempt.classify(errorLog + "\nSuccessfully loaded snapshot 'checkpoint' using 123 ms",
                                                name: "checkpoint"), .loaded)
    }

    func testNativeRecoveryNeverStartsAnotherProcess() {
        let text = errorLog + "\nUSER_INFO | The emulator is starting from scratch. Reason: different renderer configured"
        let result = SnapshotAttempt.classify(text, name: "checkpoint")
        XCTAssertEqual(result, .failed(reason: "快照与当前渲染器不匹配", nativeColdBoot: true))
        XCTAssertFalse(result.shouldRetry(exitedAbnormally: true, wasReady: false, stopRequested: false, offline: true))
    }

    func testRetryRequiresAbnormalPreReadyExitAndOfflineIdentity() {
        let result = SnapshotAttempt.classify(errorLog, name: "checkpoint")
        for mask in 0..<16 {
            XCTAssertEqual(result.shouldRetry(exitedAbnormally: mask & 1 != 0, wasReady: mask & 2 != 0,
                                              stopRequested: mask & 4 != 0, offline: mask & 8 != 0), mask == 9)
        }
        for other in [SnapshotAttempt.Outcome.loaded, .unknown] {
            XCTAssertFalse(other.shouldRetry(exitedAbnormally: true, wasReady: false, stopRequested: false, offline: true))
        }
    }

    func testBackupRetainsMetadataMemoryAndDiskEvenWhenSDKDeletesOriginal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("Test.avd")
        let snap = dir.appendingPathComponent("snapshots/checkpoint")
        try fm.createDirectory(at: snap, withIntermediateDirectories: true)
        let files = ["snapshots/checkpoint/snapshot.pb", "snapshots/checkpoint/ram.bin",
                     "userdata-qemu.img.qcow2", "encryptionkey.img"]
        for path in files { try Data(path.utf8).write(to: dir.appendingPathComponent(path)) }
        let log = root.appendingPathComponent("launch.log")
        let attempt = try SnapshotAttempt.protect(directory: dir, name: "checkpoint", log: log)
        XCTAssertEqual(attempt.outcome(), .unknown)
        try Data(errorLog.utf8).write(to: log)
        XCTAssertEqual(attempt.outcome(), .failed(reason: "快照加载失败", nativeColdBoot: false))
        try fm.removeItem(at: snap)
        try Data("changed".utf8).write(to: dir.appendingPathComponent("userdata-qemu.img.qcow2"))
        for path in files {
            XCTAssertEqual(try Data(contentsOf: attempt.backup.appendingPathComponent(path)), Data(path.utf8))
        }
        attempt.discardTemporaryCopy()
        XCTAssertFalse(fm.fileExists(atPath: attempt.backup.path))
        XCTAssertTrue(fm.fileExists(atPath: dir.path))
    }

    func testRejectsLinkedBackupDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("Test.avd")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent(".island-snapshot-recovery"), withDestinationURL: root)
        XCTAssertThrowsError(try SnapshotAttempt.protect(directory: dir, name: "checkpoint", log: root))
    }
}
