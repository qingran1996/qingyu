import XCTest
@testable import Engine

final class WindowEnergyTests: XCTestCase {
    func testCombinedCoverAndVisibleStrip() {
        let rect = CGRect(x: -500,y: 100,width: 800,height: 600)
        let left = CGRect(x: -600,y: 0,width: 600,height: 750)
        let right = CGRect(x: 0,y: 100,width: 300,height: 600)
        XCTAssertTrue(PlayerVisibility.covered(rect, by: [left,right]))
        XCTAssertFalse(PlayerVisibility.covered(rect, by: [left,left,right.offsetBy(dx: 1,dy: 0)]))
        XCTAssertFalse(PlayerVisibility.covered(rect, by: []))
        XCTAssertTrue(PlayerVisibility.covered(rect, by: [rect]))
    }

    func testTransitionsAndFocus() {
        var t = EnergyTracker()
        XCTAssertEqual(t.update(.visible, now: 0).target, 0)
        XCTAssertEqual(t.update(.visible, now: 1).target, 0)
        XCTAssertEqual(t.update(.visible, now: 5).target, 15)
        XCTAssertEqual(t.update(.covered, now: 10).target, 15)
        XCTAssertEqual(t.update(.visible, now: 15).target, 15)
        XCTAssertEqual(t.update(.covered, now: 20).target, 15)
        XCTAssertEqual(t.update(.covered, now: 25).target, 10)
        XCTAssertEqual(t.update(.minimized, now: 30).target, 10)
        XCTAssertEqual(t.update(.minimized, now: 35).target, 5)
        XCTAssertEqual(t.update(.visible, now: 36).target, 15)
        XCTAssertEqual(t.update(.unknown, now: 37).target, 0)
        XCTAssertEqual(t.update(.hidden, now: 40).target, 0)
        XCTAssertEqual(t.update(.hidden, now: 45).target, 5)
        XCTAssertEqual(t.update(.foreground, now: 46).target, 0)
        XCTAssertFalse(Profile().tracksWindow)
        var p = Profile()
        p.dynamicFPS = true
        XCTAssertTrue(p.tracksWindow)
        XCTAssertTrue(EnergyTracker.measurement(target: 5, fps: nil).contains("未验证"))
    }

    func testAndroid15HeadersAndExplicitInterventions() {
        let modes = "com.test current mode: standard, available game modes: [standard,custom]"
        let empty = "com.test interventions: \n No intervention found for package com.test"
        XCTAssertTrue(Android.canLimit(modes, configs: empty, package: "com.test"))
        XCTAssertFalse(Android.canLimit(modes, configs: empty, package: "com.other"))
        XCTAssertFalse(Android.canLimit(modes, configs: empty + "\ncustom: fps=20", package: "com.test"))
        XCTAssertFalse(Android.canLimit("current mode: unsupported, available game modes: []", configs: empty, package: "com.test"))
    }

    func testCancelledWriteNeverTouchesADB() async throws {
        let sdk = Android(root: URL(fileURLWithPath: "/nonexistent"))
        let device = Device(name: "Cancelled", serial: "emulator-5554", ready: true)
        let job = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try sdk.adjustBackground(device, mute: true, fps: 15)
        }
        do { _ = try await job.value; XCTFail("Cancelled write proceeded") }
        catch is CancellationError { XCTAssertFalse(sdk.hasOverrides(device)) }
    }

    func testDynamicRequestsMeasurementsAndRestore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let adb = root.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: adb.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "Energy_" + UUID().uuidString
        let device = Device(name: name, serial: "emulator-5554", ready: true)
        let script = #"""
        #!/bin/bash
        cd "$ANDROID_HOME"
        shift 2
        echo "$*" >> log
        case "$*" in
          "emu avd name"|"shell getprop ro.boot.qemu.avd_name") echo "\#(name)" ;;
          "shell cmd game list-modes com.example.unsupported") echo "com.example.unsupported current mode: unsupported, available game modes: []" ;;
          "shell cmd game list-modes "*) echo "current mode: $(cat mode 2>/dev/null || echo standard), available game modes: [standard,custom]" ;;
          "shell cmd game list-configs "*) echo "No interventions found for com.example" ;;
          "shell cmd game mode standard "*) echo standard > mode ;;
          "shell cmd game set --fps 0 "*) echo ok ;;
          "shell cmd game set --fps "*) echo custom > mode; if [[ -f reject ]]; then echo "Error: unsupported FPS"; fi ;;
          *) exit 1 ;;
        esac
        """#
        try Data(script.utf8).write(to: adb)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let sdk = Android(root: root)
        defer { _ = try? sdk.adjustBackground(device) }
        func request(_ fps: Int, _ package: String = "com.example") throws -> String {
            let frame = FrameSample(last: 1, fps: 15, ms: 66, p95: 70)
            let g = GuestSample(storage: 32, free: 20, memoryMB: 400, totalMemoryMB: 2048,
                                frames: frame, app: package, volume: nil)
            return try sdk.adjustBackground(device, guest: g, fps: fps)
        }
        func log() throws -> String { try String(contentsOf: root.appendingPathComponent("log")) }
        XCTAssertTrue(try request(15).contains("等待后续"))
        XCTAssertTrue(try request(15).contains("实测 15.0 FPS"))
        XCTAssertTrue(try request(10).contains("10 FPS"))
        XCTAssertTrue(try request(10).contains("仍高于目标"))
        XCTAssertTrue(try request(5).contains("5 FPS"))
        XCTAssertTrue(try request(5,"com.example.unsupported").contains("跳过限帧"))
        XCTAssertFalse(sdk.hasOverrides(device))
        let before = try log()
        XCTAssertTrue(try request(5,"com.example.unsupported").contains("不支持"))
        XCTAssertEqual(try log(), before)
        XCTAssertFalse(before.contains("set --fps 5 com.example.unsupported"))
        try Data().write(to: root.appendingPathComponent("reject"))
        XCTAssertTrue(try request(10).contains("拒绝"))
        XCTAssertTrue(sdk.hasOverrides(device))
        _ = try sdk.adjustBackground(device)
        XCTAssertFalse(sdk.hasOverrides(device))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("mode")), "standard\n")
    }
}
