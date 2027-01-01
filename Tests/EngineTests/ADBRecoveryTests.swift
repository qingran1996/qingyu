import XCTest
@testable import Engine

final class ADBRecoveryTests: XCTestCase {
    private let endpoint = EmulatorEndpoint(name: "Island_2", pid: 71,
        arguments: ["-avd", "Island_2", "-port", "5562", "-cores", "4"])!
    private let header = "List of devices attached\nemulator-5560 device transport_id:17\n"

    func testWaitsForReadyThenBacksOffAndStops() {
        var policy = ADBRecovery()
        XCTAssertFalse(policy.shouldRetry(.offline, now: 0))
        XCTAssertFalse(policy.shouldRetry(.offline, now: 500))
        XCTAssertFalse(policy.shouldRetry(.ready, now: 501))
        let times: [Double] = [502, 511, 512, 513, 531, 532, 571, 572, 600, 1000]
        XCTAssertEqual(times.filter { policy.shouldRetry(.offline, now: $0) }, [512, 532, 572])
        XCTAssertEqual(policy.attempts, 3)
        XCTAssertFalse(policy.shouldRetry(.ready, now: 1001))
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertFalse(policy.shouldRetry(.offline, now: 1010))
        XCTAssertTrue(policy.shouldRetry(.offline, now: 1020))
    }

    func testConflictDisarmsUntilVerifiedReadyAndInstancesAreIndependent() {
        var a = ADBRecovery()
        _ = a.shouldRetry(.ready, now: 0)
        _ = a.shouldRetry(.offline, now: 1)
        var b = a
        XCTAssertFalse(a.shouldRetry(.conflict, now: 11))
        XCTAssertFalse(a.shouldRetry(.offline, now: 100))
        XCTAssertFalse(a.shouldRetry(.offline, now: 200))
        XCTAssertTrue(b.shouldRetry(.offline, now: 11))
        XCTAssertEqual(a.attempts, 0)
        XCTAssertEqual(b.attempts, 1)
    }

    func testFailedScansAndBootingDoNotCountAsOffline() {
        for state in [LaunchHealth.Connection.scanFailed, .booting, .ready] {
            var policy = ADBRecovery()
            _ = policy.shouldRetry(.ready, now: 0)
            _ = policy.shouldRetry(.offline, now: 1)
            XCTAssertFalse(policy.shouldRetry(state, now: 11))
            XCTAssertFalse(policy.shouldRetry(.offline, now: 22))
            XCTAssertTrue(policy.shouldRetry(.offline, now: 32))
        }
    }

    func testOnlyTargetsOfflineTransportOrMissingEmulator() {
        XCTAssertEqual(endpoint.command(listing: header), ["connect", "emu:5562,5563"])
        XCTAssertEqual(endpoint.command(listing: header + "emulator-5562 offline transport_id:29"),
                       ["-t", "29", "reconnect"])
        for row in ["device transport_id:29", "unauthorized transport_id:29", "offline",
                    "offline transport_id:17", "offline transport_id:0", "offline transport_id:abc",
                    "offline transport_id:29\nemulator-5562 device transport_id:30"] {
            XCTAssertNil(endpoint.command(listing: header + "emulator-5562 " + row))
        }
        XCTAssertNil(endpoint.command(listing: ""))
        XCTAssertNil(endpoint.command(listing: header + "127.0.0.1:5563 device transport_id:19"))
    }

    func testRequiresOriginalAVDAndBothListeners() {
        for args in [["-avd","Other","-port","5562"], ["-avd","Island_2","-port","5561"],
                     ["-avd","Island_2","-port","5586"], []] {
            XCTAssertNil(EmulatorEndpoint(name: "Island_2", pid: 71, arguments: args))
        }
        XCTAssertTrue(endpoint.ownsListeners("p71\nf9\nn127.0.0.1:5562\nf10\nn127.0.0.1:5563"))
        XCTAssertFalse(endpoint.ownsListeners("p72\nn127.0.0.1:5562\nn127.0.0.1:5563"))
        XCTAssertFalse(endpoint.ownsListeners("p71\nn127.0.0.1:5562"))
        XCTAssertFalse(endpoint.ownsListeners("p71\nn127.0.0.1:5563"))
    }
}
