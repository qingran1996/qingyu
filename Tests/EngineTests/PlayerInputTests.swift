import XCTest
@testable import Engine

final class PlayerInputTests: XCTestCase {
    let portrait = CGSize(width: 480, height: 800)

    func testUsesPrimaryDisplayAndCurrentRotation() throws {
        let dump = """
          Display: mDisplayId=1 (organized)
            init=320x240 cur=320x240
          Display: mDisplayId=0 (organized)
            init=480x800 200dpi cur=800x480 app=800x440
        """
        XCTAssertEqual(try InputAction.displaySize(dump), CGSize(width: 800, height: 480))
        XCTAssertThrowsError(try InputAction.displaySize("Display: mDisplayId=1\ninit=200x100 cur=200x100"))
        XCTAssertThrowsError(try InputAction.displaySize("Display: mDisplayId=0\ncur=0x0"))
    }

    func testTouchPointsScaleClampAndRejectRotation() throws {
        let p = try XCTUnwrap(TouchPoint(x: 0.25, y: 1, landscape: false))
        XCTAssertEqual(try InputAction.tap(p).arguments { portrait }, ["tap", "120", "799"])
        XCTAssertEqual(try p.pixels(in: CGSize(width: 1080, height: 1920)), ["270","1919"])
        XCTAssertThrowsError(try p.pixels(in: CGSize(width: 800, height: 480)))
        XCTAssertNil(TouchPoint(x: .nan, y: 1, landscape: false))
        XCTAssertNil(TouchPoint(x: 0, y: -1, landscape: false))
    }

    func testWheelUsesPointerWithoutIssuingTouch() throws {
        let p = try XCTUnwrap(TouchPoint(x: 0.25, y: 0.75, landscape: false))
        let vertical = try XCTUnwrap(InputAction.scroll(x: 0.1, y: -200, at: p))
        XCTAssertEqual(try vertical.arguments { portrait }, ["mouse","scroll","120","600","--axis","VSCROLL,-6"])
        let horizontal = try XCTUnwrap(InputAction.scroll(x: -8, y: 0, at: p))
        XCTAssertEqual(try horizontal.arguments { portrait }, ["mouse","scroll","120","600","--axis","HSCROLL,1"])
        XCTAssertNil(InputAction.scroll(x: 0, y: 0, at: p))
    }

    func testDragDurationAndDirection() throws {
        let from = try XCTUnwrap(TouchPoint(x: 0.75, y: 0.5, landscape: false))
        let to = try XCTUnwrap(TouchPoint(x: 0.25, y: 0, landscape: false))
        XCTAssertEqual(try InputAction.swipe(from, to, 5000).arguments { portrait },
                       ["swipe","360","400","120","0","1500"])
        XCTAssertEqual(try InputAction.swipe(from, from, 650).arguments { portrait }.last, "650")
    }

    func testMappingPersistenceAndCopyIsolation() throws {
        var library = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
        XCTAssertTrue(library.keyMaps.isEmpty)
        let p = try XCTUnwrap(TouchPoint(x: 0.25, y: 0.5, landscape: false))
        library.keyMaps["One"] = ["J": .tap(p), "W": .key(.up)]
        library.transfer(from: "One", to: "Copy", rename: false)
        library.transfer(from: "One", to: "New", rename: true)
        library.keyMaps["New"]?["J"] = nil
        let saved = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        XCTAssertNil(saved.keyMaps["One"])
        XCTAssertEqual(saved.keyMaps["Copy"]?["J"], .tap(p))
        XCTAssertEqual(saved.keyMaps["New"], ["W": .key(.up)])
    }
}
