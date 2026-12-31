import XCTest
@testable import Engine

final class PhaseTwoTests: XCTestCase {
    func testLegacyProfileAndLightTemplate() throws {
        let old = #"{"cores":4,"memory":4096,"longEdge":1600,"shortEdge":900,"dpi":240,"orientation":"横屏","renderer":"auto","vulkan":true}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(old.utf8))
        XCTAssertEqual(profile.capacity, 32)
        XCTAssertEqual(profile.refresh, 60)
        XCTAssertNil(profile.backgroundFPS)
        XCTAssertNil(profile.muteInBackground)
        XCTAssertTrue(profile.slim)
        var light = Profile.lightweight
        XCTAssertEqual(light.capacity, 32)
        XCTAssertEqual(light.memory, 1792)
        XCTAssertEqual(try light.arguments().prefix(2), ["-vsync-rate", "30"])
        XCTAssertEqual(try light.arguments().suffix(3), ["-qemu", "-m", "1792"])
        light.refresh = 1
        XCTAssertThrowsError(try light.arguments())
    }

    func testDiskIsInitializedOnlyBeforeFirstBoot() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let store = AVDStore(base: folder), d = Device(name: "Test")
        try Data("path=\(folder.path)\n".utf8).write(to: folder.appendingPathComponent("Test.ini"))
        let config = folder.appendingPathComponent("config.ini")
        try Data("disk.dataPartition.size = 10240M\ndisk.dataPartition.path=<temp>\nhw.lcd.density=420\n".utf8).write(to: config)
        XCTAssertEqual(try store.readProfile("Test").storageGB, 10)
        XCTAssertThrowsError(try store.initializeStorage(7, for: d))
        for size in Profile.sizes {
            try store.initializeStorage(size, for: d)
            XCTAssertEqual(try store.readProfile("Test").storageGB, size)
            XCTAssertEqual(try store.readProfile("Test").dpi, 420)
        }
        let before = try Data(contentsOf: config)
        try Data([1]).write(to: folder.appendingPathComponent("userdata-qemu.img"))
        XCTAssertThrowsError(try store.initializeStorage(32, for: d))
        XCTAssertEqual(try Data(contentsOf: config), before)
    }

    func testFramesExcludeMissingStaleAndUnpresentedBuffers() throws {
        let rows = """
        16666666
        0 0 0
        1 1000000000 4
        1 1020000000 4
        1 1040000000 4
        1 1080000000 4
        1 9223372036854775807 4
        """
        let sample = try XCTUnwrap(FrameSample.parse(rows, now: 1.1))
        XCTAssertEqual(sample.fps, 37.5, accuracy: 0.01)
        XCTAssertEqual(sample.p95, 40)
        XCTAssertNil(FrameSample.parse(rows, now: 10))
        XCTAssertNil(FrameSample.parse("0 0 0", now: 1))
    }

    func testHostCPUUsesProcessLifetime() {
        func sample(_ start: UInt64, _ time: Double, _ consumed: Double) -> HostSample {
            HostSample(pid: 123, start: start, seconds: time, cpuTime: consumed, memory: 1, gpu: nil)
        }
        let initial = sample(1, 2, 1)
        XCTAssertEqual(sample(1, 4, 4).cpu(since: initial), 150)
        XCTAssertNil(sample(2, 4, 4).cpu(since: initial))
        XCTAssertNil(initial.cpu(since: initial))
    }

    func testGameAndTransferGuards() throws {
        let modes = "com.test current mode: standard, available game modes: [standard,custom]"
        XCTAssertTrue(Android.canLimit(modes, configs: "No interventions found for com.test"))
        XCTAssertFalse(Android.canLimit(modes, configs: "com.test interventions: custom"))
        XCTAssertFalse(Android.canLimit("current mode: custom,", configs: "No interventions found for com.test"))
        XCTAssertFalse(Android.safePackage("com.test; pwd"))
        XCTAssertThrowsError(try Android.apkPaths("package:/data/app/../outside.apk"))
        XCTAssertThrowsError(try Android.apkPaths(""))
        XCTAssertEqual(try Android.apkPaths("package:/data/app/xyz/base.apk\npackage:/data/app/xyz/config.apk").count, 2)
    }

    func testGuestMetricsAndPolicyRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = root.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let deviceName = "Lab_" + UUID().uuidString
        let script = #"""
        #!/bin/bash
        cd "$ANDROID_HOME"
        shift 2
        case "$*" in
          "emu avd name"|"shell getprop ro.boot.qemu.avd_name") echo "\#(deviceName)" ;;
          "shell df -k /data"*) printf '/dev/block/dm-44  32820428 810860 31912672  3%% /data/user/0\nMemTotal: 2097152 kB\nMemAvailable: 1048576 kB\n[V] volume is 5 in range [0..15]\n  mCurrentFocus=Window{aaa u0 com.test/.Main}\n__LAYERS__\nSurfaceView[com.test/.Main](BLAST)#44\n' ;;
          "shell pm list packages -e") printf 'package:com.google.android.gms\npackage:com.google.android.webview\npackage:com.test\n' ;;
          "shell pm list packages -d") printf 'package:com.google.android.gms\n' ;;
          "shell su 0 sh -c "*disable*) echo "Package com.google.android.gms new state: disabled" ;;
          "shell su 0 sh -c "*enable*) echo "Package com.google.android.gms new state: enabled" ;;
          "shell cat /proc/uptime;"*) printf '1.10 2.00\n1 1000000000 4\n1 1020000000 4\n1 1040000000 4\n1 1060000000 4\n' ;;
          "shell cmd media_session volume --stream 3 --get") echo "volume is $(cat volume) in range [0..15]" ;;
          "shell input keyevent KEYCODE_VOLUME_MUTE"*)
            if [[ "$(cat volume)" == 0 ]]; then echo 5 > volume; else echo 0 > volume; fi
            echo "volume is $(cat volume) in range [0..15]" ;;
          "shell cmd game list-modes com.test") echo "com.test current mode: $(cat mode || echo standard), available game modes: [standard,custom]" ;;
          "shell cmd game list-configs com.test") echo "No interventions found for com.test" ;;
          "shell cmd game mode standard com.test") echo standard > mode ;;
          "shell cmd game set --fps "*) echo custom > mode ;;
          *) exit 2 ;;
        esac
        """#
        try Data(script.utf8).write(to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
        try Data("5\n".utf8).write(to: root.appendingPathComponent("volume"))
        let sdk = Android(root: root)
        let d = Device(name: deviceName, serial: "emulator-5560", ready: true)
        let g = try sdk.guestSample(d)
        XCTAssertEqual(g.app, "com.test")
        XCTAssertEqual(g.memoryMB, 1024)
        XCTAssertEqual(g.totalMemoryMB, 2048)
        XCTAssertEqual(g.usedMemoryMB, 1024)
        XCTAssertEqual(try sdk.applySystemSlimming(true, to: d), 1)
        XCTAssertEqual(try sdk.applySystemSlimming(false, to: d), 1)
        XCTAssertEqual(g.volume, 5)
        XCTAssertEqual(g.frames?.fps, 50)
        XCTAssertFalse(g.storageWarning)
        let note = try sdk.adjustBackground(d, guest: g, mute: true, fps: 15)
        XCTAssertTrue(note.contains("15 FPS"))
        XCTAssertTrue(sdk.hasOverrides(d))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("volume")), "0\n")
        _ = try sdk.adjustBackground(d)
        XCTAssertFalse(sdk.hasOverrides(d))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("volume")), "5\n")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("mode")), "standard\n")
    }
}
