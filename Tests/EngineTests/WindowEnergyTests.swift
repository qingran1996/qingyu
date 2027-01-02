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

    func testOnlyNeutralAndroid15ConfigCanBeReused() {
        let modes = "com.test current mode: standard, available game modes: [standard,custom]"
        let neutral = "com.test interventions: \n[Name:com.test Modes: {4=[Game Mode:4,Scaling:-1.0,Use Angle:false,Fps:0,Loading Boost Duration:-1]}]"
        XCTAssertTrue(Android.canLimit(modes, configs: neutral, package: "com.test"))
        for (field, changed) in [("Fps:0","Fps:30"), ("Scaling:-1.0","Scaling:0.7"),
                                 ("false","true"), ("Duration:-1","Duration:50"),
                                 ("Name:com.test","Name:com.other"), ("4=[","2=[")] {
            XCTAssertFalse(Android.canLimit(modes, configs: neutral.replacingOccurrences(of: field, with: changed), package: "com.test"))
        }
        XCTAssertFalse(Android.canLimit(modes, configs: neutral + "\nextra", package: "com.test"))
        XCTAssertFalse(Android.canLimit("current mode: custom,", configs: neutral, package: "com.test"))
    }

    func testDynamicFallbackNeedsDistinctSettledFramesAndResets() {
        var tracker = EnergyTracker()
        func rate(_ time: Double, _ fps: Double?, _ tick: Int64, _ app: String = "com.test") -> Int {
            let frame = fps.map { FrameSample(last: tick, fps: $0, ms: 50, p95: 51) }
            let guest = GuestSample(storage: 32, free: 20, memoryMB: 400, totalMemoryMB: 2048,
                                    frames: frame, app: app, volume: nil)
            return tracker.dynamicRate(guest: guest, now: time)
        }
        _ = tracker.update(.covered, now: 0)
        _ = tracker.update(.covered, now: 4)
        XCTAssertEqual(rate(4, 60, 1), 10)
        XCTAssertEqual(rate(6, 60, 2), 10)
        XCTAssertEqual(rate(8, 20, 3), 10)
        XCTAssertEqual(rate(9, 20, 3), 10)
        XCTAssertEqual(rate(10, nil, 4), 10)
        XCTAssertEqual(rate(11, 20, 5), 10)
        XCTAssertEqual(rate(12, 16, 6), 10)
        XCTAssertEqual(rate(13, 20, 7), 10)
        XCTAssertEqual(rate(14, 20, 8), 15)
        XCTAssertEqual(rate(15, 15, 9), 15)
        XCTAssertEqual(rate(16, 20, 10, "com.other"), 10)
        _ = tracker.update(.minimized, now: 17)
        _ = tracker.update(.minimized, now: 21)
        XCTAssertEqual(rate(21, 20, 11), 5)
        XCTAssertEqual(rate(25, 20, 12), 5)
        XCTAssertEqual(rate(29, 20, 13), 15)
        _ = tracker.update(.foreground, now: 30)
        XCTAssertEqual(rate(30, 15, 14), 0)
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
          "shell cmd game list-configs "*) if [[ -f rate ]]; then
            echo "com.example interventions:"
            echo "[Name:com.example Modes: {4=[Game Mode:4,Scaling:-1.0,Use Angle:false,Fps:$(cat rate),Loading Boost Duration:-1]}]"
          else echo "No interventions found for com.example"; fi ;;
          "shell cmd game mode standard "*) echo standard > mode ;;
          "shell cmd game set --fps 0 "*) echo 0 > rate ;;
          "shell cmd game set --fps "*) echo "$*" | cut -d" " -f6 > rate; echo custom > mode; if [[ -f reject ]]; then echo "Error: unsupported FPS"; fi ;;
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
        let applied = try log()
        XCTAssertTrue(try request(15).contains("实测 15.0 FPS"))
        XCTAssertEqual(try log(), applied, "稳定限帧不应触发额外 ADB 查询")
        XCTAssertTrue(try request(10).contains("10 FPS"))
        XCTAssertTrue(try log().dropFirst(applied.count).hasPrefix("emu avd name\nshell getprop ro.boot.qemu.avd_name\n"))
        XCTAssertTrue(try request(10).contains("仍高于目标"))
        XCTAssertTrue(try request(5).contains("5 FPS"))
        XCTAssertFalse(try log().contains("set --fps 0"), "同一游戏切档时不应先解除限帧")
        _ = try sdk.adjustBackground(device)
        XCTAssertTrue(try request(15).contains("已请求后台"))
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
        _ = try FileManager.default.removeItem(at: root.appendingPathComponent("reject"))
        XCTAssertTrue(try request(15).contains("已请求后台"))
        let rate = root.appendingPathComponent("rate")
        try Data("30".utf8).write(to: rate)
        XCTAssertTrue(try request(5).contains("保留现有设置"))
        XCTAssertFalse(sdk.hasOverrides(device))
        XCTAssertEqual(try String(contentsOf: rate), "30")
    }
}
