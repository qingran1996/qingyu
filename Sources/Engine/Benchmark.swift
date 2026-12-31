import Foundation

struct BenchPoint: Codable {
    let elapsed, cpu, footprintGiB: Double
    let host: HostDetails
    let app: String?
    let timestamps: [Int64]
    var residentGiB, displayHz: Double?
    var pressure: HostPressure?
    var availableMiB, totalMiB: Int?
}

struct Conditions: Codable, Equatable {
    let app, version, resolution, scene, state: String
    let instances, seconds: Int
}

struct BenchRun: Codable {
    let process: String
    let pid: Int32
    let date: String
    let conditions: Conditions?
    var points: [BenchPoint] = []
    var trial: CoreTrial?
    var seconds: Double { points.last?.elapsed ?? 0 }
    var cpu: Double {
        zip(points,points.dropFirst()).reduce(0) { $0 + ($1.1.elapsed - $1.0.elapsed) * $1.1.cpu } / max(seconds, 0.001)
    }

    // SurfaceFlinger returns overlapping windows. Count each presented interval only once.
    var frames: (fps: Double, p95: Double, coverage: Double)? {
        var last = points.first?.timestamps.max() ?? 0
        var gaps = [Double]()
        for point in points.dropFirst() {
            let times = point.timestamps
            if last == 0 { last = times.max() ?? 0; continue }
            for (a,b) in zip(times,times.dropFirst()) where b > last && b > a && a >= last {
                gaps.append(Double(b-a)/1e6)
                last = b
            }
            last = max(last, times.max() ?? 0)
        }
        guard !gaps.isEmpty, seconds > 0 else { return nil }
        let total = gaps.reduce(0,+)
        return (1000 * Double(gaps.count)/total, gaps.sorted()[Int(ceil(Double(gaps.count)*0.95))-1], total/1000/seconds)
    }

    func comparison(with other: Self) throws -> String {
        guard let conditions, conditions == other.conditions else { throw Issue("场景、应用版本、分辨率、窗口状态、实例数或时长不匹配，或缺少 Android 数据") }
        guard abs(seconds-other.seconds) <= max(1,Double(conditions.seconds)*0.05),
              let a = frames, let b = other.frames, (0.8...1.2).contains(a.coverage),
              (0.8...1.2).contains(b.coverage), abs(a.fps-b.fps) <= 1 else {
            throw Issue("有效帧覆盖不足、时间异常或帧率差超过 1 FPS，不作 CPU 对比")
        }
        return String(format: "第一组减第二组，CPU 差 %+.1f 个百分点，FPS 差 %+.2f", cpu-other.cpu, a.fps-b.fps)
    }

    var peakPressure: HostPressure? { points.compactMap(\.pressure).max { $0.rawValue < $1.rawValue } }
    var minimumAvailable: Int? { points.compactMap(\.availableMiB).min() }

    var report: String {
        func fmt(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "—" }
        func delta(_ key: KeyPath<HostDetails,Double?>) -> String {
            guard let a = points.first?.host[keyPath: key], let b = points.last?.host[keyPath: key] else { return "—" }
            return fmt(b-a)
        }
        func counter(_ key: KeyPath<HostDetails, Int32?>) -> String {
            guard let a = points.first?.host[keyPath: key], let b = points.last?.host[keyPath: key],
                  b >= a else { return "—" }
            return String(Int64(b) - Int64(a))
        }
        var totals = [UInt64:Double]()
        var names = [UInt64:String]()
        for (a,b) in zip(points,points.dropFirst()) {
            var previous = [UInt64:UInt64]()
            for t in a.host.threads { previous[t.id] = t.nanoseconds }
            for t in b.host.threads {
                guard let before = previous[t.id], t.nanoseconds >= before else { continue }
                totals[t.id, default: 0] += Double(t.nanoseconds-before)/1e7
                names[t.id] = t.name.isEmpty ? "未命名" : t.name
            }
        }
        let ranked = totals.sorted { $0.value > $1.value }
        let topTime = ranked.prefix(4).reduce(0.0) { $0 + $1.value }
        let share = cpu > 0 && seconds > 0 && topTime > 0 ? topTime * 100 / (cpu * seconds) : nil
        let top = ranked.prefix(10).map {
            "- \(names[$0.key] ?? "—") · \($0.key) · \(fmt($0.value/max(seconds,0.001)))%"
        }
        let context = conditions.map { "\($0.app) \($0.version) · \($0.resolution) · \($0.scene) · \($0.state) · \($0.instances) 开" } ?? "仅宿主采样，未控制游戏场景和帧率，不作性能对比"
        let trialNote = trial.map { " · \($0.controls.device) · \($0.cores) 核 · \($0.controls.memoryMB) MB · 设置 \($0.controls.refresh) Hz" } ?? ""
        let f = frames
        let memory = points.dropFirst().map(\.footprintGiB)
        let rss = points.dropFirst().compactMap(\.residentGiB)
        let meanRSS = rss.isEmpty ? nil : rss.reduce(0,+) / Double(rss.count)
        return """
        ## \(process) · PID \(pid) · \(date)

        \(context)\(trialNote)

        - \(fmt(seconds)) 秒，CPU 均值 \(fmt(cpu))%，区间峰值 \(fmt(points.map(\.cpu).max()))%，超过 200% 共 \(points.filter { $0.cpu > 200 }.count) 次
        - 区间 CPU P95 \(fmt(cpuP95))%，最忙四个线程占进程 CPU \(fmt(share))%
        - 进程计数增量，缺页 \(counter(\.faults))，页入 \(counter(\.pageins))，上下文切换 \(counter(\.switches))
        - 显示刷新率 \(fmt(points.compactMap(\.displayHz).last)) Hz，实际 FPS \(fmt(f?.fps))，P95 \(fmt(f?.p95)) ms，帧覆盖率 \(fmt(f.map { $0.coverage*100 }))%
        - 平均账面内存 \(fmt(memory.reduce(0,+)/Double(max(memory.count,1)))) GiB，整机压缩变化 \(delta(\.compressedMiB)) MiB，交换变化 \(delta(\.swapMiB)) MiB
        - 驻留内存 RSS 平均 \(fmt(meanRSS)) GiB，峰值 \(fmt(points.compactMap(\.residentGiB).max())) GiB，整机最高内存压力 \(peakPressure?.label ?? "—")
        - Android 可用内存最低 \(minimumAvailable.map(String.init) ?? "—") MiB，可见总量 \(points.compactMap(\.totalMiB).last.map(String.init) ?? "—") MiB

        ### 线程平均 CPU（按相邻样本的累计时间差估算）

        \(top.isEmpty ? "无可用线程" : top.joined(separator: "\n"))
        """
    }
}

public enum Benchmark {
    static func localPort(_ serial: String) -> UInt16? {
        let fields = serial.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, ["127.0.0.1","localhost"].contains(fields[0]),
              let port = UInt16(fields[1]), port > 0 else { return nil }
        return port
    }

    public static func listenerPorts(_ pid: Int32) -> Set<UInt16> {
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 4096)
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = Int32(fds.count * stride)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, capacity)
        var ports = Set<UInt16>()
        for fd in fds.prefix(max(0, Int(bytes)/stride)) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout.size(ofValue: socket))
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            if tcp.tcpsi_state == TSI_S_LISTEN {
                ports.insert(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            }
        }
        return ports
    }

    public static func processes() -> [Int32:String] {
        var ids = [Int32](repeating: 0, count: 16384)
        let capacity = Int32(ids.count*4)
        let count = proc_listallpids(&ids, capacity)
        var result = [Int32:String]()
        for pid in ids.prefix(max(0,Int(count))) {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid,&path,4096) > 0 else { continue }
            let name = URL(fileURLWithPath: String(cString: path)).lastPathComponent
            if name == "qemu-system-aarch64" { result[pid] = name }
        }
        return result
    }

    private static func read(_ url: URL) throws -> BenchRun {
        try JSONDecoder().decode(BenchRun.self, from: Data(contentsOf: url))
    }

    public static func report(_ urls: [URL]) throws -> String {
        try urls.map { try read($0).report }.joined(separator: "\n\n")
    }

    public static func coreReport(_ urls: [URL]) throws -> String {
        try BenchRun.coreReport(urls.map(read))
    }

    public static func trialReport(_ urls: [URL], experiment: TrialExperiment) throws -> String {
        try experiment.report(urls.map(read))
    }

    public static func compare(_ first: URL, _ second: URL) throws -> String {
        let a = try read(first), b = try read(second)
        return try a.comparison(with: b) + "\n\n" + a.report + "\n\n" + b.report
    }

    public static func record(seconds: Int, pid: Int32? = nil, serial: String? = nil,
                              scene: String = "", state: String = "", instances: Int = 1, coreTrial: Bool = false) throws -> URL {
        let targets = processes().filter { pid == nil || $0.key == pid }
        guard !targets.isEmpty, (5...3600).contains(seconds) else { throw Issue("未找到模拟器进程或采样时长超出 5～3600 秒") }
        var trial: CoreTrial?
        if coreTrial {
            guard let pid, targets[pid] == "qemu-system-aarch64", serial != nil, seconds >= 60 else {
                throw Issue("对照实验需要指定青屿进程和 ADB 设备，时长至少 60 秒")
            }
        }
        let sdk = Android(root: Android.standard)
        var priorGuest: GuestSample?
        func guest() throws -> GuestSample? {
            guard let serial else { return nil }
            priorGuest = try sdk.guestSample(target: ["-s", serial], readVolume: false, previous: priorGuest)
            return priorGuest
        }
        func conditions() throws -> Conditions? {
            guard let serial else { return nil }
            guard let pid else { throw Issue("缺少目标进程") }
            if let port = localPort(serial) {
                guard listenerPorts(pid).contains(port) else {
                    throw Issue("目标进程未监听指定的本机 ADB 端口，请核对 PID 与端口")
                }
            }
            guard let app = try guest()?.app, Android.safePackage(app), instances > 0,
                  !scene.isEmpty, ["空载","前台","后台可见","遮挡","最小化"].contains(state) else { throw Issue("缺少前台应用或场景参数无效") }
            let target = ["-s",serial,"shell"]
            if targets[pid] == "qemu-system-aarch64" {
                let name = try sdk.adb(target + ["getprop ro.boot.qemu.avd_name"])
                let device = Device(name: name, serial: serial, ready: true)
                guard !name.isEmpty, sdk.hostSample(device, gpu: nil)?.pid == pid else {
                    throw Issue("青屿 PID 与 ADB 设备不匹配")
                }
                if coreTrial {
                    let reading = try CoreTrial.read(sdk: sdk, device: device, app: app)
                    guard trial == nil || reading == trial else { throw Issue("核数或控制变量在采样期间发生变化") }
                    trial = reading
                }
            }
            let version = try sdk.adb(target + ["dumpsys package \(app) | grep -m1 'versionCode=' | awk '{print $1}'"])
            let resolution = try sdk.adb(target + ["wm size | tail -1 | awk '{print $NF}'"])
            guard version.hasPrefix("versionCode="), resolution.contains("x") else { throw Issue("无法确认版本或分辨率") }
            return Conditions(app: app, version: version, resolution: resolution, scene: scene,
                              state: state, instances: instances, seconds: seconds)
        }
        let context = try conditions()
        let date = ISO8601DateFormatter().string(from: Date())
        var runs = [Int32:BenchRun]()
        var initial = [Int32:HostSample](), previous = [Int32:HostSample]()
        for (id,name) in targets { runs[id] = BenchRun(process: name, pid: id, date: date, conditions: context, trial: trial) }
        var deadline = ProcessInfo.processInfo.systemUptime
        repeat {
            let g = try guest()
            guard g?.app == context?.app else { throw Issue("前台应用改变，采样中止") }
            for id in targets.keys {
                guard let h = Android.hostSample(pid: id) else { throw Issue("无法读取 PID \(id)") }
                if initial[id] == nil { initial[id] = h }
                guard let first = initial[id], h.start == first.start else { throw Issue("进程已重启") }
                runs[id]?.points.append(BenchPoint(elapsed: h.seconds-first.seconds, cpu: h.cpu(since: previous[id]) ?? 0,
                    footprintGiB: h.memory, host: HostDetails(id), app: g?.app, timestamps: g?.frames?.timestamps ?? [],
                    residentGiB: h.residentGiB, displayHz: g?.frames?.displayHz, pressure: h.pressure, availableMiB: g?.availableMiB,
                    totalMiB: g.flatMap { $0.totalMemoryMB > 0 ? $0.totalMemoryMB : nil }))
                previous[id] = h
            }
            if runs.values.allSatisfy({ $0.seconds >= Double(seconds) }) { break }
            deadline += 1
            let now = ProcessInfo.processInfo.systemUptime
            deadline = max(deadline, now + 0.05)
            Thread.sleep(forTimeInterval: deadline - now)
        } while true
        guard try conditions() == context else { throw Issue("分辨率或版本发生变化") }
        let dir = URL(fileURLWithPath: ".diagnostics", isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var reports = [String]()
        for run in runs.values.sorted(by: { $0.pid < $1.pid }) {
            try JSONEncoder().encode(run).write(to: dir.appendingPathComponent("\(run.pid).json"), options: .atomic)
            reports.append(run.report)
        }
        try reports.joined(separator: "\n\n").write(to: dir.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        return dir
    }
}
