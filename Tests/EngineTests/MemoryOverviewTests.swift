import XCTest
@testable import Engine

final class MemoryOverviewTests: XCTestCase {
    private func host(_ pid: Int32, _ memory: Double) -> HostSample {
        HostSample(pid: pid, start: 1, seconds: 1, cpuTime: 0, memory: memory, gpu: nil, residentGiB: 8)
    }

    private func guest(_ free: Int?) -> GuestSample {
        GuestSample(storage: 32, free: 20, memoryMB: free ?? 0, totalMemoryMB: 1792,
                    frames: nil, app: nil, volume: nil, availableMiB: free)
    }

    func testMemoryPresetKeepsFourCoresAndDoesNotChangeDefaults() throws {
        let preset = try XCTUnwrap(Profile.presets.first { $0.0 == "省内存" })
        var p = Profile()
        XCTAssertEqual(p.memory, 2048)
        p.cores = preset.1
        p.memory = preset.2
        XCTAssertEqual(p.cores, 4)
        XCTAssertEqual(p.refresh, 60)
        XCTAssertEqual(p.memory, 1792)
        p.slim = false
        XCTAssertEqual(Array(try p.arguments().suffix(3)), ["-qemu", "-m", "1792"])
        XCTAssertEqual(Profile.lightweight.cores, 2)
    }

    func testFootprintsExcludeRSSAndGuestRAM() {
        let overview = MemoryOverview([(host(1, 4.5), guest(550)), (host(2, 4.25), guest(210))])
        XCTAssertEqual(overview.footprintGiB, 8.75)
        XCTAssertEqual(overview.lowestAvailableMiB, 210)
        XCTAssertEqual(overview.sampledGuests, 2)
        XCTAssertEqual(overview.count, 2)
    }

    func testPartialOrDuplicateProcessSamplesDoNotProduceTotals() {
        let a = host(1, 4.5)
        XCTAssertNil(MemoryOverview([]).footprintGiB)
        XCTAssertNil(MemoryOverview([(a, nil), (a, nil)]).footprintGiB)
        XCTAssertNil(MemoryOverview([(a, nil), (host(2, .nan), nil)]).footprintGiB)
        let partial = MemoryOverview([(a, guest(nil)), (nil, guest(0)), (host(3, 4), guest(2000))])
        XCTAssertNil(partial.footprintGiB)
        XCTAssertEqual(partial.lowestAvailableMiB, 0)
        XCTAssertEqual(partial.sampledGuests, 1)
        XCTAssertNil(MemoryOverview([(a, guest(nil))]).lowestAvailableMiB)
    }

    func testCurrentProcessFootprintIsSeparateFromSyntheticReadings() throws {
        XCTAssertGreaterThan(try XCTUnwrap(SystemReading(previous: nil).processMiB), 0)
        XCTAssertNil(SystemReading(cpu: 10, gpu: 10).processMiB)
    }
}
