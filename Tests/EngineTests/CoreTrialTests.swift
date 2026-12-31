import XCTest
@testable import Engine

final class CoreTrialTests: XCTestCase {
    func testOnlineCoresMustMatchLaunchAndDriver() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = root.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ file: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(file))
        }
        try write("Lab.ini","path=\(root.path)")
        try write("hardware-qemu.ini","hw.gpu.mode = host\nhw.lcd.vsync = 60")
        try write("emu-launch-params.txt","-vsync-rate\n30\n-cores\n4\n-memory\n2560\n-feature\nVulkan\n-qemu\n-m\n2048")
        try write("platform-tools/adb", #"""
        #!/bin/bash
        case "$*" in
          *cpu/online*) cat "$ANDROID_HOME/online"; echo 'Physical density: 240' ;;
          *emu\ avd\ name*|*ro.boot.qemu.avd_name*) echo Lab ;;
          *selection_pkgs*) echo com.test ;;
          *selection_values*) echo angle ;;
          *) exit 1 ;;
        esac
        """#)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
        func read() throws -> CoreTrial {
            try CoreTrial.read(sdk: Android(root: root), device: Device(name: "Lab", serial: "emulator-5554", ready: true),
                               app: "com.test", store: AVDStore(base: root))
        }
        try write("online","0-3\n")
        let trial = try read()
        XCTAssertEqual(trial.cores,4)
        XCTAssertEqual(trial.controls.refresh,30)
        XCTAssertEqual(trial.controls.memoryMB,2048)
        XCTAssertEqual(trial.controls.driver,"angle")
        try write("online","0-1\n")
        XCTAssertThrowsError(try read())
    }

    private func recording(_ minute: Int, _ cores: Int, _ cpu: Double,
                           dpi: Int = 240, fps: Int = 20) -> BenchRun {
        let settings = CoreTrial.Controls(device: "Lab", gpu: "host", features: "Vulkan", driver: "angle",
                                          memoryMB: 2048, dpi: dpi, refresh: 60)
        let conditions = Conditions(app: "com.test", version: "1", resolution: "1600x900", scene: "test",
                                    state: "前台", instances: 1, seconds: 60)
        let host = HostDetails(getpid())
        var run = BenchRun(process: "qemu-system-aarch64", pid: 123, date: "2026-12-31T00:0\(minute):00Z",
                           conditions: conditions, trial: CoreTrial(cores: cores, controls: settings))
        for t in 0...60 {
            let end = (t+3)*fps
            let timestamps = ((end-2*fps)...end).map { Int64($0)*1_000_000_000/Int64(fps) }
            run.points.append(BenchPoint(elapsed: Double(t), cpu: t == 0 ? 0 : cpu, footprintGiB: 4,
                                         host: host, app: "com.test", timestamps: timestamps))
        }
        return run
    }

    func testThreeRunComparisonAndRejections() throws {
        let a = recording(0,4,50), b = recording(2,2,45), c = recording(4,4,52)
        let result = try BenchRun.coreReport([a,b,c])
        XCTAssertTrue(result.contains("CPU 差 -6.00 个百分点"))
        XCTAssertTrue(result.contains("P95 帧时间差 0.00 ms"))
        XCTAssertThrowsError(try BenchRun.coreReport([a,b,a]))
        XCTAssertThrowsError(try BenchRun.coreReport([a,c,b]))
        XCTAssertThrowsError(try BenchRun.coreReport([a,b,recording(4,4,62)]))
        XCTAssertThrowsError(try BenchRun.coreReport([a,recording(2,2,45,dpi: 360),c]))
        XCTAssertThrowsError(try BenchRun.coreReport([a,recording(2,2,45,fps: 15),c]))
        var legacy = a
        legacy.trial = nil
        XCTAssertThrowsError(try BenchRun.coreReport([legacy,b,c]))
        var short = a
        short.points.removeLast()
        XCTAssertThrowsError(try BenchRun.coreReport([short,b,c]))
    }
}
