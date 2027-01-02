import XCTest
@testable import Engine

final class ToolbarVisibilityTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testHiddenByDefaultAndExplicitVisibilityPersistsPerDevice() throws {
        let a = ToolbarVisibility(avd: root)
        let second = root.appendingPathComponent("other.avd")
        try fm.createDirectory(at: second, withIntermediateDirectories: false)
        XCTAssertTrue(a.hidden)
        XCTAssertFalse(try a.setHidden(true, pid: nil))
        XCTAssertTrue(ToolbarVisibility(avd: root).hidden)
        XCTAssertTrue(ToolbarVisibility(avd: second).hidden)
        XCTAssertFalse(try a.setHidden(false, pid: nil))
        XCTAssertFalse(ToolbarVisibility(avd: root).hidden)
        XCTAssertTrue(ToolbarVisibility(avd: second).hidden)
        XCTAssertFalse(try a.setHidden(true, pid: nil))
        XCTAssertTrue(ToolbarVisibility(avd: root).hidden)
    }

    func testOnlyCurrentPlayerCanConfirmChange() throws {
        let control = ToolbarVisibility(avd: root)
        try control.prepare()
        let reply = control.directory.appendingPathComponent("state.tmp")
        try Data("999 hidden".utf8).write(to: reply)
        XCTAssertFalse(try control.setHidden(true, pid: 998))
        try Data("998 visible".utf8).write(to: reply)
        XCTAssertTrue(try control.setHidden(false, pid: 998))
    }

    func testLaunchEnvironmentAndSymlinkRefusal() throws {
        let control = ToolbarVisibility(avd: root)
        let process = Process()
        process.environment = ["ANDROID_HOME": "test"]
        try control.configure(process, name: "Smoke", port: 5584)
        XCTAssertEqual(process.environment?["ISLAND_SERIAL"], "emulator-5584")
        XCTAssertEqual(process.environment?["ISLAND_AVD_NAME"], "Smoke")
        XCTAssertEqual(process.environment?["ISLAND_TOOLBAR_DIR"], control.directory.path)
        XCTAssertEqual(process.environment?["QT_QPA_GENERIC_PLUGINS"], "islandtoolbar")
        XCTAssertEqual(process.environment?["ANDROID_HOME"], "test")
        try fm.removeItem(at: control.directory)
        try fm.createSymbolicLink(at: control.directory, withDestinationURL: root)
        XCTAssertThrowsError(try control.setHidden(true, pid: nil))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("visibility").path))
    }
}
