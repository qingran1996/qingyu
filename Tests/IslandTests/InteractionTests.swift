import XCTest
import AppKit
@testable import Engine
@testable import Island

final class InteractionTests: XCTestCase {
    @MainActor
    func testSleepSuspendsInputAndWakeWaitsForSuccessfulScan() async {
        let model = Model()
        model.busy = true
        model.handleSleep()
        model.handleSleep()
        XCTAssertEqual(model.powerGeneration, 1)
        XCTAssertEqual(model.powerState, .sleeping)
        await model.handleWake()
        XCTAssertEqual(model.powerState, .verifying)
        XCTAssertTrue(model.ready.isEmpty)
        await model.handleWake()
        XCTAssertEqual(model.powerGeneration, 1)
    }

    @MainActor
    func testPanelAdoptsNewTransportOnlyForMatchingOnlineInstance() async {
        let model = Model()
        var original = Device(name: "A", serial: "emulator-5580", ready: true)
        original.transport = "1"
        var current = original
        current.transport = "2"
        model.devices = [current]
        XCTAssertEqual(model.panelDevice(original)?.transport, "2")
        current.conflict = true
        model.devices = [current]
        XCTAssertNil(model.panelDevice(original))
        current.conflict = false
        current.serial = "emulator-5582"
        model.devices = [current]
        XCTAssertNil(model.panelDevice(original))
        current = Device(name: "B", ready: true)
        current.serial = original.serial
        model.devices = [current]
        XCTAssertNil(model.panelDevice(original))
        model.devices = [original]
        model.handleSleep()
        XCTAssertNil(model.panelDevice(original))
    }

    @MainActor
    func testQueuedShortcutsAreCancelledBeforeWake() async {
        let model = Model()
        model.inputQueue.isSuspended = true
        defer { model.inputQueue.isSuspended = false }
        let pending = BlockOperation { XCTFail("不应在唤醒后执行旧输入") }
        model.inputQueue.addOperation(pending)
        model.handleSleep()
        XCTAssertTrue(pending.isCancelled)
    }

    @MainActor
    func testTouchGestureCannotSpanDisconnectOrRotation() async throws {
        _ = NSApplication.shared
        let view = TouchSurface.Surface(frame: CGRect(x: 0, y: 0, width: 300, height: 500))
        var sent = [InputAction]()
        view.action = { sent.append($0) }
        func mouse(_ type: NSEvent.EventType, time: Double) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: 60, y: 100),
                modifierFlags: [], timestamp: time, windowNumber: 0, context: nil, eventNumber: 1,
                clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, time: 1))
        view.action = nil
        view.action = { sent.append($0) }
        view.mouseUp(with: try mouse(.leftMouseUp, time: 1.1))
        view.mouseDown(with: try mouse(.leftMouseDown, time: 2))
        view.landscape = true
        view.mouseUp(with: try mouse(.leftMouseUp, time: 2.1))
        XCTAssertTrue(sent.isEmpty)
        view.mouseDown(with: try mouse(.leftMouseDown, time: 3))
        view.mouseUp(with: try mouse(.leftMouseUp, time: 3.1))
        XCTAssertEqual(sent.count, 1)
    }
}

extension InteractionTests {
    @MainActor
    func testTouchSurfaceDistinguishesHoldAndDrag() async throws {
        _ = NSApplication.shared
        let view = TouchSurface.Surface(frame: CGRect(x: 0, y: 0, width: 300, height: 500))
        var actions = [InputAction]()
        view.action = { actions.append($0) }
        func mouse(_ type: NSEvent.EventType, x: CGFloat, time: Double) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 100),
                modifierFlags: [], timestamp: time, windowNumber: 0, context: nil, eventNumber: 1,
                clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, x: 60, time: 1))
        view.mouseUp(with: try mouse(.leftMouseUp, x: 60, time: 1.75))
        view.mouseDown(with: try mouse(.leftMouseDown, x: 60, time: 2))
        view.mouseUp(with: try mouse(.leftMouseUp, x: 240, time: 2.25))
        guard actions.count == 2, case .swipe(let first, let last, 750) = actions[0],
              case .swipe(let from, let to, 250) = actions[1] else {
            return XCTFail("未识别长按和拖动")
        }
        XCTAssertEqual(first, last)
        XCTAssertEqual(first, from)
        XCTAssertEqual(from.x, 0.2, accuracy: 0.001)
        XCTAssertEqual(to.x, 0.8, accuracy: 0.001)
    }

    @MainActor
    func testTouchSurfaceRoutesPreciseScrollingAndIgnoresMomentum() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("需要可用的屏幕坐标系") }
        let view = TouchSurface.Surface(frame: CGRect(x: 0, y: 0, width: 300, height: 500))
        var actions = [InputAction]()
        view.action = { actions.append($0) }
        func scroll(_ x: Int32, _ y: Int32, momentum: Bool = false) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                           wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
            cg.location = CGPoint(x: 72, y: screen.frame.height - 175)
            if momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2) }
            view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
        }
        try scroll(0, 24)
        try scroll(0, 24, momentum: true)
        try scroll(16, 0)
        view.action = nil
        try scroll(0, 24)
        guard actions.count == 2, case .wheel(let p, false, 3) = actions[0],
              case .wheel(let q, true, -2) = actions[1] else { return XCTFail("滚动方向或惯性过滤错误") }
        XCTAssertEqual(p, q)
        XCTAssertEqual(p.x, 0.24, accuracy: 0.001)
    }
}
