import XCTest
@testable import Engine

final class WindowPinTests: XCTestCase {
    func testUnchangedOrUnknownStateNeverPresses() throws {
        for enabled in [true, false] {
            try WindowPin.set(enabled, read: { enabled ? 1 : 0 }, press: { XCTFail() }, retryDelay: { XCTFail() })
            for value in [nil, 2, -1] as [Int?] {
                XCTAssertThrowsError(try WindowPin.set(enabled, read: { value }, press: { XCTFail() }, retryDelay: {}))
            }
        }
    }

    func testDelayedNativeToggleOnlyPressesOnce() throws {
        for enabled in [true, false] {
            var presses = 0, ticks = 0
            try WindowPin.set(enabled, read: { (ticks >= 3) == enabled ? 1 : 0 },
                              press: { presses += 1 }, retryDelay: { ticks += 1 })
            XCTAssertEqual(presses, 1)
            XCTAssertEqual(ticks, 3)
        }
    }

    func testDoesNotReportSuccessOnFailedReadbackOrPress() {
        var presses = 0
        XCTAssertThrowsError(try WindowPin.set(true, read: { 0 }, press: { presses += 1 }, retryDelay: {}))
        XCTAssertEqual(presses, 1)
        XCTAssertThrowsError(try WindowPin.set(false, read: { 1 }, press: { throw Issue("denied") }, retryDelay: { XCTFail() }))
    }
}
