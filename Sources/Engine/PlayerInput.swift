import Foundation

public enum AndroidKey: String, Codable, CaseIterable, Sendable {
    case back = "返回", home = "主页", recent = "最近任务", enter = "回车", space = "空格"
    case up = "方向上", down = "方向下", left = "方向左", right = "方向右", confirm = "确认"
    case delete = "退格", tab = "制表", volumeUp = "音量加", volumeDown = "音量减"

    var code: Int {
        switch self {
        case .back: 4
        case .home: 3
        case .recent: 187
        case .enter: 66
        case .space: 62
        case .up: 19
        case .down: 20
        case .left: 21
        case .right: 22
        case .confirm: 23
        case .delete: 67
        case .tab: 61
        case .volumeUp: 24
        case .volumeDown: 25
        }
    }
}

public struct TouchPoint: Codable, Equatable, Sendable {
    public let x, y: Double
    public let landscape: Bool

    public init?(x: Double, y: Double, landscape: Bool) {
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        self.x = x
        self.y = y
        self.landscape = landscape
    }

    func pixels(in size: CGSize) throws -> [String] {
        guard (0...1).contains(x), (0...1).contains(y),
              (1...32768).contains(size.width), (1...32768).contains(size.height),
              (size.width > size.height) == landscape else {
            throw Issue("触点与当前屏幕方向不匹配，请刷新画面后重新选点。")
        }
        return [String(min(Int(size.width) - 1, Int(x * size.width))),
                String(min(Int(size.height) - 1, Int(y * size.height)))]
    }
}

public enum InputAction: Codable, Equatable, Sendable {
    case key(AndroidKey)
    case tap(TouchPoint)
    case swipe(TouchPoint, TouchPoint, Int)
    case wheel(TouchPoint, horizontal: Bool, amount: Int)

    public var label: String {
        switch self {
        case .key(let key): key.rawValue
        case .tap(let p): "\(p.landscape ? "横屏" : "竖屏") · \(Int(p.x * 100))% / \(Int(p.y * 100))%"
        case .swipe: "滑动"
        case .wheel: "滚动"
        }
    }

    static func displaySize(_ dump: String) throws -> CGSize {
        var primary = false
        for line in dump.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.first == "Display:" { primary = fields.contains("mDisplayId=0") }
            guard primary, let raw = fields.first(where: { $0.hasPrefix("cur=") }) else { continue }
            let values = raw.dropFirst(4).split(separator: "x")
            if values.count == 2, let w = Int(values[0]), let h = Int(values[1]),
               (1...32768).contains(w), (1...32768).contains(h) {
                return CGSize(width: w, height: h)
            }
        }
        throw Issue("未能读取当前屏幕尺寸，已取消触控。")
    }

    func arguments(display: () throws -> CGSize) throws -> [String] {
        switch self {
        case .key(let key): return ["keyevent", String(key.code)]
        case .tap(let point): return try ["tap"] + point.pixels(in: display())
        case let .wheel(point, horizontal, amount):
            let axis = horizontal ? "HSCROLL" : "VSCROLL"
            return try ["mouse", "scroll"] + point.pixels(in: display()) +
                ["--axis", "\(axis),\(max(-6, min(6, amount)))"]
        case let .swipe(from, to, duration):
            let size = try display()
            return try ["swipe"] + from.pixels(in: size) + to.pixels(in: size) + [String(min(1500, max(60, duration)))]
        }
    }

    public static func scroll(x: Double, y: Double, at point: TouchPoint) -> InputAction? {
        guard x.isFinite, y.isFinite, max(abs(x), abs(y)) >= 1 else { return nil }
        let horizontal = abs(x) > abs(y)
        let delta = horizontal ? -x : y
        let steps = Int(min(6, max(1, (abs(delta) / 8).rounded())))
        return .wheel(point, horizontal: horizontal, amount: delta < 0 ? -steps : steps)
    }
}

extension Android {
    public func sendInput(_ action: InputAction, to device: Device, whileActive: () -> Bool = { true }) throws {
        guard device.ready else { throw Issue("设备未就绪。") }
        let target = try verified(device)
        let args = try action.arguments {
            try InputAction.displaySize(adb(target + ["shell", "dumpsys", "window", "displays"]))
        }
        guard whileActive() else { throw Issue("目标窗口已切换，已取消输入。") }
        _ = try adb(target + ["shell", "input"] + args)
    }

    public func pasteText(_ text: String, on device: Device) throws {
        guard !text.isEmpty else { throw Issue("请输入文本。") }
        _ = try transferClipboard(text, on: device)
        let target = try verified(device)
        // The emulator queues clipboard writes asynchronously. Never paste a previous clip.
        for _ in 0..<5 {
            Thread.sleep(forTimeInterval: 0.1)
            if try transferClipboard(nil, on: device) == text {
                _ = try adb(target + ["shell", "input", "keyevent", "279"])
                return
            }
        }
        throw Issue("Android 剪贴板内容未确认，已取消粘贴。")
    }
}
