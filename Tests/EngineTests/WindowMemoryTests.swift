import XCTest
@testable import Engine

final class WindowMemoryTests: XCTestCase {
    let main = WindowScreen(id: "main", workspace: CGRect(x: 0, y: 25, width: 1200, height: 800))
    let left = WindowScreen(id: "left", workspace: CGRect(x: -1600, y: -300, width: 1600, height: 1000))

    func testDominantScreenAndNegativeCoordinates() throws {
        let frame = CGRect(x: -1250, y: -150, width: 650, height: 380)
        let saved = try XCTUnwrap(WindowMemory(frame: frame, screens: [main, left]))
        XCTAssertEqual(saved.screenID, "left")
        XCTAssertEqual(saved.restore(on: [main, left]), frame)
        let crossing = CGRect(x: -200, y: 140, width: 310, height: 240)
        let overlap = try XCTUnwrap(WindowMemory(frame: crossing, screens: [main, left]))
        XCTAssertEqual(overlap.screenID, "left")
        XCTAssertEqual(overlap.restore(on: [main, left])?.maxX, 0)
    }

    func testDisconnectedDisplayFallbackAndReconnect() throws {
        let frame = CGRect(x: -1600, y: -300, width: 1600, height: 1000)
        let saved = try XCTUnwrap(WindowMemory(frame: frame, screens: [main, left]))
        XCTAssertEqual(saved.restore(on: [main]), CGRect(x: 0, y: 25, width: 1200, height: 750))
        XCTAssertEqual(saved.restore(on: [main, left]), frame)
        XCTAssertNil(saved.restore(on: []))
    }

    func testScreenRepositionAndDockChanges() throws {
        let frame = CGRect(x: 800, y: 525, width: 400, height: 300)
        let saved = try XCTUnwrap(WindowMemory(frame: frame, screens: [main]))
        let moved = WindowScreen(id: "main", workspace: CGRect(x: 1550, y: -800, width: 950, height: 675))
        let result = try XCTUnwrap(saved.restore(on: [left, moved]))
        XCTAssertEqual(result.size, frame.size)
        XCTAssertEqual(result.maxX, moved.workspace.maxX)
        XCTAssertEqual(result.maxY, moved.workspace.maxY)
    }

    func testRejectsMissingOrInvisibleWindows() {
        XCTAssertNil(WindowMemory(frame: .zero, screens: [main]))
        XCTAssertNil(WindowMemory(frame: CGRect(x: 1500, y: 0, width: 200, height: 300), screens: [main]))
        XCTAssertNil(WindowMemory(frame: main.workspace, screens: []))
    }

    func testLibraryMigratesRenamesAndIsolatesCopies() throws {
        var library = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
        XCTAssertTrue(library.windowMemory.isEmpty)
        let saved = try XCTUnwrap(WindowMemory(frame: main.workspace, screens: [main]))
        library.windowMemory["One"] = saved
        library.transfer(from: "One", to: "Copy", rename: false)
        XCTAssertNil(library.windowMemory["Copy"])
        library.transfer(from: "One", to: "New", rename: true)
        let decoded = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(decoded.windowMemory, ["New": saved])
    }
}
