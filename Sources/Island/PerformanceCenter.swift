import SwiftUI
import Charts
import Engine

private extension Observation {
    func value(_ metric: InstanceMetric) -> Double? {
        switch metric {
        case .cpu: return cpu
        case .footprint: return memory
        case .resident: return host?.residentGiB
        case .fps: return fps
        }
    }

    var issue: String? {
        if (cpu ?? 0) > 200 { return "CPU 超过 200%" }
        if host == nil { return "宿主采样中断" }
        if queriedGuest && guest == nil { return "Android 采样失败" }
        return warning
    }
}

struct PerformanceCenter: View {
    @ObservedObject var m: Model
    @State private var metric = InstanceMetric.cpu
    @State private var onlyIssues = false
    @State private var groupFilter = "__all__"
    @State private var detail: Device?
    private var machine: SystemReading? { m.systemHistory.last }
    private var delta: Double? { SystemReading.swapChange(m.systemHistory) }
    private var active: [Device] { m.ready }
    private var groupFiltered: [Device] {
        if groupFilter == "__all__" { return active }
        if groupFilter == "__ungrouped__" { return m.library.devices(in: nil, from: active) }
        return m.library.devices(in: groupFilter, from: active)
    }
    private var flagged: [Device] { groupFiltered.filter { issue($0) != nil } }
    private var displayed: [Device] { onlyIssues ? flagged : groupFiltered }
    private func issue(_ d: Device) -> String? {
        let history = m.history[d.name] ?? []
        if let current = history.last?.issue { return current }
        if history.suffix(6).contains(where: { $0.spikeRequested }) { return "近期 CPU 尖峰" }
        if let note = m.policyNotes[d.name], ["失败","拒绝","仍高于目标","跳过限帧"].contains(where: note.contains) {
            return "请检查后台策略"
        }
        return nil
    }
    private func tint(_ d: Device) -> Color {
        let colors: [Color] = [.teal, .indigo, .orange, .pink, .blue, .green, .purple, .brown]
        return colors[(active.firstIndex(of: d) ?? 0) % colors.count]
    }
    private var room: String {
        let estimate = Headroom.estimate(host: m.systemHistory.suffix(6).map(\.cpu),
            instances: active.map { (m.history[$0.name] ?? []).suffix(6).map(\.cpu) },
            cores: ProcessInfo.processInfo.activeProcessorCount, pressure: machine?.pressure, swapChange: delta, gpu: m.systemHistory.suffix(6).map(\.gpu))
        switch estimate {
        case .insufficient: return "CPU 余量待估算"
        case .gpuBusy: return "整机 GPU 负载偏高，建议暂缓新增实例"
        case .hold: return "建议暂缓新增实例"
        case .cpuOnly(let count): return "仅按 CPU 估算，余量约 \(count) 台"
        }
    }

    var body: some View {
        Group {
            if let detail, active.contains(detail) {
                VStack(alignment: .leading, spacing: 0) {
                    Button("返回多开性能中心", systemImage: "chevron.left") { self.detail = nil }
                        .buttonStyle(.link).padding(.leading,24).padding(.top,16)
                    PerformanceView(m: m, device: detail)
                }
            } else {
                overview
            }
        }
        .task { await m.sample() }
    }

    private var memorySummary: some View {
        let readings = displayed.map { m.history[$0.name]?.last }
        let overview = MemoryOverview(readings.map { ($0?.host, $0?.guest) })
        let lowest = overview.lowestAvailableMiB.map { "\($0) MiB" } ?? "—"
        return HStack(spacing: 16) {
            Label("管理器 " + metricValue(machine?.processMiB, " MiB", digits: 0), systemImage: "memorychip")
            Text("所选 \(overview.count) 台账面合计 " + metricValue(overview.footprintGiB, " GiB", digits: 2))
            Text("Android 最低可用 " + lowest + "（\(overview.sampledGuests)/\(overview.count) 台有读数）")
                .foregroundStyle((overview.lowestAvailableMiB ?? .max) < 256 ? Color.orange : Color.secondary)
        }
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .help("按当前筛选统计。实例账面内存可能包含共享资源，不能与 RSS、Android 内存相加。缺少进程读数时不显示合计。")
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "chart.xyaxis.line").font(.title2).foregroundStyle(.teal)
                Text("多开性能中心").font(.title2.bold())
                Text("\(active.count) 台在线").foregroundStyle(.secondary)
                if m.autoEnergyActive {
                    Label("高负载后台节能生效中", systemImage: "bolt.shield.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("调度与分组") { m.present(.scheduler) }
                if let date = machine?.id {
                    Text(date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                }
                Button("完成") { m.panel = nil }.keyboardShortcut(.cancelAction)
            }
            if m.launchQueue != nil {
                LaunchQueueBanner(m: m)
            }
            HStack(spacing: 10) {
                systemTile("整机 CPU", metricValue(machine?.cpu, "%"), .teal, \.cpu)
                systemTile("整机 GPU", metricValue(machine?.gpu, "%"), .indigo, \.gpu)
                systemTile("内存压力", machine?.pressure?.label ?? "—",
                           machine?.pressure?.advice == nil ? .teal : .orange, nil)
                systemTile("交换变化", metricValue(delta," MiB",digits: 0), .orange, \.swapMiB)
            }
            HStack {
                Label(machine?.pressure?.advice ?? room, systemImage: "cpu")
                    .help("按最近最多 6 次采样中负载最高实例的平均 CPU 估算，整机预留 20%。不代表内存、GPU 或实际稳定容量。")
                Spacer()
                Text("整机 100% · 实例每核 100% · 内存 GiB").foregroundStyle(.secondary)
            }.font(.callout)
            Divider()
            HStack {
                Text("实例对比").font(.headline)
                Picker("趋势指标", selection: $metric) {
                    ForEach(InstanceMetric.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 250)
                if !m.library.groups.isEmpty {
                    Picker("分组", selection: $groupFilter) {
                        Text("全部分组").tag("__all__")
                        ForEach(m.library.groups) { g in Text(g.name).tag(g.id) }
                        Text("未分组").tag("__ungrouped__")
                    }.frame(width: 145)
                }
                Spacer()
                Toggle("仅看异常 (\(flagged.count))", isOn: $onlyIssues).toggleStyle(.checkbox)
            }
            memorySummary
            if displayed.isEmpty {
                ContentUnavailableView(onlyIssues ? "当前没有异常实例" : "暂无在线实例",
                    systemImage: onlyIssues ? "checkmark.circle" : "rectangle.on.rectangle",
                    description: Text(onlyIssues ? "取消筛选即可查看所有实例。" : "启动设备后，这里将显示各实例的性能趋势。"))
                    .frame(maxHeight: .infinity)
            } else {
                comparison
                columns
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(displayed) { device in
                            row(device)
                            Divider()
                        }
                    }
                }
            }
            Text("约每 5 秒采样，保留最近 120 次。后台帧率仅对本次运行生效，选择「跟随设置」可恢复。横线表示读数不可用。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(22).frame(width: 900, height: 605)
    }

    private func systemTile(_ title: String, _ value: String, _ color: Color,
                            _ key: KeyPath<SystemReading, Double?>?) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading,spacing: 6) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title2.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.72)
            }
            Spacer(minLength: 0)
            if let key {
                Chart(m.systemHistory) { s in
                    if let number = s[keyPath: key] {
                        LineMark(x: .value("时间",s.id), y: .value(title,number)).foregroundStyle(color)
                    }
                }.chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: .automatic(includesZero: false))
                    .frame(width: 64, height: 32)
            } else {
                Image(systemName: "memorychip").font(.title2).foregroundStyle(machine?.pressure == nil ? Color.secondary : color)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.075),in: RoundedRectangle(cornerRadius: 10))
    }

    private var comparison: some View {
        Chart {
            ForEach(displayed) { d in
                ForEach(m.history[d.name] ?? []) { sample in
                    if let number = sample.value(metric) {
                        LineMark(x: .value("时间", sample.id), y: .value(metric.unit, number),
                                 series: .value("实例", d.name)).foregroundStyle(tint(d))
                        PointMark(x: .value("时间", sample.id), y: .value(metric.unit, number))
                            .symbolSize(7).foregroundStyle(tint(d))
                    }
                }
            }
        }
        .chartYAxisLabel(metric.unit)
        .chartLegend(.hidden)
        .frame(height: 108)
        .overlay {
            if !displayed.contains(where: { d in (m.history[d.name] ?? []).contains { $0.value(metric) != nil } }) {
                Text("等待有效的\(metric.rawValue)采样").foregroundStyle(.secondary)
            }
        }
    }

    private var columns: some View {
        HStack(spacing: 10) {
            Text("实例 · 点击查看详情").frame(maxWidth: .infinity,alignment: .leading)
            Text("CPU").frame(width: 72,alignment: .trailing)
            Text("账面").frame(width: 60,alignment: .trailing)
            Text("RSS").frame(width: 58,alignment: .trailing)
            Text("FPS").frame(width: 54,alignment: .trailing)
            Text("窗口").frame(width: 100)
            Text("本次后台帧率").frame(width: 126)
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,8)
    }

    private func row(_ d: Device) -> some View {
        let sample = m.history[d.name]?.last
        let warning = issue(d)
        let note = m.policyNotes[d.name]
        let resolved = m.resolvedPolicy(d)
        let profile = resolved.profile
        let group = m.library.group(for: d.name)
        let setting = profile?.dynamicFPS == true ? "动态节能" : (profile?.backgroundFPS ?? 0) > 0 ? "\(profile?.backgroundFPS ?? 0) FPS" : "不限制"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button { detail = d } label: {
                    HStack(spacing: 8) {
                        Circle().fill(tint(d)).frame(width: 9,height: 9)
                        Text(d.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        if let group {
                            Text(group.name).font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
                Text(metricValue(sample?.cpu,"%")).frame(width: 72,alignment: .trailing)
                    .foregroundStyle((sample?.cpu ?? 0) > 200 ? Color.orange : .primary)
                Text(metricValue(sample?.memory,digits: 2)).frame(width: 60,alignment: .trailing)
                Text(metricValue(sample?.host?.residentGiB,digits: 2)).frame(width: 58,alignment: .trailing)
                Text(metricValue(sample?.fps)).frame(width: 54,alignment: .trailing)
                Text(m.windows[d.name]?.rawValue ?? "—").frame(width: 100)
                Picker("后台帧率", selection: Binding(get: { m.sessionModes[d.name] ?? .saved },
                    set: { m.setSessionMode($0, for: d) })) {
                    ForEach(SessionMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }.labelsHidden().frame(width: 126).disabled(m.busy || sample?.host == nil)
            }.monospacedDigit()
            HStack(spacing: 8) {
                if let warning {
                    Label(warning,systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                let origin = (note == nil ? resolved.source.map { " · " + $0 } : nil) ?? ""
                if let free = sample?.guest?.availableMiB {
                    Text("Android 可用 \(free) MiB")
                }
                Text("策略 " + setting + (profile?.muteInBackground == true ? " · 后台静音" : "") + origin)
                if let note { Text(note).lineLimit(1).truncationMode(.middle).help(note) }
            }.font(.caption).foregroundStyle(.secondary).padding(.leading,17)
        }.padding(.vertical, 9).padding(.horizontal,8)
    }
}
