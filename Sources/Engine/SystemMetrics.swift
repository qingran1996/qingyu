import Foundation

struct CPUTicks {
    let user, system, idle, nice: UInt32

    static func read() -> Self? {
        var ticks = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: ticks)/4)
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let status = withUnsafeMutablePointer(to: &ticks) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(port, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let t = ticks.cpu_ticks
        return Self(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    func percent(since old: Self?) -> Double? {
        guard let old else { return nil }
        let busy = Double(user &- old.user) + Double(system &- old.system) + Double(nice &- old.nice)
        let total = busy + Double(idle &- old.idle)
        return total > 0 ? 100 * busy / total : nil
    }
}

public struct SystemReading: Identifiable {
    public let id: Date
    public let cpu, gpu, swapMiB: Double?
    public let pressure: HostPressure?
    public let processMiB: Double?
    private let ticks: CPUTicks?

    public init(previous: Self?) {
        id = Date()
        ticks = CPUTicks.read()
        cpu = ticks?.percent(since: previous?.ticks)
        gpu = HostSample.gpuUsage()
        pressure = HostPressure.current
        swapMiB = Self.swapUsed()
        processMiB = Android.hostSample(pid: getpid()).map { $0.memory * 1024 }
    }

    public init(id: Date = Date(), cpu: Double?, gpu: Double?, swapMiB: Double? = nil, pressure: HostPressure? = nil) {
        self.id = id
        self.cpu = cpu
        self.gpu = gpu
        self.swapMiB = swapMiB
        self.pressure = pressure
        self.ticks = nil
        self.processMiB = nil
    }

    static func swapUsed() -> Double? {
        var swap = xsw_usage()
        var len = MemoryLayout.size(ofValue: swap)
        guard sysctlbyname("vm.swapusage", &swap, &len, nil, 0) == 0 else { return nil }
        return Double(swap.xsu_used) / 1048576
    }

    public static func swapChange(_ readings: [Self]) -> Double? {
        guard readings.count > 1, let start = readings.first?.swapMiB, let end = readings.last?.swapMiB else { return nil }
        return end - start
    }
}

public enum Headroom: Equatable {
    case insufficient, hold, gpuBusy, cpuOnly(Int)

    // Machine CPU is 0...100, instance CPU uses 100 per logical core.
    public static func estimate(host: [Double?], instances: [[Double?]], cores: Int,
                                pressure: HostPressure?, swapChange: Double?, gpu: [Double?] = []) -> Self {
        if pressure == .warning || pressure == .critical || (swapChange ?? 0) >= 256 { return .hold }
        func mean(_ readings: [Double?]) -> Double? {
            let values = readings.suffix(6).compactMap { $0 }
            guard let latest = readings.last, latest != nil, values.count >= 3, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            return values.reduce(0,+) / Double(values.count)
        }
        if let graphics = mean(gpu), graphics >= 80 { return .gpuBusy }
        guard let load = mean(host), cores > 0, !instances.isEmpty else { return .insufficient }
        if load >= 80 { return .hold }
        let costs = instances.compactMap(mean)
        guard costs.count == instances.count, let largest = costs.max(), largest >= 5 else { return .insufficient }
        return .cpuOnly(Int((80-load) * Double(cores) / largest))
    }
}

public enum SessionMode: String, Codable, CaseIterable, Sendable {
    case saved = "跟随设置"
    case full = "不限制"
    case thirty = "30 FPS"
    case fifteen = "15 FPS"
    case dynamic = "动态节能"

    public var groupLabel: String { self == .saved ? "跟随单机" : rawValue }

    public func applying(to saved: Profile?) -> Profile? {
        guard self != .saved else { return saved }
        var settings = saved ?? Profile()
        settings.dynamicFPS = self == .dynamic
        settings.backgroundFPS = self == .thirty ? 30 : self == .fifteen ? 15 : 0
        return settings
    }
}

public enum InstanceMetric: String, CaseIterable {
    case cpu = "CPU", footprint = "账面", resident = "RSS", fps = "FPS"
    public var unit: String {
        switch self {
        case .cpu: return "%"
        case .footprint, .resident: return "GiB"
        case .fps: return "FPS"
        }
    }
}

extension Benchmark {
    // Use the same counters as the native center for terminal-only diagnostics.
    public static func overview(seconds: Int) throws -> String {
        guard (3...120).contains(seconds) else { throw Issue("整机采样时长为 3～120 秒。") }
        let targets = processes()
        var readings = [SystemReading]()
        var previous = [Int32:HostSample]()
        var costs = [Int32:[Double]]()
        var peakRSS = [Int32:Double]()
        for index in 0...seconds {
            if index > 0 { Thread.sleep(forTimeInterval: 1) }
            let machine = SystemReading(previous: readings.last)
            readings.append(machine)
            for pid in targets.keys {
                guard let h = Android.hostSample(pid: pid) else { throw Issue("进程已退出，请重新采样。") }
                if let prior = previous[pid] {
                    guard let cpu = h.cpu(since: prior) else { throw Issue("进程已变化，请重新采样。") }
                    costs[pid,default: []].append(cpu)
                }
                if let rss = h.residentGiB { peakRSS[pid] = max(peakRSS[pid] ?? 0,rss) }
                previous[pid] = h
            }
        }
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0,+) / Double(values.count) }
        func fmt(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "—" }
        let cpu = mean(readings.compactMap(\.cpu))
        let gpu = mean(readings.compactMap(\.gpu))
        let peak = readings.compactMap(\.pressure).max { $0.rawValue < $1.rawValue }
        var lines = [
            "# 整机与模拟器进程 · \(ISO8601DateFormatter().string(from: readings[0].id))",
            "",
            "\(seconds) 个约一秒区间。整机平均 CPU \(fmt(cpu))%，平均 GPU \(fmt(gpu))%，最高内存压力 \(peak?.label ?? "—")，交换变化 \(fmt(SystemReading.swapChange(readings))) MiB。",
            "",
            "| 模拟器进程 | PID | 平均 CPU（每核 100%） | 末次账面 GiB | 峰值 RSS GiB |",
            "|---|---:|---:|---:|---:|"
        ]
        for pid in targets.keys.sorted() {
            lines.append("| \(targets[pid] ?? "—") | \(pid) | \(fmt(mean(costs[pid] ?? [])))% | \(fmt(previous[pid]?.memory)) | \(fmt(peakRSS[pid])) |")
        }
        return lines.joined(separator: "\n")
    }
}
