import CoreGraphics
import Foundation

public enum PlayerVisibility: String {
    case foreground = "前台"
    case visible = "后台可见"
    case covered = "完全遮挡"
    case minimized = "最小化"
    case hidden = "已隐藏"
    case unknown = "窗口状态未知"

    public var target: Int {
        switch self {
        case .foreground, .unknown: return 0
        case .visible: return 15
        case .covered: return 10
        case .minimized, .hidden: return 5
        }
    }

    // Only count rectangles in front of the player. Subtract each cover from
    // remaining visible strips so adjacent windows and overlaps both work.
    public static func covered(_ bounds: CGRect, by windows: [CGRect]) -> Bool {
        guard !bounds.isEmpty else { return false }
        var visible = [bounds]
        for window in windows where window.intersects(bounds) {
            var next = [CGRect]()
            for rect in visible {
                let cut = window.intersection(rect)
                if cut.isEmpty { next.append(rect); continue }
                let pieces = [
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY),
                    CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY),
                    CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height)
                ]
                next.append(contentsOf: pieces.filter { !$0.isEmpty })
            }
            if next.isEmpty { return true }
            if next.count > 256 { return false }
            visible = next
        }
        return false
    }
}

public struct EnergyTracker {
    public private(set) var current: PlayerVisibility = .foreground
    private var pending: PlayerVisibility?
    private var since: TimeInterval = 0
    private var monitoredApp: String?
    private var monitoredTarget = 0
    private var monitorStart: TimeInterval = 0
    private var lastFrame: Int64?
    private var overshoots = 0
    public init() {}

    // Be conservative when lowering FPS. Relax limits immediately.
    public mutating func update(_ state: PlayerVisibility, now: TimeInterval) -> PlayerVisibility {
        if state.target == 0 || (current.target > 0 && state.target >= current.target) {
            current = state
            pending = nil
        } else if pending != state {
            pending = state
            since = now
        } else if now - since >= 3 {
            current = state
            pending = nil
        }
        return current
    }

    // Some Android images render at 20 FPS when asked for 5 or 10. Let the
    // three-second frame history settle before comparing distinct samples.
    public mutating func dynamicRate(guest: GuestSample?, now: TimeInterval) -> Int {
        let target = current.target
        guard let app = guest?.app, target == 5 || target == 10 else {
            monitoredApp = nil
            return target
        }
        if monitoredApp != app || monitoredTarget != target {
            monitoredApp = app
            monitoredTarget = target
            monitorStart = now
            lastFrame = guest?.frames?.last
            overshoots = 0
        }
        if overshoots >= 2 { return 15 }
        guard now - monitorStart >= 3 else { return target }
        guard let frame = guest?.frames, frame.fps.isFinite else {
            overshoots = 0
            return target
        }
        guard frame.last != lastFrame else { return target }
        lastFrame = frame.last
        overshoots = frame.fps > 16 ? overshoots + 1 : 0
        return overshoots >= 2 ? 15 : target
    }

    public static func measurement(target: Int, fps: Double?) -> String {
        guard let fps, fps.isFinite, fps > 0 else { return "暂无新帧，效果未验证" }
        let measured = String(format: "实测 %.1f FPS", fps)
        return fps > Double(target) + 1 ? measured + "，仍高于目标" : measured + "，未超过目标容差"
    }
}
