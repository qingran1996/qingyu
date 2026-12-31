import XCTest
@testable import Engine

final class MemoryExperimentTests: XCTestCase {
    func testPressureAndRSS() throws {
        XCTAssertNil(HostPressure.level([]))
        XCTAssertNil(HostPressure.level(.normal)?.advice)
        XCTAssertNotNil(HostPressure.level(.warning)?.advice)
        XCTAssertEqual(HostPressure.level([.normal,.warning,.critical]), .critical)
        let sample = try XCTUnwrap(Android.hostSample(pid: getpid()))
        XCTAssertGreaterThan(try XCTUnwrap(sample.residentGiB), 0)
    }

    func testPeriodIsSeparateFromFrames() throws {
        let rows = """
        10.10 1.00
        16666667
        0 9900000000 1
        0 9950000000 1
        0 10000000000 1
        0 10050000000 1
        """
        let sample = try XCTUnwrap(FrameSample.parse(rows, now: 10.1))
        XCTAssertEqual(sample.fps, 20, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(sample.displayHz), 60, accuracy: 0.01)
        XCTAssertNil(FrameSample.parse(rows.replacingOccurrences(of: "16666667", with: ""), now: 10.1)?.displayHz)
    }

    private func fixture(_ minute: Int, memory: Int = 2048, hz: Int = 60, cores: Int = 4,
                         fps: Int = 20, total: Int? = nil) -> BenchRun {
        let controls = CoreTrial.Controls(device: "Lab", gpu: "host", features: "Vulkan", driver: "angle",
                                         memoryMB: memory, dpi: 240, refresh: hz)
        let context = Conditions(app: "com.test", version: "1", resolution: "1600x900", scene: "Lab",
                                 state: "前台", instances: 1, seconds: 60)
        var run = BenchRun(process: "qemu-system-aarch64", pid: 1, date: "2026-12-31T00:0\(minute):00Z",
                           conditions: context, trial: CoreTrial(cores: cores, controls: controls))
        let host = HostDetails(getpid())
        for t in 0...60 {
            let end = (t+4)*fps
            let times = ((end-2*fps)...end).map { Int64($0)*1_000_000_000/Int64(fps) }
            run.points.append(BenchPoint(elapsed: Double(t), cpu: 50, footprintGiB: 5, host: host,
                app: context.app, timestamps: times, residentGiB: 2.5, displayHz: Double(hz),
                pressure: t == 42 ? .warning : .normal, availableMiB: 420-t, totalMiB: total ?? memory-100))
        }
        return run
    }

    func testMemoryControlsAndMissingData() throws {
        let a = fixture(0), b = fixture(2, memory: 1792), c = fixture(4, memory: 1536)
        let report = try TrialExperiment.memory.report([a,b,c])
        XCTAssertTrue(report.contains("1436 | 360 | 5.00 | 2.50 | 偏高"))
        XCTAssertThrowsError(try TrialExperiment.memory.report([a,c,b]))
        XCTAssertThrowsError(try TrialExperiment.memory.report([a,b,fixture(4,memory:1536,total:1692)]))
        XCTAssertThrowsError(try TrialExperiment.memory.report([a,b,fixture(4,memory:1536,cores:2)]))
        var peak = c
        peak.points[0].residentGiB = 4.25
        XCTAssertTrue(peak.report.contains("峰值 4.25 GiB"))
        XCTAssertTrue(try TrialExperiment.memory.report([a,b,peak]).contains("4.25 | 偏高"))
        peak.points[0].displayHz = 30
        XCTAssertThrowsError(try TrialExperiment.memory.report([a,b,peak]))
        var missing = c
        for i in missing.points.indices { missing.points[i].availableMiB = nil }
        XCTAssertThrowsError(try TrialExperiment.memory.report([a,b,missing]))
        XCTAssertTrue(missing.report.contains("最低 — MiB"))
    }

    func testRefreshRequiresObservedRate() throws {
        let a = fixture(0), c = fixture(4)
        var b = fixture(2,hz:30,fps:15)
        XCTAssertTrue(try TrialExperiment.refresh.report([a,b,c]).contains("不按等帧率比较"))
        XCTAssertThrowsError(try TrialExperiment.refresh.report([a,b,a]))
        XCTAssertThrowsError(try TrialExperiment.refresh.report([a,b,fixture(4,memory:1792)]))
        var changed = c
        for i in changed.points.indices { changed.points[i].totalMiB = 1500 }
        XCTAssertThrowsError(try TrialExperiment.refresh.report([a,b,changed]))
        for i in b.points.indices { b.points[i].displayHz = 60 }
        XCTAssertThrowsError(try TrialExperiment.refresh.report([a,b,c]))
        for i in b.points.indices { b.points[i].displayHz = nil }
        XCTAssertThrowsError(try TrialExperiment.refresh.report([a,b,c]))
    }
}
