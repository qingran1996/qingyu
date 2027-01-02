import XCTest
@testable import Engine

final class LayerReuseTests: XCTestCase {
    func testStableLayerCostAndRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = root.appendingPathComponent("platform-tools/adb")
        let log = root.appendingPathComponent("calls")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = #"""
        #!/bin/bash
        cd "$ANDROID_HOME"
        read app layer tick < state
        echo call >> calls
        if [[ "$*" == *"df -k"* ]]; then
          printf '/dev/test 2097152 0 2097152 0%% /data\nmCurrentFocus=Window{x %s/.Game}\n__LAYERS__\n' "$app"
        fi
        if [[ "$*" == *"--list"* ]]; then
          echo list >> calls
          echo "SurfaceView[$app/.Game](BLAST)#$layer"
        else
          echo "$tick.08 0"
          if [[ "$*" == *"#$layer'"* ]]; then
            for ms in 000 020 040 060; do echo "1 ${tick}${ms}000000 3"; done
          fi
        fi
        """#
        try Data(script.utf8).write(to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
        let sdk = Android(root: root)
        func sample(_ tick: Int, _ previous: GuestSample?, app: String = "com.test", layer: Int = 1) throws -> GuestSample {
            try Data("\(app) \(layer) \(tick)\n".utf8).write(to: root.appendingPathComponent("state"))
            return try sdk.guestSample(target: ["-s","emulator-5554"], readVolume: false, previous: previous)
        }
        for reuse in [false,true] {
            try Data().write(to: log)
            var previous: GuestSample?
            for tick in 1...20 {
                let g = try sample(tick, reuse ? previous : nil)
                XCTAssertEqual(g.frames?.fps, 50)
                XCTAssertEqual(g.frames?.p95, 20)
                previous = g.historySample
                XCTAssertEqual(g.frames?.timestamps.count, 4)
                XCTAssertEqual(previous?.frames?.timestamps, [])
                XCTAssertEqual(previous?.frames?.last, g.frames?.last)
                XCTAssertEqual(previous?.frames?.p95, g.frames?.p95)
            }
            let calls = try String(contentsOf: log).split(separator: "\n")
            XCTAssertEqual(calls.filter { $0 == "call" }.count, reuse ? 22 : 40)
            XCTAssertEqual(calls.filter { $0 == "list" }.count, reuse ? 2 : 20)
        }
        let first = try sample(21, nil)
        XCTAssertNil(try sample(21, first).frames)
        let rebuilt = try sample(22, first, layer: 2)
        XCTAssertEqual(rebuilt.frames?.fps, 50)
        let switched = try sample(23, rebuilt, app: "com.other", layer: 3)
        XCTAssertEqual(switched.app, "com.other")
        XCTAssertEqual(switched.frames?.fps, 50)
    }
}

extension LayerReuseTests {
    func testIdleLayerRefreshBudgetAndResume() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let adb = root.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: adb.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = #"""
        #!/bin/bash
        cd "$ANDROID_HOME"
        read app window layer state < scene
        echo call >> calls
        if [[ "$*" == *"df -k"* ]]; then
          printf '/dev/test 2097152 0 2097152 0%% /data\nmCurrentFocus=Window{%s %s/.Game}\n__LAYERS__\n' "$window" "$app"
        fi
        if [[ "$*" == *"--list"* ]]; then
          echo list >> calls
          echo "$app/.Game#$layer"
        else
          echo "30.08 0"; echo 16666666
          if [[ "$*" == *"$app/.Game#$layer'"* ]]; then
            tick=22
            if [[ "$state" == live ]]; then tick=30; fi
            for ms in 000 020 040 060; do echo "1 ${tick}${ms}000000 3"; done
          fi
        fi
        """#
        try Data(script.utf8).write(to: adb)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let sdk = Android(root: root)
        func sample(_ previous: GuestSample?, _ scene: String = "com.test first 7 idle") throws -> GuestSample {
            try Data((scene + "\n").utf8).write(to: root.appendingPathComponent("scene"))
            return try sdk.guestSample(target: ["-s", "emulator-5554"], readVolume: false, previous: previous)
        }
        var last: GuestSample?
        for _ in 0..<6 {
            last = try sample(last)
            XCTAssertNil(last?.frames)
        }
        let calls = try String(contentsOf: root.appendingPathComponent("calls")).split(separator: "\n")
        XCTAssertEqual(calls.filter { $0 == "list" }.count, 2)
        XCTAssertEqual(calls.filter { $0 == "call" }.count, 8)
        let idle = try sample(nil)
        XCTAssertEqual(try sample(idle, "com.test first 7 live").frames?.fps, 50)
        XCTAssertEqual(try sample(idle, "com.test first 8 live").frames?.fps, 50)
        XCTAssertEqual(try sample(idle, "com.other second 9 live").frames?.fps, 50)
        let switched = try sample(idle, "com.test second 7 idle")
        XCTAssertNil(switched.frames)
        XCTAssertEqual(try sample(idle, "com.test second 7 live").frames?.fps, 50)
        let events = try String(contentsOf: root.appendingPathComponent("calls")).split(separator: "\n")
        XCTAssertEqual(Array(events.suffix(8)), ["call", "call", "list", "call", "call", "call", "list", "call"])
    }
}
