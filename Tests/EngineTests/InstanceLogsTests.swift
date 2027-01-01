import XCTest
@testable import Engine

final class InstanceLogsTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: InstanceLogs { InstanceLogs(root: root.appendingPathComponent("Instances")) }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func make(_ name: String, days: Int = 0, text: String = "1234") throws -> URL {
        let url = try store.directory(name).appendingPathComponent(UUID().uuidString + ".log")
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(days) * -86400)], ofItemAtPath: url.path)
        return url
    }

    func testPrunesExpiredThenOldestAcrossInstances() throws {
        _ = try make("Island_1", days: 31)
        _ = try make("Island_2", days: 12)
        let keep = try make("Island_1", days: 1)
        XCTAssertEqual(try store.prune(days: 30, limit: 8), 1)
        XCTAssertEqual(try store.prune(days: 30, limit: 4), 1)
        XCTAssertEqual(try store.entries().map { $0.url.resolvingSymlinksInPath().path }, [keep.resolvingSymlinksInPath().path])
    }

    func testNeverTouchesUnknownFilesLinksOrSnapshots() throws {
        let fm = FileManager.default
        let folder = try store.directory("A")
        let other = root.appendingPathComponent(".island-snapshot-recovery")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let target = other.appendingPathComponent(UUID().uuidString + ".log")
        try Data("secret".utf8).write(to: target)
        try fm.createSymbolicLink(at: folder.appendingPathComponent(UUID().uuidString + ".log"), withDestinationURL: target)
        try fm.createSymbolicLink(at: store.root.appendingPathComponent("B"), withDestinationURL: other)
        let unknown = folder.appendingPathComponent("notes.log")
        try Data("keep".utf8).write(to: unknown)
        XCTAssertThrowsError(try store.directory("../invalid"))
        XCTAssertThrowsError(try store.directory("B"))
        XCTAssertEqual(try store.prune(days: 1, limit: 1), 0)
        XCTAssertTrue(try store.entries().isEmpty)
        XCTAssertEqual(try String(contentsOf: target), "secret")
        XCTAssertEqual(try String(contentsOf: unknown), "keep")
    }

    func testLiveFileIsLockedThenExitStatusIsRecorded() throws {
        let url = try make("Live")
        let file = try FileHandle(forWritingTo: url)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "echo example; exit 12"]
        child.standardOutput = file
        try InstanceLogs.attach(file, to: child)
        XCTAssertEqual(try store.prune(days: 1, limit: 1), 0)
        XCTAssertTrue(try XCTUnwrap(store.entries().first).active)
        try child.run()
        child.waitUntilExit()
        for _ in 0..<100 {
            if try store.entries().first?.exitSummary != nil { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let result = try XCTUnwrap(store.entries().first)
        XCTAssertEqual(result.exitSummary, "退出码 12")
        XCTAssertFalse(result.active)
        XCTAssertTrue(try String(contentsOf: url).contains("example"))
        XCTAssertEqual(try store.prune(days: 1, limit: 1), 1)
    }
}
