import XCTest
@testable import Engine

final class LaunchHealthTests: XCTestCase {
    func testTimeoutOnceAndLateBoot() {
        var watch = LaunchHealth(now: 10)
        XCTAssertNil(watch.observe(.booting, now: 129))
        XCTAssertEqual(watch.observe(.booting, now: 130), .timeout(.booting, seconds: 120))
        XCTAssertNil(watch.observe(.offline, now: 140))
        XCTAssertEqual(watch.observe(.ready, now: 150), .recovered)
        XCTAssertNil(watch.observe(.ready, now: 300))
        XCTAssertTrue(watch.reachedReady)
    }

    func testTransientDisconnectAndRepeatedOutages() {
        var watch = LaunchHealth(now: 0)
        XCTAssertNil(watch.observe(.ready, now: 7))
        XCTAssertNil(watch.observe(.offline, now: 30))
        XCTAssertNil(watch.observe(.ready, now: 59))
        for t in [100.0, 500.0] {
            XCTAssertNil(watch.observe(.offline, now: t))
            XCTAssertEqual(watch.observe(.scanFailed, now: t+30), .disconnected(.scanFailed, seconds: 30))
            XCTAssertNil(watch.observe(.offline, now: t+50))
            XCTAssertEqual(watch.observe(.ready, now: t+60), .recovered)
        }
    }

    func testIntentionalStopOrRestart() {
        var old = LaunchHealth(now: 0)
        XCTAssertNil(old.exit(status: 15, signal: true, requested: true, now: 2))
        XCTAssertNil(old.observe(.offline, now: 300))
        var replacement = LaunchHealth(now: 200)
        XCTAssertNil(replacement.observe(.booting, now: 300))
    }

    func testExitAfterReadyAndCleanWindowClose() {
        var watch = LaunchHealth(now: 0)
        XCTAssertNil(watch.observe(.ready, now: 1))
        var clean = watch
        XCTAssertNil(clean.exit(status: 0, signal: false, requested: false, now: 2))
        XCTAssertEqual(watch.exit(status: 9, signal: true, requested: false, now: 3),
                       .exited(status: 9, signal: true, duringBoot: false, seconds: 3))
        XCTAssertNil(watch.exit(status: 9, signal: true, requested: false, now: 4))
    }

    func testInstancesDoNotShareState() {
        var a = LaunchHealth(now: 0)
        var b = LaunchHealth(now: 0)
        XCTAssertNil(a.observe(.ready, now: 1))
        XCTAssertEqual(b.observe(.conflict, now: 121), .timeout(.conflict, seconds: 121))
        XCTAssertEqual(b.exit(status: 0, signal: false, requested: false, now: 125),
                       .exited(status: 0, signal: false, duringBoot: true, seconds: 125))
        XCTAssertNil(a.observe(.ready, now: 130))
    }
}
