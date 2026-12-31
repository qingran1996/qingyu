import XCTest
@testable import Engine

final class ClipboardTests: XCTestCase {
    func testClipboardUTF8AndLengthBoundaries() throws {
        XCTAssertEqual(try ClipboardFrame.request(nil), [0,0,0,0,0])
        XCTAssertEqual(try ClipboardFrame.request("A"), [0,0,0,0,3,10,1,65])
        for count in [1, 127, 128, 16383, 16384, ClipboardFrame.limit] {
            let text = String(repeating: "a", count: count)
            XCTAssertEqual(try ClipboardFrame.decode(ClipboardFrame.request(text)), text)
        }
        let text = "  第一行\n第二行 🎮\t'$()&\r\n"
        XCTAssertEqual(try ClipboardFrame.decode(ClipboardFrame.request(text)), text)
    }

    func testRejectsOversizedEmptyAndMalformedFrames() {
        XCTAssertThrowsError(try ClipboardFrame.request(""))
        XCTAssertThrowsError(try ClipboardFrame.request(String(repeating: "开", count: 350000)))
        let broken: [[UInt8]] = [[], [1,0,0,0,0], [0,0,0,0,3,10,1], [0,0,0,0,3,10,1,255],
                                  [0,0,0,0,4,10,128,128,128], [0,0,0,0,2,10,3], [0,0,0,0,2,11,0]]
        for data in broken { XCTAssertThrowsError(try ClipboardFrame.decode(data)) }
    }

    func testEndpointRequiresMatchingConsoleDevicePortAndToken() throws {
        let d = Device(name: "One", serial: "emulator-5560", ready: true)
        let info = ["avd.name":"One", "port.serial":"5560", "grpc.port":"8554", "grpc.token":"mock=="]
        XCTAssertEqual(try ClipboardEndpoint(device: d, info: info).port, 8554)
        for (field, value) in [("avd.name","Two"), ("port.serial","5562"), ("grpc.port","8555"),
                               ("grpc.token",""), ("grpc.token","abc\r\nheader")] {
            var changed = info
            changed[field] = value
            XCTAssertThrowsError(try ClipboardEndpoint(device: d, info: changed))
        }
        XCTAssertEqual(Set(stride(from: 5560, through: 5584, by: 2).map(ClipboardEndpoint.port)).count, 13)
    }

    func testClipboardOptInRoundTripAndLegacyProfile() throws {
        var profile = Profile()
        let old = try JSONEncoder().encode(profile)
        XCTAssertNil(try JSONDecoder().decode(Profile.self, from: old).clipboardEnabled)
        profile.clipboardEnabled = true
        XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile)).clipboardEnabled, true)
    }
}
