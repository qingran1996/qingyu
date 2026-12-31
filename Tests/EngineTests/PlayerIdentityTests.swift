import XCTest
import AppKit
@testable import Engine

final class PlayerIdentityTests: XCTestCase {
    func testNaturalOrderStableThroughRefreshAndPersistence() throws {
        var library = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
        library.assignPlayerNumbers(["Player_10", "Player_2", "Player_1"])
        XCTAssertEqual(library.players["Player_2"]?.badge, "02")
        XCTAssertEqual(library.players["Player_10"]?.number, 3)
        library.assignPlayerNumbers(["Player_10", "Other"])
        XCTAssertEqual(library.players["Other"]?.number, 4)
        let restored = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(restored.players, library.players)
    }

    func testRenameKeepsIdentityButCopyGetsNewNumber() throws {
        var library = Library()
        library.assignPlayerNumbers(["One"])
        try library.setPlayerTitle("  日常任务 🎮  ", for: "One")
        library.transfer(from: "One", to: "Two", rename: false)
        XCTAssertEqual(library.players["Two"]?.label(for: "Two"), "02 · Two")
        library.transfer(from: "One", to: "New", rename: true)
        XCTAssertNil(library.players["One"])
        XCTAssertEqual(library.players["New"]?.label(for: "New"), "01 · 日常任务 🎮")
        try library.setPlayerTitle(" ", for: "New")
        XCTAssertEqual(library.players["New"]?.label(for: "New"), "01 · New")
    }

    func testRejectsInvalidTitleWithoutOverwritingExistingName() throws {
        var library = Library()
        library.assignPlayerNumbers(["One"])
        try library.setPlayerTitle("游戏", for: "One")
        for title in ["A\nB", "a/b", "a:b", String(repeating: "x", count: 33)] {
            XCTAssertThrowsError(try library.setPlayerTitle(title, for: "One"))
            XCTAssertEqual(library.players["One"]?.title, "游戏")
        }
        XCTAssertThrowsError(try library.setPlayerTitle("X", for: "Missing"))
    }

    func testDuplicateNumbersRepairedOnLoad() throws {
        let json = #"{"players":{"A":{"number":2},"B":{"number":2},"C":{"number":0}}}"#
        let library = try JSONDecoder().decode(Library.self, from: Data(json.utf8))
        XCTAssertEqual(library.players["A"]?.number, 2)
        XCTAssertEqual(Set(library.players.values.map(\.number)), [1, 2, 3])
    }

    func testNumberedBundlesKeepIconsCacheAndLaunchersSeparate() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let sdk = root.appendingPathComponent("test SDK")
        let emulator = sdk.appendingPathComponent("emulator")
        let arch = emulator.appendingPathComponent("qemu/darwin-aarch64")
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        let helper = root.appendingPathComponent("PlayerLauncher")
        let machine = arch.appendingPathComponent("qemu-system-aarch64")
        for url in [emulator.appendingPathComponent("emulator"), machine, helper] {
            try Data(url.lastPathComponent.utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let icon = root.appendingPathComponent("test.png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.bitmapData).update(repeating: 255, count: bitmap.bytesPerRow * 128)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: icon)
        let builder = PlayerBundle(sdk: sdk, icon: icon, cache: root.appendingPathComponent("players"))
        var library = Library()
        library.assignPlayerNumbers(["A", "B"])
        func prepare(_ name: String) throws -> URL {
            try builder.prepare(identity: library.players[name], deviceName: name, helper: helper).deletingLastPathComponent()
        }
        let first = try prepare("A"), second = try prepare("B")
        XCTAssertEqual(first, try prepare("A"))
        XCTAssertNotEqual(first, second)
        func contents(_ dir: URL, _ path: String) throws -> Data {
            try Data(contentsOf: dir.appendingPathComponent("青屿模拟器.app/Contents/" + path))
        }
        XCTAssertNotEqual(try contents(first, "Resources/Player.icns"), try contents(second, "Resources/Player.icns"))
        XCTAssertEqual(try contents(first, "MacOS/qemu-system-aarch64"), try Data(contentsOf: machine))
        XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("qemu/darwin-aarch64/qemu-system-aarch64")), try Data(contentsOf: helper))
        try library.setPlayerTitle("副本", for: "B")
        let renamed = try prepare("B")
        XCTAssertNotEqual(renamed, second)
        let info = try PropertyListSerialization.propertyList(from: contents(renamed, "Info.plist"), format: nil) as? [String: Any]
        XCTAssertEqual(info?["CFBundleIdentifier"] as? String, "local.island.Android.Player.2")
        XCTAssertEqual(info?["CFBundleDisplayName"] as? String, "青屿 02 · 副本")
    }
}
