import SwiftUI
import Charts
import Engine

struct Observation: Identifiable {
    let id = Date()
    let host: HostSample?
    let guest: GuestSample?
    let cpu: Double?
    let queriedGuest: Bool
    let requestedTrace: Bool
    var processes: [String] = []
    var spikeRequested = false
    var diagnostic: URL?
    var diagnosticError: String?
    var memory: Double? { host?.memory }
    var fps: Double? { guest?.frames?.fps }
    var warning: String? {
        guard let guest else { return nil }
        if guest.storageWarning { return "存储不足，建议扩容" }
        if let available = guest.availableMiB, available < 256 { return "Android 可用内存低于 256 MiB" }
        return nil
    }
}

func metricValue(_ value: Double?, _ unit: String = "", digits: Int = 1) -> String {
    guard let value, value.isFinite else { return "—" }
    return String(format: "%.*f", digits, value) + unit
}

extension Model {
    func resolvedPolicy(_ d: Device) -> ResolvedPolicy {
        PolicyResolver.resolve(
            saved: library.profiles[d.name],
            session: sessionModes[d.name],
            group: library.group(for: d.name),
            autoEnergy: autoEnergyActive
        )
    }

    func policyProfile(_ d: Device) -> Profile? {
        resolvedPolicy(d).profile
    }

    func setSessionMode(_ mode: SessionMode, for d: Device) {
        guard ready.contains(d), !busy, !ending, history[d.name]?.last?.host != nil else { return }
        policyWrites[d.name]?.cancel()
        sessionModes[d.name] = mode == .saved ? nil : mode
        energyTrackers[d.name] = nil
        policyNotes[d.name] = "等待下一轮采样"
        if !sampling { Task { await sample() } }
    }

    func playerActivated(_ pid: pid_t) {
        activateInput(for: pid)
        guard let d = ready.first(where: { history[$0.name]?.last?.host?.pid == pid }) else { return }
        energyTrackers[d.name] = nil
        windows[d.name] = .foreground
        guard !ending, policyWrites[d.name] != nil || sdk.hasOverrides(d) else { return }
        policyWrites[d.name]?.cancel()
        let engine = sdk
        Task {
            let result = await Task.detached { Result { try engine.adjustBackground(d) } }.value
            guard !ending, ready.contains(d), engine.root == sdk.root,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            switch result {
            case .success: policyNotes[d.name] = "前台 · 已解除后台策略"
            case .failure(let error): policyNotes[d.name] = "前台恢复失败 · " + error.localizedDescription
            }
        }
    }

    private func applyWindowPolicy(_ d: Device, host: HostSample?, guest: GuestSample?, restarted: Bool) async {
        let sdk = sdk
        let resolved = resolvedPolicy(d)
        let profile = resolved.profile
        let dynamic = profile?.dynamicFPS == true
        if restarted || !dynamic { energyTrackers[d.name] = nil }
        let monitor = panel?.kind == .center
        let enabled = profile?.tracksWindow == true || sdk.hasOverrides(d)
        guard enabled || monitor else {
            policyNotes[d.name] = nil
            windows[d.name] = nil
            return
        }
        var visibility = PlayerVisibility.unknown
        if let host, dynamic || monitor {
            visibility = await Task.detached { PlayerWindows.visibility(pid: host.pid, name: d.name) }.value
        }
        guard !busy, !ending, ready.contains(d), self.sdk.root == sdk.root, policyProfile(d) == profile else { return }
        let active = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let host, active == host.pid { visibility = .foreground }
        windows[d.name] = visibility
        guard enabled else { policyNotes[d.name] = nil; return }
        // Opening the center must not change how fixed policies decide foreground/background.
        var state = PlayerVisibility.unknown
        if let host, let active, guest != nil {
            state = active == host.pid ? .foreground : (dynamic ? visibility : .visible)
        }
        let stable = dynamic ? energyTrackers[d.name, default: EnergyTracker()].update(
            state, now: ProcessInfo.processInfo.systemUptime) : state
        let mute = stable.target > 0 && profile?.muteInBackground == true
        let fps = dynamic ? energyTrackers[d.name, default: EnergyTracker()].dynamicRate(
            guest: guest, now: ProcessInfo.processInfo.systemUptime
        ) : (stable.target > 0 ? profile?.backgroundFPS ?? 0 : 0)
        var notes = dynamic ? [state.rawValue] : []
        if let source = resolved.source { notes.insert(source, at: 0) }
        if stable != state { notes.append("等待窗口状态稳定") }
        if dynamic, fps != stable.target { notes.append("\(stable.target) FPS 档实测偏高，改用 15 FPS") }
        if fps > 0 { notes.append("目标 \(fps) FPS") }
        if mute || fps > 0 || sdk.hasOverrides(d) {
            let job = Task.detached {
                try sdk.adjustBackground(d, guest: guest, mute: mute, fps: fps)
            }
            policyWrites[d.name] = job
            let result = await job.result
            policyWrites[d.name] = nil
            guard !job.isCancelled, !ending else { return }
            switch result {
            case .success(let note): if !note.isEmpty { notes.append(note) }
            case .failure(let error): notes.append(error.localizedDescription)
            }
            // A rate request may fail after mute has succeeded. Restore in both cases.
            if let host, (mute || fps > 0), NSWorkspace.shared.frontmostApplication?.processIdentifier == host.pid {
                energyTrackers[d.name] = nil
                do {
                    _ = try await Task.detached { try sdk.adjustBackground(d) }.value
                    notes = ["前台", "已解除后台策略"]
                } catch { notes = ["前台恢复失败", error.localizedDescription] }
            }
        }
        guard ready.contains(d), self.sdk.root == sdk.root else { return }
        policyNotes[d.name] = notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    func sample() async {
        guard !busy, !sampling, !ending, powerState == .awake else { return }
        let generation = powerGeneration
        sampling = true
        defer { sampling = false }
        let sdk = sdk, targets = ready
        let machine = SystemReading(previous: systemHistory.last)
        systemHistory = Array((systemHistory + [machine]).suffix(120))
        let nextAutoEnergy = LaunchGuard.shouldAutoSaveEnergy(
            readings: systemHistory, policy: library.schedule, currentlyActive: autoEnergyActive)
        if nextAutoEnergy != autoEnergyActive {
            autoEnergyActive = nextAutoEnergy
            for d in targets { energyTrackers[d.name] = nil }
        }
        let gpu = machine.gpu
        // Take all host readings before any device can delay the others with ADB.
        let readings = await Task.detached { targets.map { sdk.hostSample($0, gpu: gpu) } }.value
        guard generation == powerGeneration else { return }
        // Start every spike capture before waiting for any instance's ADB response.
        var spikes = [String: (guest: Task<GuestSample?, Never>, capture: Task<Result<URL, Error>, Never>)]()
        for (d, reading) in zip(targets, readings) {
            guard !busy, !ending, ready.contains(d), self.sdk.root == sdk.root,
                  let host = reading, let samples = history[d.name], let previous = samples.last?.host,
                  let cpu = host.cpu(since: previous),
                  SamplingPolicy.spike(cpu: cpu, elapsed: samples.last(where: { $0.spikeRequested })
                    .map { -$0.id.timeIntervalSinceNow } ?? .infinity) else { continue }
            let volume = library.profiles[d.name]?.muteInBackground == true
            let guest = Task.detached { try? sdk.guestSample(d, readVolume: volume) }
            let capture = Task.detached {
                do {
                    let url = try Diagnostics.capture(host, previous: previous, cpu: cpu, device: d.name)
                    try Diagnostics.saveGuest(await guest.value, in: url)
                    return Result<URL, Error>.success(url)
                } catch { return .failure(error) }
            }
            spikes[d.name] = (guest, capture)
        }
        for (d, host) in zip(targets, readings) {
            guard !busy, !ending, ready.contains(d), self.sdk.root == sdk.root else { continue }
            var samples = history[d.name] ?? []
            let previous = samples.last?.host
            if host == nil || previous?.start != host?.start || previous?.pid != host?.pid {
                sessionModes[d.name] = nil
                energyTrackers[d.name] = nil
                samples.removeAll()
            }
            let cpu = host?.cpu(since: samples.last?.host)
            let profile = policyProfile(d)
            let policy = profile?.tracksWindow == true || sdk.hasOverrides(d)
            let spike = spikes[d.name] != nil
            let trace = SamplingPolicy.capture(cpu: cpu, previous: samples.last?.cpu,
                elapsed: samples.last(where: { $0.requestedTrace }).map { -$0.id.timeIntervalSinceNow } ?? .infinity)
            let query = spike || SamplingPolicy.guest(selected: current == d || panel?.kind == .center, policy: policy,
                elapsed: samples.last(where: { $0.queriedGuest }).map { -$0.id.timeIntervalSinceNow } ?? .infinity)
            let guest: GuestSample?
            if let entry = spikes[d.name] {
                guest = await entry.guest.value
            } else if query {
                let previous = samples.last(where: { $0.queriedGuest })?.guest
                guest = await Task.detached {
                    try? sdk.guestSample(d, readVolume: profile?.muteInBackground == true, previous: previous)
                }.value
            } else { guest = nil }
            guard generation == powerGeneration, ready.contains(d), self.sdk.root == sdk.root, !ending else { continue }
            if let guest, let verified = await Task.detached(operation: { sdk.verifyExpandedGuest(d, guest: guest) }).value {
                let pkgText = verified.verifiedPackages.map { "，已核对 \($0) 个应用" } ?? ""
                message = "\(d.name) 扩容实机核验通过：Android 分区总量 " + metricValue(guest.storage, " GB") + pkgText
            }
            guard generation == powerGeneration else { return }
            let value = Observation(host: host, guest: guest?.historySample, cpu: cpu, queriedGuest: query, requestedTrace: trace, spikeRequested: spike)
            if let entry = spikes[d.name] {
                Task {
                    let result = await entry.capture.value
                    guard let index = history[d.name]?.firstIndex(where: { $0.id == value.id }) else { return }
                    switch result {
                    case .success(let url): history[d.name]?[index].diagnostic = url
                    case .failure(let error): history[d.name]?[index].diagnosticError = error.localizedDescription
                    }
                }
            }
            // A previous trace may have completed during the guest query.
            samples = history[d.name] ?? []
            if samples.last?.host?.start != host?.start || samples.last?.host?.pid != host?.pid { samples.removeAll() }
            samples.append(value)
            history[d.name] = Array(samples.suffix(120))
            guard !busy else { continue }
            if trace {
                Task {
                    let rows = await Task.detached { try? sdk.busyProcesses(d) }.value
                    guard let rows, !ending, ready.contains(d), self.sdk.root == sdk.root,
                          let index = history[d.name]?.firstIndex(where: { $0.id == value.id }) else { return }
                    history[d.name]?[index].processes = rows
                }
            }
            await applyWindowPolicy(d, host: host, guest: guest, restarted: samples.count == 1)
        }
    }
}

struct PerformanceView: View {
    @ObservedObject var m: Model
    let device: Device
    @State var chart = 0
    var samples: [Observation] { m.history[device.name] ?? [] }
    var latest: Observation? { samples.last }
    private func chartValue(_ sample: Observation) -> Double? {
        switch chart {
        case 0: return sample.memory
        case 1: return sample.host?.residentGiB
        case 2: return sample.guest?.availableMiB.map(Double.init)
        case 3: return sample.cpu
        case 4: return sample.host?.gpu
        default: return sample.fps
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("性能监控").font(.title2.bold())
                    Text(device.name + "  ·  " + (latest?.guest?.app ?? "等待前台应用")).foregroundStyle(.secondary)
                }
                Spacer()
                if let date = latest?.id { Text(date, style: .time).monospacedDigit().foregroundStyle(.secondary) }
                Button("完成") { m.panel = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                dataPoint("实例 CPU", metricValue(latest?.cpu, "%"))
                dataPoint("Mac 内存压力", latest?.host?.pressure?.label ?? "—")
                dataPoint("整机 GPU", metricValue(latest?.host?.gpu, "%", digits: 0))
                dataPoint("画面帧率", metricValue(latest?.fps, " FPS"))
            }
            HStack {
                dataPoint("账面内存", metricValue(latest?.memory, " GiB", digits: 2))
                dataPoint("驻留内存 RSS", metricValue(latest?.host?.residentGiB, " GiB", digits: 2))
                dataPoint("Android 可用", latest?.guest?.availableMiB.map { "\($0) MiB" } ?? "—")
                dataPoint("Android 已用", latest?.guest.flatMap { $0.availableMiB != nil && $0.totalMemoryMB > 0 ? "\($0.usedMemoryMB) MiB" : nil } ?? "—")
            }
            HStack {
                Text("近期趋势").font(.headline)
                Spacer()
                Picker("图表", selection: $chart) {
                    Text("账面 GiB").tag(0); Text("RSS GiB").tag(1); Text("可用 MiB").tag(2)
                    Text("CPU").tag(3); Text("整机 GPU").tag(4); Text("FPS").tag(5)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 480)
            }
            Chart(samples) { sample in
                if let number = chartValue(sample) {
                    LineMark(x: .value("时间", sample.id), y: .value("读数", number)).foregroundStyle(Color.teal)
                    PointMark(x: .value("时间", sample.id), y: .value("读数", number)).foregroundStyle(Color.teal).symbolSize(8)
                }
            }.frame(height: 118)
            HStack {
                dataPoint("平均帧时间", metricValue(latest?.guest?.frames?.ms, " ms"))
                dataPoint("P95 帧时间", metricValue(latest?.guest?.frames?.p95, " ms"))
                dataPoint("存储剩余 / 总量", latest?.guest.map { metricValue($0.free) + " / " + metricValue($0.storage," GB") } ?? "—")
            }
            if let event = samples.last(where: { $0.spikeRequested }) {
                HStack {
                    Text(event.id, style: .time)
                    Text("CPU 峰值 " + metricValue(event.cpu, "%"))
                    if let url = event.diagnostic {
                        Button("查看诊断文件") { NSWorkspace.shared.open(url) }
                    } else {
                        Text(event.diagnosticError ?? "正在采集线程和调用栈…").lineLimit(1)
                    }
                }.font(.caption).foregroundStyle(.orange)
            }
            if let spike = samples.last(where: { !$0.processes.isEmpty }) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(spike.id, style: .time)
                        Text("实例 CPU " + metricValue(spike.cpu, "%") + " · 触发后采集的安卓进程")
                    }.foregroundStyle(.orange)
                    Text(spike.processes.joined(separator: "  ·  ")).lineLimit(2).textSelection(.enabled)
                }.font(.caption)
            }
            if let note = m.policyNotes[device.name], !note.isEmpty {
                Label(note, systemImage: "moon").font(.callout).lineLimit(3).help(note)
            }
            if let advice = latest?.host?.pressure?.advice {
                Label(advice, systemImage: "memorychip").foregroundStyle(.orange)
            }
            if let warning = latest?.warning { Label(warning, systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
            if samples.count >= 10, let first = samples.first?.memory, let end = latest?.memory, end - first > 1 {
                Text("采样期间内存增加 " + metricValue(end-first, " GiB") + "，请关注持续增长趋势。").foregroundStyle(.orange)
            }
            Text("每核 100%。约每 5 秒采集实例 CPU，保留 120 次。未选中且无后台策略时，安卓指标约每 30 秒采集一次。账面内存与 RSS 口径不同，均可能包含共享资源，不能相加或按固定比例推算独占内存。缺少读数时显示 —。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(24).frame(width: 690)
    }
    func dataPoint(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit().weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
