import XCTest
@testable import Engine

final class ConfigurationTests: XCTestCase {
    func testLaunchFlags() throws {
        var p = Profile()
        XCTAssertEqual(try p.arguments(), ["-cores","4","-memory","2048","-skin","1600x900","-gpu","auto","-no-boot-anim","-no-sim","-feature","Vulkan,-VirtualScene,-ScreenRecording","-qemu","-m","2048"])
        p.slim = false
        p.memory = 4096
        XCTAssertEqual(try p.arguments(), ["-cores","4","-memory","4096","-skin","1600x900","-gpu","auto","-feature","Vulkan"])
        p.vulkan = false
        XCTAssertEqual(try p.arguments().suffix(4), ["-gpu","swiftshader","-feature","-Vulkan"])
        p.renderer = .host
        XCTAssertThrowsError(try p.arguments())
        p.renderer = .lavapipe
        p.orientation = .portrait
        XCTAssertEqual(try p.arguments().suffix(4), ["-gpu","lavapipe","-feature","-Vulkan"])
        XCTAssertEqual(p.width, 900)
        p.memory = 1400
        XCTAssertThrowsError(try p.arguments())
        p.memory = 2048
        XCTAssertEqual(try p.arguments().suffix(3), ["-qemu","-m","2048"])
        p.memory = 3072
        p.longEdge = 999
        XCTAssertThrowsError(try p.arguments())
        p.longEdge = 1280
        p.shortEdge = 720
        p.dpi = 500
        XCTAssertThrowsError(try p.arguments())
    }

    func testSlimQuickBootKeepsSDKModemBackend() throws {
        for vulkan in [true, false] {
            var profile = Profile()
            profile.slim = true
            profile.vulkan = vulkan
            let args = try profile.arguments()
            let feature = try XCTUnwrap(args.firstIndex(of: "-feature"))
            XCTAssertFalse(args[feature + 1].split(separator: ",").contains("-ModemSimulator"))
            XCTAssertTrue(args.contains("-no-sim"))
            XCTAssertFalse(args.contains("-no-snapshot-save"))
            XCTAssertFalse(args.contains("-no-snapshot"))
        }
    }

    func testTemplatesBatchAndLegacyMigration() throws {
        let legacyJSON = #"{"favorites":{},"templates":{},"profiles":{"Island_1":{"shortEdge":900,"memory":4096,"cores":4,"orientation":"横屏","renderer":"auto","dpi":240,"longEdge":1600,"storageGB":10,"vulkan":true},"Custom":{"shortEdge":900,"memory":6144,"cores":6,"orientation":"横屏","renderer":"auto","dpi":240,"longEdge":1600,"vulkan":true}},"pending":[],"standard":{"shortEdge":900,"memory":4096,"cores":4,"orientation":"横屏","renderer":"auto","dpi":240,"longEdge":1600,"vulkan":true}}"#
        var migrated = try JSONDecoder().decode(Library.self, from: Data(legacyJSON.utf8))
        migrated.upgradeLegacyDefaults()
        XCTAssertEqual(migrated.optimizationVersion, 1)
        XCTAssertEqual(migrated.standard.memory, 2048)
        XCTAssertTrue(migrated.standard.slim)
        XCTAssertEqual(migrated.profiles["Island_1"]?.memory, 2048)
        XCTAssertEqual(migrated.profiles["Island_1"]?.slim, true)
        XCTAssertEqual(migrated.profiles["Custom"]?.memory, 6144)
        XCTAssertEqual(migrated.profiles["Custom"]?.slim, true)
        XCTAssertTrue(migrated.pending.contains("Island_1"))

        var lib = Library()
        var profile = Profile()
        profile.renderer = .swiftshader
        lib.templates["自定义"] = profile
        try lib.apply(profile, to: ["A","B"])
        lib.favorites["A"] = ["com.a"]
        lib.transfer(from: "A", to: "C", rename: false)
        lib.transfer(from: "A", to: "D", rename: true)
        lib.profiles["B"]?.memory = 3072
        let actual = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(lib))
        XCTAssertNil(actual.profiles["A"])
        XCTAssertEqual(actual.pending, Set(["B","C","D"]))
        XCTAssertEqual(actual.favorites["D"], ["com.a"])
        XCTAssertEqual(actual.profiles["C"], actual.templates["自定义"])
        XCTAssertEqual(actual.profiles["B"]?.memory, 3072)
        XCTAssertEqual(actual.profiles["D"]?.memory, 2048)
    }

    func testHardwareSlimmingAndRestore() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let src = base.appendingPathComponent("Slim.avd")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let store = AVDStore(base: base)
        let d = Device(name: "Slim")
        try Data("path=\(src.path)\ntarget=android-35\n".utf8).write(to: base.appendingPathComponent("Slim.ini"))
        try Data("disk.dataPartition.path=<temp>\nhw.camera.back=emulated\nhw.gsmModem=yes\nhw.gps=yes\nhw.sdCard=yes\n".utf8).write(to: src.appendingPathComponent("config.ini"))
        var p = Profile()
        XCTAssertTrue(try store.configureHardware(p, for: d))
        XCTAssertFalse(try store.configureHardware(p, for: d))
        let slimValues = try store.values(src.appendingPathComponent("config.ini"))
        XCTAssertEqual(slimValues["hw.camera.back"], "none")
        XCTAssertEqual(slimValues["hw.gsmModem"], "no")
        XCTAssertEqual(slimValues["hw.gps"], "no")
        XCTAssertEqual(slimValues["hw.sdCard"], "no")
        XCTAssertEqual(slimValues["hw.accelerometer"], "no")
        p.orientation = .automatic
        XCTAssertTrue(try store.configureHardware(p, for: d))
        XCTAssertFalse(try store.configureHardware(p, for: d))
        let automatic = try store.values(src.appendingPathComponent("config.ini"))
        XCTAssertEqual(automatic["hw.accelerometer"], "yes")
        XCTAssertEqual(automatic["hw.gyroscope"], "no")
        p.orientation = .portrait
        XCTAssertTrue(try store.configureHardware(p, for: d))
        XCTAssertEqual(try store.values(src.appendingPathComponent("config.ini"))["hw.accelerometer"], "no")
        p.slim = false
        XCTAssertTrue(try store.configureHardware(p, for: d))
        let restored = try store.values(src.appendingPathComponent("config.ini"))
        XCTAssertEqual(restored["hw.camera.back"], "emulated")
        XCTAssertEqual(restored["hw.gsmModem"], "yes")
    }

    func testCopyDisksAndRejectUnsafeBacking() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let src = base.appendingPathComponent("A.avd")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let store = AVDStore(base: base)
        let d = Device(name: "A")
        try Data("path=\(src.path)\ntarget=android-35\n".utf8).write(to: base.appendingPathComponent("A.ini"))
        try Data("avd.name=A\nhw.ramSize=3G\n".utf8).write(to: src.appendingPathComponent("config.ini"))
        let disk = src.appendingPathComponent("userdata-qemu.img")
        try Data([1,2,3]).write(to: disk)
        try store.setDensity(240, for: d)
        try store.setDensity(320, for: d)
        XCTAssertEqual(try store.readProfile("A").dpi, 320)
        XCTAssertEqual(try String(contentsOf: src.appendingPathComponent("config.ini.island-original")), "avd.name=A\nhw.ramSize=3G\n")
        let lock = src.appendingPathComponent("hardware-qemu.ini.lock")
        try Data("\(getpid())".utf8).write(to: lock)
        XCTAssertThrowsError(try store.duplicate(d, as: "B"))
        try fm.removeItem(at: lock)
        let multi = src.appendingPathComponent("multiinstance.lock")
        try Data().write(to: multi)
        let handle = try FileHandle(forWritingTo: multi)
        XCTAssertTrue(store.inUse(src))
        try handle.close()
        XCTAssertFalse(store.inUse(src))
        func header(_ path: String) -> Data {
            var data = Data(repeating: 0, count: 20)
            data.replaceSubrange(0..<4, with: [81,70,73,251])
            data[15] = 20
            data[19] = UInt8(path.utf8.count)
            data.append(Data(path.utf8))
            return data
        }
        let overlay = disk.appendingPathExtension("qcow2")
        try header("/outside/base.img").write(to: overlay)
        XCTAssertThrowsError(try store.duplicate(d, as: "B"))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("B.ini").path))
        try header("userdata-qemu.img").write(to: overlay)
        try store.duplicate(d, as: "B")
        XCTAssertThrowsError(try store.duplicate(d, as: "B"))
        XCTAssertThrowsError(try store.duplicate(d, as: "../B"))
        let copy = try store.directory("B")
        XCTAssertEqual(try store.readProfile("B").memory, 3072)
        XCTAssertEqual(try store.values(copy.appendingPathComponent("config.ini"))["avd.ini.displayname"], "B")
        try Data([4]).write(to: copy.appendingPathComponent("userdata-qemu.img"))
        XCTAssertEqual(try Data(contentsOf: disk), Data([1,2,3]))
    }

    func testDriverParsing() throws {
        XCTAssertThrowsError(try Drivers(["one,two","angle"]))
        XCTAssertThrowsError(try Drivers(["one;echo","native"]))
        XCTAssertThrowsError(try Drivers(["one,one","angle,native"]))
    }
}
