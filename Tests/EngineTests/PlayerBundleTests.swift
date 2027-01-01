import XCTest
@testable import Engine

final class PlayerBundleTests: XCTestCase {
    func testCachedPlayerUsesCopiedExecutablesAndSeparateIcon() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let sdk = temp.appendingPathComponent("Android SDK")
        let emulator = sdk.appendingPathComponent("emulator")
        let arch = emulator.appendingPathComponent("qemu/darwin-aarch64")
        let icon = temp.appendingPathComponent("Player.icns")
        let app = PlayerBundle(sdk: sdk, icon: icon, cache: temp.appendingPathComponent("cache"))
        XCTAssertThrowsError(try app.prepare())
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("player".utf8).write(to: icon)
        let binary = arch.appendingPathComponent("qemu-system-aarch64")
        for file in [emulator.appendingPathComponent("emulator"), binary] {
            try Data("original".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let resource = emulator.appendingPathComponent("source.properties")
        try Data([1]).write(to: resource)
        let launch = try app.prepare()
        XCTAssertEqual(try app.prepare(), launch)
        XCTAssertTrue(fm.isExecutableFile(atPath: launch.path))
        let runtime = launch.deletingLastPathComponent()
        let qemu = runtime.appendingPathComponent("qemu/darwin-aarch64/qemu-system-aarch64")
        let contents = runtime.appendingPathComponent("青屿模拟器.app/Contents")
        XCTAssertEqual(qemu.resolvingSymlinksInPath().path, contents.appendingPathComponent("MacOS/qemu-system-aarch64").resolvingSymlinksInPath().path)
        XCTAssertEqual(try Data(contentsOf: contents.appendingPathComponent("Resources/Player.icns")), try Data(contentsOf: icon))
        let linked = try fm.destinationOfSymbolicLink(atPath: runtime.appendingPathComponent("source.properties").path)
        XCTAssertEqual(URL(fileURLWithPath: linked).resolvingSymlinksInPath().path, resource.resolvingSymlinksInPath().path)
        let plugin = temp.appendingPathComponent("libIslandToolbar.dylib")
        try Data("toolbar".utf8).write(to: plugin)
        let enhanced = try app.prepare(toolbar: plugin)
        XCTAssertNotEqual(enhanced, launch)
        let installed = enhanced.deletingLastPathComponent()
            .appendingPathComponent("青屿模拟器.app/Contents/MacOS/generic/libIslandToolbar.dylib")
        XCTAssertEqual(try Data(contentsOf: installed), Data("toolbar".utf8))
        XCTAssertFalse(fm.fileExists(atPath: contents.appendingPathComponent("MacOS/generic").path))
        try Data([2]).write(to: qemu)
        XCTAssertEqual(try String(contentsOf: binary), "original")
        XCTAssertFalse(fm.fileExists(atPath: emulator.appendingPathComponent("青屿模拟器.app").path))
    }
}
