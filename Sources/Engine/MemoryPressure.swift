import Foundation

public enum HostPressure: Int, Codable {
    case normal = 1, warning = 2, critical = 4

    public var label: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "严重"
        }
    }

    public var advice: String? {
        switch self {
        case .normal: return nil
        case .warning: return "Mac 内存压力偏高，建议暂缓新增实例。"
        case .critical: return "Mac 内存压力严重，请保存进度后关闭空闲实例。"
        }
    }

    static func level(_ events: DispatchSource.MemoryPressureEvent) -> Self? {
        if events.contains(.critical) { return .critical }
        if events.contains(.warning) { return .warning }
        if events.contains(.normal) { return .normal }
        return nil
    }

    public static var current: Self? { PressureObserver.shared.current }
}

// A missing initial reading is unknown until the system delivers a notification.
private final class PressureObserver {
    static let shared = PressureObserver()
    private let queue = DispatchQueue(label: "Island.MemoryPressure")
    private let source: DispatchSourceMemoryPressure
    private var last: HostPressure?
    var current: HostPressure? { queue.sync { last } }

    private init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 {
            last = HostPressure(rawValue: Int(value))
        }
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.last = HostPressure.level(self.source.data)
        }
        source.activate()
    }
}
