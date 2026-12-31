import Foundation

public enum TrialExperiment {
    case memory, refresh

    func report(_ runs: [BenchRun]) throws -> String {
        guard runs.count == 3, let first = runs.first, let baseline = first.trial,
              let scenario = first.conditions, scenario.seconds >= 60 else {
            throw Issue("需要三份 trial-record 数据，每轮至少 60 秒。")
        }
        let reference = baseline.controls
        let dates = ISO8601DateFormatter()
        var previousEnd: Date?
        var rows = [String]()
        var totals = [Int]()
        var measuredFPS = [Double]()
        var missingControl = false
        var observedTotals = Set<Int>()
        func number(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "—" }

        for (i, run) in runs.enumerated() {
            guard run.process == "qemu-system-aarch64", run.conditions == scenario,
                  run.seconds >= 60, abs(run.seconds-Double(scenario.seconds)) <= 2,
                  let trial = run.trial, trial.cores == baseline.cores,
                  let date = dates.date(from: run.date), date >= (previousEnd ?? .distantPast) else {
                throw Issue("请核对采样时长、顺序、核数、场景、版本与窗口状态。")
            }
            previousEnd = date.addingTimeInterval(run.seconds)
            let c = trial.controls
            let expected = CoreTrial.Controls(device: reference.device, gpu: reference.gpu, features: reference.features,
                driver: reference.driver, memoryMB: self == .memory ? [2048,1792,1536][i] : reference.memoryMB,
                dpi: reference.dpi, refresh: self == .refresh ? [60,30,60][i] : reference.refresh)
            guard c == expected else {
                throw Issue(self == .memory ? "请按 2048→1792→1536 MB 录制，其余配置保持一致。" :
                                             "请按 60→30→60 Hz 录制，其余配置保持一致。")
            }
            guard let f = run.frames, (0.8...1.2).contains(f.coverage) else {
                throw Issue("第 \(i+1) 轮有效帧覆盖不足或异常，仍可用 report 查看单轮数据。")
            }
            measuredFPS.append(f.fps)
            let points = run.points
            let hz = points.compactMap(\.displayHz)
            let required = Int(ceil(0.8 * Double(points.count)))
            guard hz.allSatisfy({ abs($0-Double(c.refresh)) <= 1 }), self != .refresh || hz.count >= required else {
                throw Issue("第 \(i+1) 轮显示周期缺失或与设定不符，请核对冷启动后的实际刷新率。")
            }
            let android = Set(points.compactMap(\.totalMiB))
            if self == .refresh {
                observedTotals.formUnion(android)
                guard observedTotals.count <= 1 else { throw Issue("Android 可见内存总量变化，无法单独评估刷新率。") }
                if points.compactMap(\.totalMiB).count < required { missingControl = true }
            } else if hz.count < required {
                missingControl = true
            }
            let rss = points.compactMap(\.residentGiB)
            if self == .memory {
                guard android.count == 1, let total = android.first, total > 0,
                      points.compactMap(\.totalMiB).count >= required,
                      points.compactMap(\.availableMiB).count >= required, rss.count >= required else {
                    throw Issue("第 \(i+1) 轮内存采样缺失或 Android 总量变化，无法核实内存档位。")
                }
                totals.append(total)
            }
            let mean = points.dropFirst().reduce(0.0) { $0+$1.footprintGiB } / Double(points.count-1)
            let rate = hz.isEmpty ? nil : hz.reduce(0,+)/Double(hz.count)
            let totalText = android.count == 1 ? android.first.map(String.init) ?? "—" : "—"
            let available = run.minimumAvailable.map(String.init) ?? "—"
            rows.append("| \(c.memoryMB) | \(c.refresh) | \(number(rate)) | \(totalText) | \(available) | \(number(mean)) | \(number(rss.max())) | \(run.peakPressure?.label ?? "—") | \(number(run.cpu)) | \(number(f.fps)) | \(number(f.p95)) |")
        }
        if self == .memory && !(totals[0] > totals[1] && totals[1] > totals[2]) {
            throw Issue("Android 可见总量未随内存档位递减，请核实启动参数和冷启动状态。")
        }
        let spread = (measuredFPS.max() ?? 0) - (measuredFPS.min() ?? 0)
        let caution = spread > 1 ? "实际帧率相差超过 1 FPS，不按等帧率比较 CPU。" : "帧率相近，仍需核查场景和输入响应。"
        let drift = self == .refresh && abs(runs[0].cpu-runs[2].cpu) > 0.05*(runs[0].cpu+runs[2].cpu)
        return """
        # 青屿\(self == .memory ? "内存档位" : "显示刷新率")实验 · \(reference.device)

        \(scenario.app) · \(scenario.version) · \(scenario.scene) · \(scenario.state) · \(scenario.instances) 开 · 每轮 \(scenario.seconds) 秒
        \(baseline.cores) 核 · \(scenario.resolution) · \(reference.dpi) DPI · \(reference.gpu) · \(reference.driver)

        | 设置 MB | 设置 Hz | 实测 Hz | Android 总量 MiB | 最低可用 MiB | 平均账面 GiB | 峰值 RSS GiB | 最高压力 | 平均 CPU % | FPS | P95 ms |
        |---:|---:|---:|---:|---:|---:|---:|---|---:|---:|---:|
        \(rows.joined(separator: "\n"))

        \(drift ? "两轮 60 Hz 的 CPU 基线相差超过均值的 10%，请重测。" : caution)
        \(missingControl ? "部分控制变量读数不足，仅供排查。":"")短期采样无法确认长期稳定性。请另记冷启动耗时、加载失败、闪退和卡顿。
        """
    }
}
