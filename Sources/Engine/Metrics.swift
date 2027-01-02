import Foundation
import IOKit

public struct HostSample {
    public let pid: Int32
    public let start: UInt64
    public let seconds: Double
    public let cpuTime: Double
    public let memory: Double
    public let gpu: Double?
    public internal(set) var residentGiB: Double?
    public internal(set) var pressure: HostPressure?

    public static func gpuUsage() -> Double? {
        let gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard gpu != 0 else { return nil }
        defer { IOObjectRelease(gpu) }
        let info = IORegistryEntryCreateCFProperty(gpu, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
        return (info?["Device Utilization %"] as? NSNumber)?.doubleValue
    }

    public func cpu(since previous: Self?) -> Double? {
        guard let previous, previous.pid == pid, previous.start == start,
              seconds > previous.seconds, cpuTime >= previous.cpuTime else { return nil }
        return (cpuTime - previous.cpuTime) * 100 / (seconds - previous.seconds)
    }
}

public struct FrameSample {
    public let last: Int64
    public let fps: Double
    public let ms: Double
    public let p95: Double
    var timestamps: [Int64] = []
    public internal(set) var displayHz: Double?
    public static func parse(_ text: String, now: Double) -> Self? {
        let rows = text.split(whereSeparator: \.isNewline)
        // --latency begins with the display period in nanoseconds, optionally after /proc/uptime.
        let period = rows.prefix(2).compactMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            .first { (1_000_000...200_000_000).contains($0) }
        let times = rows.compactMap { row -> Int64? in
            let cols = row.split(whereSeparator: \.isWhitespace)
            guard cols.count == 3, let n = Int64(cols[1]), n > 0, n != Int64.max,
                  abs(Double(n)/1e9 - now) < 3.0 else { return nil }
            return n
        }.sorted()
        guard let last = times.last, now - Double(last)/1e9 < 1.0 else { return nil }
        let gaps = zip(times, times.dropFirst()).compactMap { a,b in b > a ? Double(b-a) / 1e6 : nil }.sorted()
        guard gaps.count > 2 else { return nil }
        let mean = gaps.reduce(0,+) / Double(gaps.count)
        return FrameSample(last: last, fps: 1000/mean, ms: mean, p95: gaps[Int(ceil(Double(gaps.count)*0.95))-1], timestamps: times, displayHz: period.map { 1e9/Double($0) })
    }
}

public struct GuestSample {
    public let storage: Double
    public let free: Double
    public let memoryMB: Int
    public let totalMemoryMB: Int
    public internal(set) var frames: FrameSample?
    public let app: String?
    public let volume: Int?
    public internal(set) var availableMiB: Int?
    fileprivate var layer: String?
    fileprivate var reuseCount = 0
    fileprivate var idleDeadline: TimeInterval = 0
    fileprivate var idleFocus: String?
    // The UI needs frame statistics and the last presentation time for reuse.
    // Keep the full timestamp series only for raw benchmark and trace consumers.
    public var historySample: GuestSample {
        var sample = self
        sample.frames?.timestamps = []
        return sample
    }

    public var usedMemoryMB: Int { max(0, totalMemoryMB - memoryMB) }
    public var storageWarning: Bool { free < 2 || free < storage * 0.12 }
}

extension Android {
    public func hostSample(_ device: Device, gpu: Double?) -> HostSample? {
        guard device.ready, let dir = try? AVDStore.standard.directory(device.name),
              let raw = try? String(contentsOf: dir.appendingPathComponent("hardware-qemu.ini.lock"), encoding: .utf8),
              let pid = Int32(raw.prefix(while: \.isNumber)), pid > 1 else { return nil }
        return Self.hostSample(pid: pid, gpu: gpu)
    }

    static func hostSample(pid: Int32, gpu: Double? = nil) -> HostSample? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard rc == 0 else { return nil }
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let elapsed = Double(info.ri_user_time + info.ri_system_time) * Double(scale.numer) / Double(scale.denom) / 1e9
        return HostSample(pid: pid, start: info.ri_proc_start_abstime, seconds: ProcessInfo.processInfo.systemUptime,
                          cpuTime: elapsed, memory: Double(info.ri_phys_footprint)/1073741824, gpu: gpu,
                          residentGiB: Double(info.ri_resident_size)/1073741824, pressure: HostPressure.current)
    }

    static func frameLayers(_ list: String, app: String) -> [String] {
        let prefix = "RequestedLayerState{"
        let layers = list.split(whereSeparator: \.isNewline).compactMap { row -> String? in
            var name = row.trimmingCharacters(in: .whitespaces)
            if name.hasPrefix(prefix) {
                name.removeFirst(prefix.count)
                guard let end = name.range(of: #"#\d+(?=\s|\}|$)"#, options: .regularExpression) else { return nil }
                name = String(name[..<end.upperBound])
            }
            guard !name.contains("'"), !name.contains("\0"),
                  [app + "/", "SurfaceView[" + app + "/", "SurfaceView - " + app + "/"].contains(where: { name.hasPrefix($0) }) else { return nil }
            return name
        }
        func rank(_ name: String) -> (Int, Int) {
            (name.contains("BLAST") ? 2 : name.hasPrefix("SurfaceView") ? 1 : 0,
             Int(name.split(separator: "#").last ?? "") ?? 0)
        }
        return Array(Set(layers).sorted { rank($0) > rank($1) }.prefix(3))
    }

    static func processSummary(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let cols = line.split(whereSeparator: \.isWhitespace)
            guard cols.count >= 12, Int(cols[0]) != nil, let cpu = Double(cols[8]), cpu.isFinite, cpu > 0,
                  cols[11] != "top" else { return nil }
            return "\(cols[11].prefix(52)) \(cols[8])%"
        }.prefix(3).map { $0 }
    }

    public func busyProcesses(_ d: Device) throws -> [String] {
        let data = try adb(verified(d) + ["shell", "top -b -n 2 -d 1 -m 5 | tail -5"], timeout: 5)
        return Self.processSummary(data)
    }

    public func guestSample(_ d: Device, readVolume: Bool = true, previous: GuestSample? = nil) throws -> GuestSample {
        return try guestSample(target: verified(d), readVolume: readVolume, previous: previous)
    }

    func guestSample(target: [String], readVolume: Bool, previous: GuestSample? = nil) throws -> GuestSample {
        // Only names accepted by frameLayers can enter a shell command. Refresh periodically
        // even if the old layer continues presenting behind a new surface.
        let now = ProcessInfo.processInfo.systemUptime
        let cached = previous.flatMap { prior -> String? in
            if prior.frames == nil {
                return prior.reuseCount < 2 && now < prior.idleDeadline ? prior.layer : nil
            }
            return prior.reuseCount < 9 ? prior.layer : nil
        }
        let list = "dumpsys SurfaceFlinger --list || true"
        let probe = cached.map { "cat /proc/uptime; dumpsys SurfaceFlinger --latency '\($0)' || true" } ?? list
        let script = #"""
        df -k /data | tail -1
        grep -E '^Mem(Total|Available):' /proc/meminfo
        \#(readVolume ? "cmd media_session volume --stream 3 --get 2>/dev/null | grep 'volume is'" : "")
        dumpsys window displays | grep 'mCurrentFocus=' || dumpsys window | grep -m1 'mCurrentFocus='
        echo __LAYERS__
        \#(probe)
        """#
        let text = try adb(target + ["shell", script], timeout: 6)
        let parts = text.components(separatedBy: "__LAYERS__")
        let rows = parts[0].split(whereSeparator: \.isNewline)
        guard let disk = rows.first(where: { $0.hasPrefix("/dev/") && $0.contains(" /data") })?.split(whereSeparator: \.isWhitespace), disk.count >= 4,
              let size = Double(disk[1]), let free = Double(disk[3]), size > 0, size.isFinite, (0...size).contains(free) else { throw Issue("未能读取 Android 存储。") }
        let totalMem = rows.first { $0.hasPrefix("MemTotal:") }?.split(whereSeparator: \.isWhitespace).dropFirst().first.flatMap { Int($0) } ?? 0
        let mem = rows.first { $0.hasPrefix("MemAvailable:") }?.split(whereSeparator: \.isWhitespace).dropFirst().first.flatMap { Int($0) }
        let volume = rows.first { $0.contains("volume is") }.flatMap { String($0).components(separatedBy: "volume is ").last?.split(separator: " ").first.flatMap { Int($0) } }
        let window = rows.first { $0.contains("mCurrentFocus=") }.map(String.init)
        let focus = window?.split(separator: " ").first { $0.contains("/") }
        let app = focus?.split(separator: "/").first.map(String.init).flatMap { Self.safePackage($0) ? $0 : nil }
        func timedFrames(_ text: String) -> FrameSample? {
            guard let first = text.split(whereSeparator: \.isWhitespace).first, let uptime = Double(first) else { return nil }
            return FrameSample.parse(text, now: uptime)
        }
        // A missing surface returns just the refresh period. Only keep an idle
        // candidate when SurfaceFlinger returned actual, expired presentation times.
        func idleLayer(_ text: String) -> Bool {
            let lines = text.split(whereSeparator: \.isNewline)
            guard let first = lines.first?.split(whereSeparator: \.isWhitespace).first,
                  let uptime = Double(first), uptime.isFinite else { return false }
            for line in lines.reversed() {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 3, let time = Int64(fields[1]), time > 0, time != Int64.max else { continue }
                return uptime - Double(time) / 1e9 >= 1
            }
            return false
        }
        var idleDeadline: TimeInterval = 0
        var frames: FrameSample?
        var selected: String?
        var reuseCount = 0
        if let app, parts.count == 2 {
            if let cached, app == previous?.app,
               previous?.frames != nil || previous?.idleFocus == window,
               let fresh = timedFrames(parts[1]),
               fresh.last > (previous?.frames?.last ?? 0) {
                frames = fresh
                selected = cached
                reuseCount = (previous?.reuseCount ?? 0) + 1
            } else if let cached, let previous, previous.frames == nil,
                      previous.app == app, previous.idleFocus == window, idleLayer(parts[1]) {
                selected = cached
                reuseCount = previous.reuseCount + 1
                idleDeadline = previous.idleDeadline
            } else {
                let names = cached == nil ? parts[1] : (try? adb(target + ["shell", list], timeout: 4)) ?? ""
                let layers = Self.frameLayers(names, app: app)
                let queries = layers.map { "dumpsys SurfaceFlinger --latency '\($0)'" }.joined(separator: "; echo __NEXT__; ")
                if !layers.isEmpty, let data = try? adb(target + ["shell", "cat /proc/uptime; " + queries], timeout: 4),
                   let first = data.split(whereSeparator: \.isWhitespace).first, let uptime = Double(first) {
                    for (layer, rows) in zip(layers, data.components(separatedBy: "__NEXT__")) {
                        guard let frame = FrameSample.parse(rows, now: uptime) else { continue }
                        if layer == cached, app == previous?.app, frame.last == previous?.frames?.last { continue }
                        frames = frame
                        selected = layer
                        break
                    }
                    if frames == nil, layers.count == 1, idleLayer(data) {
                        selected = layers[0]
                        idleDeadline = now + 12
                    }
                }
            }
        }
        return GuestSample(storage: size/1048576, free: free/1048576, memoryMB: (mem ?? 0)/1024, totalMemoryMB: totalMem/1024,
                           frames: frames, app: app, volume: volume, availableMiB: mem.map { $0/1024 }, layer: selected, reuseCount: reuseCount,
                           idleDeadline: idleDeadline, idleFocus: idleDeadline > 0 ? window : nil)
    }

    static func safePackage(_ name: String) -> Bool {
        name.contains(".") && name.range(of: #"^[A-Za-z][A-Za-z0-9_.]+\z"#, options: .regularExpression) != nil
    }
}

public enum SamplingPolicy {
    public static func capture(cpu: Double?, previous: Double?, elapsed: TimeInterval) -> Bool {
        (cpu ?? 0) >= 150 && (previous ?? 0) >= 150 && elapsed >= 60
    }

    public static func guest(selected: Bool, policy: Bool, elapsed: TimeInterval) -> Bool {
        selected || policy || elapsed >= 30
    }
}
