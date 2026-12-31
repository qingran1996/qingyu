import XCTest
@testable import Engine

final class BenchmarkTests: XCTestCase {
    func testLocalADBPort() {
        XCTAssertEqual(Benchmark.localPort("127.0.0.1:16384"), 16384)
        XCTAssertNil(Benchmark.localPort("emulator-5554"))
        XCTAssertNil(Benchmark.localPort("other:16384"))
        XCTAssertNil(Benchmark.localPort("localhost:0"))
    }

    func testFirstPeakAndCooldown() {
        XCTAssertFalse(SamplingPolicy.spike(cpu: nil, elapsed: .infinity))
        XCTAssertFalse(SamplingPolicy.spike(cpu: 200, elapsed: 60))
        XCTAssertTrue(SamplingPolicy.spike(cpu: 201, elapsed: .infinity))
        XCTAssertFalse(SamplingPolicy.spike(cpu: 250, elapsed: 59))
        XCTAssertTrue(SamplingPolicy.spike(cpu: 250, elapsed: 60))
    }

    func testLocalCapturePreservesEventWhenStackAccessFails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = try XCTUnwrap(Android.hostSample(pid: getpid()))
        let dir = try Diagnostics.capture(host, previous: nil, cpu: 220, device: "test",
                                          destination: root)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains("stacks.txt") || files.contains("sample-error.txt"))
        let data = try Data(contentsOf: dir.appendingPathComponent("event.json"))
        let event = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        try Diagnostics.saveGuest(nil, in: dir)
        let guest = try Data(contentsOf: dir.appendingPathComponent("guest.json"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: guest) as? [String:Bool], ["available":false])
        XCTAssertEqual(event["cpu"] as? Double, 220)
        let details = try XCTUnwrap(event["details"] as? [String:Any])
        XCTAssertFalse(try XCTUnwrap(details["threads"] as? [Any]).isEmpty)
        XCTAssertNotNil(details["faults"])
    }

    private func fixture(fps: Int64 = 20, state: String = "前台") -> BenchRun {
        let context = Conditions(app: "test.app", version: "1", resolution: "1280x720",
                                 scene: "城内", state: state, instances: 1, seconds: 5)
        var run = BenchRun(process: "test", pid: 1, date: "", conditions: context)
        let host = HostDetails(getpid())
        for i in [0,1,3,5] {
            let end = Int64(i+4)*fps
            let times = fps == 0 ? [] : ((end-3*fps)...end).map { $0*1_000_000_000/fps }
            run.points.append(BenchPoint(elapsed: Double(i), cpu: i == 1 ? 100 : 50, footprintGiB: 1,
                                         host: host, app: "test.app", timestamps: times))
        }
        return run
    }

    func testOverlappingWindowsAndWeightedCPU() throws {
        let record = fixture()
        let frames = try XCTUnwrap(record.frames)
        XCTAssertEqual(frames.coverage, 1, accuracy: 0.001)
        XCTAssertEqual(frames.fps, 20)
        XCTAssertEqual(frames.p95, 50)
        XCTAssertEqual(record.cpu, 60)
        XCTAssertTrue(try record.comparison(with: fixture()).contains("+0.0"))
    }

    func testOfflineReportUsesIntervalsAndProcessTime() throws {
        var points = [BenchPoint]()
        for i in 0...20 {
            let threads = (1...5).map { id in
                ["id":id, "name":"worker", "nanoseconds":i*100_000_000, "cpu":0] as [String:Any]
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "threads":threads, "faults":100+i, "pageins":1, "switches":100-i
            ])
            let host = try JSONDecoder().decode(HostDetails.self, from: data)
            points.append(BenchPoint(elapsed: Double(i), cpu: i == 20 ? 69 : 49, footprintGiB: 1,
                                     host: host, app: nil, timestamps: []))
        }
        let run = BenchRun(process: "test", pid: 1, date: "", conditions: nil, points: points)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(run).write(to: url)
        let text = try Benchmark.report([url])
        XCTAssertTrue(text.contains("区间 CPU P95 49.00%"))
        XCTAssertTrue(text.contains("最忙四个线程占进程 CPU 80.00%"))
        XCTAssertTrue(text.contains("缺页 20，页入 0，上下文切换 —"))
    }

    func testRejectUnmatchedRuns() {
        let record = fixture()
        XCTAssertThrowsError(try record.comparison(with: fixture(state: "遮挡")))
        XCTAssertThrowsError(try record.comparison(with: fixture(fps: 30)))
        XCTAssertThrowsError(try record.comparison(with: fixture(fps: 0)))
        var sparse = fixture()
        sparse.points.removeSubrange(1...2)
        XCTAssertThrowsError(try record.comparison(with: sparse))
        var hostOnly = fixture()
        hostOnly = BenchRun(process: "test", pid: 1, date: "", conditions: nil, points: hostOnly.points)
        XCTAssertThrowsError(try hostOnly.comparison(with: hostOnly))
    }
}
