import XCTest
@testable import Engine

final class PolicyIsolationTests: XCTestCase {
    func testOtherDeviceRestoresWhileFirstIsWaitingForADB() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let adb = root.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: adb.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = Device(name: UUID().uuidString, serial: "emulator-5580", ready: true)
        let b = Device(name: UUID().uuidString, serial: "emulator-5582", ready: true)
        let script = #"""
        #!/bin/bash
        cd "$ANDROID_HOME"
        port=$2
        shift 2
        case "$*" in
            "emu avd name"|"shell getprop ro.boot.qemu.avd_name")
                if [[ "$port" == emulator-5580 ]]; then echo "\#(a.name)"; else echo "\#(b.name)"; fi ;;
            "shell cmd game list-modes com.test")
                echo "current mode: $(cat "$port" 2>/dev/null || echo standard), available game modes: [standard,custom]" ;;
            "shell cmd game list-configs com.test") echo "No interventions found for com.test" ;;
            "shell cmd game set --fps 15 com.test")
                if [[ "$port" == emulator-5580 ]]; then
                    touch waiting
                    for i in {1..150}; do [[ -e release ]] && break; sleep 0.02; done
                    [[ -e release ]] || exit 2
                fi
                echo custom > "$port" ;;
            "shell cmd game set --fps 0 com.test") echo ok ;;
            "shell cmd game mode standard com.test") echo standard > "$port" ;;
            *) exit 1 ;;
        esac
        """#
        try Data(script.utf8).write(to: adb)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let sdk = Android(root: root)
        let guest = GuestSample(storage: 32, free: 24, memoryMB: 512, totalMemoryMB: 2048,
                                frames: nil, app: "com.test", volume: nil)
        defer { for device in [a,b] { _ = try? sdk.adjustBackground(device) } }
        _ = try sdk.adjustBackground(b, guest: guest, fps: 15)
        XCTAssertTrue(sdk.hasOverrides(b))
        let jobs = DispatchGroup()
        let restored = DispatchSemaphore(value: 0)
        let sameDevice = DispatchSemaphore(value: 0)
        DispatchQueue.global().async(group: jobs) {
            do { _ = try sdk.adjustBackground(a, guest: guest, fps: 15) }
            catch { XCTFail(error.localizedDescription) }
        }
        let waiting = root.appendingPathComponent("waiting").path
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: waiting) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: waiting))
        DispatchQueue.global().async(group: jobs) {
            do { _ = try sdk.adjustBackground(b) }
            catch { XCTFail(error.localizedDescription) }
            restored.signal()
        }
        DispatchQueue.global().async(group: jobs) {
            do { _ = try sdk.adjustBackground(a) }
            catch { XCTFail(error.localizedDescription) }
            sameDevice.signal()
        }
        XCTAssertEqual(restored.wait(timeout: .now() + 1.5), .success)
        XCTAssertFalse(sdk.hasOverrides(b))
        XCTAssertEqual(sameDevice.wait(timeout: .now() + 0.1), .timedOut)
        XCTAssertTrue(sdk.hasOverrides(a))
        try Data().write(to: root.appendingPathComponent("release"))
        jobs.wait()
        XCTAssertFalse(sdk.hasOverrides(a))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("emulator-5580")), "standard\n")
        XCTAssertFalse(sdk.hasOverrides(b))
    }
}
