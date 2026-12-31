import Foundation

// Keep the experimental metadata separate so ordinary v0.3.6 recordings stay readable.
struct CoreTrial: Codable, Equatable {
    struct Controls: Codable, Equatable {
        let device, gpu, features, driver: String
        let memoryMB, dpi, refresh: Int
    }
    let cores: Int
    let controls: Controls

    static func read(sdk: Android, device: Device, app: String, store: AVDStore = .standard) throws -> Self {
        let directory = try store.directory(device.name)
        let hardware = try AVDStore.standard.values(directory.appendingPathComponent("hardware-qemu.ini"))
        let launch = try String(contentsOf: directory.appendingPathComponent("emu-launch-params.txt"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
        func flag(_ key: String) -> String? {
            guard let i = launch.lastIndex(of: key), i+1 < launch.count else { return nil }
            return launch[i+1]
        }
        let output = try sdk.adb(device.target + ["shell", "cat /sys/devices/system/cpu/online; wm density | tail -1"])
        let lines = output.split(whereSeparator: \.isNewline)
        guard let cores = flag("-cores").flatMap(Int.init), [2,4].contains(cores),
              lines.count == 2, lines[0] == "0-\(cores-1)",
              let dpi = lines[1].split(whereSeparator: \.isWhitespace).last.flatMap({ Int($0) }),
              let memory = (flag("-m") ?? flag("-memory")).flatMap(Int.init),
              let refresh = (flag("-vsync-rate") ?? hardware["hw.lcd.vsync"]).flatMap(Int.init),
              let gpu = hardware["hw.gpu.mode"], let features = flag("-feature") else {
            throw Issue("无法确认核数或控制变量，请使用青屿配置 2 或 4 核并冷启动，确认全部核心在线。")
        }
        let driver = try sdk.gameDrivers(on: device)[app] ?? .system
        return Self(cores: cores, controls: Controls(device: device.name, gpu: gpu, features: features,
            driver: driver.rawValue, memoryMB: memory, dpi: dpi, refresh: refresh))
    }
}

extension BenchRun {
    var cpuP95: Double? {
        let intervals = points.dropFirst().map(\.cpu).sorted()
        return intervals.isEmpty ? nil : intervals[Int(ceil(Double(intervals.count) * 0.95)) - 1]
    }

    var switchRate: Double? {
        guard let a = points.first?.host.switches, let b = points.last?.host.switches, b >= a,
              seconds > 0 else { return nil }
        return Double(Int64(b)-Int64(a))/seconds
    }

    static func coreReport(_ runs: [BenchRun]) throws -> String {
        guard runs.count == 3, runs.compactMap({ $0.trial?.cores }) == [4,2,4],
              let controls = runs[0].trial?.controls, let conditions = runs[0].conditions,
              runs.allSatisfy({ $0.process == "qemu-system-aarch64" && $0.trial?.controls == controls &&
                  $0.conditions == conditions && $0.seconds >= 60 && abs($0.seconds-Double(conditions.seconds)) <= 2 }) else {
            throw Issue("需要同一青屿设备按 4→2→4 核录制，每轮至少 60 秒，除核数外的设置与场景须一致。")
        }
        let dates = runs.compactMap { ISO8601DateFormatter().date(from: $0.date) }
        guard dates.count == 3, dates[1].timeIntervalSince(dates[0]) >= runs[0].seconds,
              dates[2].timeIntervalSince(dates[1]) >= runs[1].seconds else {
            throw Issue("三轮采样时间重叠或顺序错误，请使用独立录制的三份数据。")
        }
        for i in runs.indices {
            _ = try runs[i].comparison(with: runs[(i+1)%3])
        }
        let base = (runs[0].cpu+runs[2].cpu)/2
        guard base > 0, abs(runs[0].cpu-runs[2].cpu)/base <= 0.10 else {
            throw Issue("两轮 4 核平均 CPU 相差超过均值的 10% 或基线无效，请复核场景与并发负载。")
        }
        func fmt(_ x: Double?) -> String { x.map { String(format: "%.2f", $0) } ?? "—" }
        var rows = [String]()
        for (i,r) in runs.enumerated() {
            let f = r.frames
            rows.append("| \(["4 核初测","2 核","4 核复测"][i]) | \(fmt(r.cpu)) | \(fmt(r.cpuP95)) | \(fmt(r.switchRate)) | \(fmt(f?.fps)) | \(fmt(f?.p95)) |")
        }
        let times = runs.compactMap { $0.frames?.p95 }
        guard times.count == 3 else { throw Issue("缺少有效的帧时间") }
        let delta = times[1] - (times[0]+times[2])/2
        let caution = delta > 0 ? "2 核的 P95 帧时间上升，保留 4 核并检查卡顿。" : "仍需人工检查交互响应和画面质量。"
        return """
        # 青屿核数实验 · \(controls.device)

        \(conditions.app) · \(conditions.version) · \(conditions.scene) · \(conditions.state) · \(conditions.instances) 开
        \(conditions.resolution) · \(controls.dpi) DPI · \(controls.refresh) Hz · \(controls.memoryMB) MB · \(controls.gpu) · \(controls.driver)

        | 轮次 | CPU 均值 % | CPU P95 % | 上下文切换/秒 | FPS | 帧时间 P95 ms |
        |---|---:|---:|---:|---:|---:|
        \(rows.joined(separator: "\n"))

        2 核减去两轮 4 核的均值，CPU 差 \(fmt(runs[1].cpu-base)) 个百分点，P95 帧时间差 \(fmt(delta)) ms。
        \(caution) 本报告不会修改配置。
        """
    }
}
