import XCTest
@testable import Engine

final class WakeTests: XCTestCase {
    func testWakeRestartsGracePeriodWithoutResettingAttemptBudget() {
        var policy = ADBRecovery()
        _ = policy.shouldRetry(.ready, now: 0)
        _ = policy.shouldRetry(.offline, now: 1)
        XCTAssertTrue(policy.shouldRetry(.offline, now: 11))
        policy.pauseForSleep()
        XCTAssertFalse(policy.shouldRetry(.offline, now: 500))
        XCTAssertFalse(policy.shouldRetry(.offline, now: 509))
        XCTAssertTrue(policy.shouldRetry(.offline, now: 510))
        XCTAssertEqual(policy.attempts, 2)
        XCTAssertTrue(policy.shouldRetry(.offline, now: 550))
        policy.pauseForSleep()
        XCTAssertFalse(policy.shouldRetry(.offline, now: 999))
        XCTAssertFalse(policy.shouldRetry(.offline, now: 1200))
    }

    func testWakeDoesNotArmUnverifiedOrConflictingInstance() {
        var recovery = ADBRecovery()
        for state in [LaunchHealth.Connection.booting, .conflict] {
            _ = recovery.shouldRetry(state, now: 0)
            recovery.pauseForSleep()
            XCTAssertFalse(recovery.shouldRetry(.offline, now: 1))
            XCTAssertFalse(recovery.shouldRetry(.offline, now: 60))
        }
        XCTAssertEqual(recovery.attempts, 0)
    }

    func testWakeDoesNotCombineSeparateDisconnects() {
        var health = LaunchHealth(now: 0)
        _ = health.observe(.ready, now: 1)
        _ = health.observe(.offline, now: 5)
        health.pauseForSleep()
        XCTAssertNil(health.observe(.offline, now: 40))
        XCTAssertNil(health.observe(.offline, now: 69))
        XCTAssertEqual(health.observe(.offline, now: 70), .disconnected(.offline, seconds: 30))
        health.pauseForSleep()
        XCTAssertEqual(health.observe(.ready, now: 81), .recovered)
    }
}
