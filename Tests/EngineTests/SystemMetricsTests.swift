import XCTest
@testable import Engine

final class SystemMetricsTests: XCTestCase {
    func testMachineCPUDeltasAndWraparound() {
        let first = CPUTicks(user: .max-4, system: 10, idle: 10, nice: 0)
        let second = CPUTicks(user: 5, system: 20, idle: 85, nice: 5)
        XCTAssertNil(first.percent(since: nil))
        XCTAssertNil(first.percent(since: first))
        XCTAssertEqual(second.percent(since: first), 25)
    }

    func testCapacityUsesHighestCostAndReservesHeadroom() {
        func estimate(_ samples: [Double?], gpu: [Double?] = [], pressure: HostPressure? = .normal,
                      swap: Double? = 0) -> Headroom {
            Headroom.estimate(host: [30,40,50], instances: [[40,45,50],samples], cores: 10,
                              pressure: pressure, swapChange: swap, gpu: gpu)
        }
        XCTAssertEqual(estimate([100,90,110]), .cpuOnly(4))
        XCTAssertEqual(estimate([100,90]), .insufficient)
        XCTAssertEqual(estimate([100,90,110,nil]), .insufficient)
        XCTAssertEqual(estimate([100,90,110], pressure: .warning), .hold)
        XCTAssertEqual(estimate([100,90,110], swap: 256), .hold)
        XCTAssertEqual(estimate([100,90,110], gpu: [75,80,85]), .gpuBusy)
        XCTAssertEqual(estimate([100,90,110], gpu: [10,20,100]), .cpuOnly(4))
    }

    func testSessionOverridesDoNotModifySavedHardwareOrMute() {
        var saved = Profile.lightweight
        saved.muteInBackground = true
        saved.backgroundFPS = 30
        XCTAssertEqual(SessionMode.saved.applying(to: saved), saved)
        XCTAssertNil(SessionMode.saved.applying(to: nil))
        let dynamic = SessionMode.dynamic.applying(to: saved)
        XCTAssertEqual(dynamic?.dynamicFPS, true)
        XCTAssertEqual(dynamic?.backgroundFPS, 0)
        XCTAssertEqual(dynamic?.muteInBackground, true)
        XCTAssertEqual(dynamic?.memory, saved.memory)
        XCTAssertEqual(dynamic?.cores, saved.cores)
        XCTAssertEqual(SessionMode.full.applying(to: saved)?.backgroundFPS, 0)
        XCTAssertEqual(SessionMode.fifteen.applying(to: nil)?.backgroundFPS, 15)
        XCTAssertEqual(saved.backgroundFPS, 30)
    }
}
