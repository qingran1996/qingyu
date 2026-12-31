import XCTest
@testable import Engine

final class MiniWindowTests: XCTestCase {
    let main = WindowScreen(id: "main", workspace: CGRect(x: 0, y: 24, width: 1440, height: 850))
    let external = WindowScreen(id: "left", workspace: CGRect(x: -1920, y: -400, width: 1920, height: 1080))

    func testLandscapePortraitAndReturnToOriginal() throws {
        for size in [CGSize(width: 960, height: 568), CGSize(width: 540, height: 988)] {
            let frame = CGRect(origin: CGPoint(x: -1600, y: -320), size: size)
            let saved = try XCTUnwrap(WindowMemory(frame: frame, screens: [main, external]))
            let mini = MiniWindow(pid: 21, start: 111, original: saved)
            let target = try XCTUnwrap(mini.frame(on: [main, external]))
            XCTAssertTrue(external.workspace.contains(target))
            XCTAssertEqual(target.maxX, external.workspace.maxX - WindowLayout.toolbarReserve - 12)
            XCTAssertLessThanOrEqual(max(target.width, target.height - 28), 420)
            XCTAssertEqual(target.width / (target.height - 28), size.width / (size.height - 28), accuracy: 0.01)
            XCTAssertEqual(mini.original.restore(on: [main, external]), frame)
        }
    }

    func testIdentitySurvivesManagerRestartButNotPlayerRestart() throws {
        let saved = try XCTUnwrap(WindowMemory(frame: main.workspace, screens: [main]))
        let mini = MiniWindow(pid: 11, start: 78, original: saved, slot: 1)
        let copy = try JSONDecoder().decode(MiniWindow.self, from: JSONEncoder().encode(mini))
        XCTAssertEqual(copy, mini)
        func host(_ pid: Int32, _ start: UInt64) -> HostSample {
            HostSample(pid: pid, start: start, seconds: 2, cpuTime: 1, memory: 1, gpu: nil)
        }
        XCTAssertTrue(copy.belongs(to: host(11, 78)))
        XCTAssertFalse(copy.belongs(to: host(11, 79)))
        XCTAssertFalse(copy.belongs(to: host(12, 78)))
    }

    func testTwoInstancesUseSeparateSlotsAndHandleDisplayRemoval() throws {
        let saved = try XCTUnwrap(WindowMemory(frame: external.workspace, screens: [external]))
        let a = MiniWindow(pid: 1, start: 1, original: saved)
        let b = MiniWindow(pid: 2, start: 1, original: saved, slot: 1)
        let first = try XCTUnwrap(a.frame(on: [main]))
        let second = try XCTUnwrap(b.frame(on: [main]))
        XCTAssertFalse(first.intersects(second))
        XCTAssertTrue(main.workspace.contains(first))
        XCTAssertTrue(main.workspace.contains(second))
        XCTAssertNil(a.frame(on: []))
        XCTAssertTrue(main.workspace.contains(try XCTUnwrap(a.original.restore(on: [main]))))
    }

    func testSmallWindowDoesNotEnlargeOrOverflow() throws {
        let frame = CGRect(x: 20, y: 80, width: 260, height: 180)
        let saved = try XCTUnwrap(WindowMemory(frame: frame, screens: [main]))
        let mini = MiniWindow(pid: 1, start: 1, original: saved)
        XCTAssertEqual(mini.frame(on: [main])?.size, frame.size)
        let tiny = WindowScreen(id: "tiny", workspace: CGRect(x: 0, y: 0, width: 150, height: 150))
        XCTAssertNil(mini.frame(on: [tiny]))
    }
}
