import SwiftUI
import Engine

struct LaunchQueueBanner: View {
    @ObservedObject var m: Model

    var body: some View {
        if let queue = m.launchQueue {
            HStack(spacing: 12) {
                icon(for: queue.phase)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(for: queue)).font(.callout.weight(.medium)).lineLimit(1)
                    Text(subtitle(for: queue)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                controls(for: queue)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(backgroundTint(for: queue.phase), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder private func icon(for phase: LaunchQueue.Phase) -> some View {
        switch phase {
        case .launching, .waitingGap:
            ProgressView().controlSize(.small)
        case .waitingLoad:
            Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.orange)
        case .paused:
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
        }
    }

    private func backgroundTint(for phase: LaunchQueue.Phase) -> Color {
        switch phase {
        case .launching, .waitingGap: return Color.teal.opacity(0.10)
        case .waitingLoad, .paused: return Color.orange.opacity(0.13)
        }
    }

    private func title(for queue: LaunchQueue) -> String {
        let done = queue.launched.count
        switch queue.phase {
        case .launching(let name):
            return "正在错峰启动 · \(name)（已完成 \(done)/\(queue.total) 台）"
        case .waitingGap(let next, let remaining):
            return "错峰等待 \(remaining) 秒后启动 \(next)（已启动 \(done)/\(queue.total) 台）"
        case .waitingLoad(_, let reason):
            return reason
        case .paused(_, let reason):
            return reason
        }
    }

    private func subtitle(for queue: LaunchQueue) -> String {
        let waiting = queue.pending.joined(separator: "、")
        return waiting.isEmpty ? "即将完成队列" : "待启动队列：" + waiting
    }

    @ViewBuilder private func controls(for queue: LaunchQueue) -> some View {
        switch queue.phase {
        case .launching:
            Button("取消后续") { m.cancelLaunchQueue() }.controlSize(.small)
                .disabled(queue.pending.count <= 1)
        case .waitingGap, .waitingLoad:
            Button("立即启动下一台") { m.skipLaunchWait() }.controlSize(.small)
            Button("暂停") { m.pauseLaunchQueue() }.controlSize(.small)
            Button("取消后续") { m.cancelLaunchQueue() }.controlSize(.small)
        case .paused:
            Button("重新检测并继续") { m.resumeLaunchQueue(forceNext: false) }
                .controlSize(.small).buttonStyle(.borderedProminent)
            Button("忽略保护启动下一台") { m.resumeLaunchQueue(forceNext: true) }.controlSize(.small)
            Button("取消队列") { m.cancelLaunchQueue() }.controlSize(.small)
        }
    }
}

struct SchedulerCenter: View {
    @ObservedObject var m: Model
    @State private var tab = 0
    @State private var draftSchedule: SchedulePolicy
    @State private var draftLayout: WindowLayoutMode
    @State private var newGroupName = ""
    @State private var renameGroupText = ""
    @State private var selectedGroupID: String?
    @State private var groupNotice = ""
    @State private var templateToApply = ""

    init(m: Model) {
        self.m = m
        _draftSchedule = State(initialValue: m.library.schedule)
        _draftLayout = State(initialValue: m.library.windowLayout)
        _selectedGroupID = State(initialValue: m.library.groups.first?.id)
    }

    private var machine: SystemReading? { m.systemHistory.last }
    private var guardCheck: LaunchDecision {
        LaunchGuard.evaluate(readings: m.systemHistory, policy: draftSchedule, retries: 0, maxRetries: 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.title).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("智能资源调度").font(.title2.bold())
                    Text(draftSchedule.summary + " · 布局「\(draftLayout.rawValue)」")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("功能页", selection: $tab) {
                    Text("错峰与负载保护").tag(0)
                    Text("实例分组与策略 (\(m.library.groups.count))").tag(1)
                    Text("多窗口排列").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 340)
            }.padding(20)
            if m.launchQueue != nil {
                LaunchQueueBanner(m: m).padding(.horizontal, 20).padding(.bottom, 12)
            }
            Divider()
            Group {
                if tab == 0 { protectionPane }
                else if tab == 1 { groupsPane }
                else { layoutPane }
            }.frame(height: 390)
            Divider()
            HStack {
                Text(footerHint).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成") {
                    m.updateSchedule(draftSchedule)
                    m.library.windowLayout = draftLayout
                    m.panel = nil
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.padding(16)
        }
        .frame(width: 760)
        .onChange(of: draftSchedule) { _, updated in m.updateSchedule(updated) }
        .onChange(of: draftLayout) { _, updated in m.library.windowLayout = updated }
        .onChange(of: selectedGroupID) { _, id in
            renameGroupText = m.library.groups.first(where: { $0.id == id })?.name ?? ""
            groupNotice = ""
        }
        .onAppear {
            renameGroupText = m.library.groups.first(where: { $0.id == selectedGroupID })?.name ?? ""
        }
    }

    private var footerHint: String {
        switch tab {
        case 0: return "设置实时保存。保护暂停不会强制关闭任何已运行实例，可随时手动继续或取消队列。"
        case 1: return "分组后台策略动态作用于在线成员，不覆盖已保存的单机硬件配置。"
        default: return "窗口自动排列支持多显示器坐标转换、最小化恢复及分组优先排序。"
        }
    }

    private var protectionPane: some View {
        Form {
            Section("批量错峰启动") {
                HStack {
                    Stepper("启动间隔      \(draftSchedule.staggerSeconds == 0 ? "连续发送（0 秒）" : "\(draftSchedule.staggerSeconds) 秒")",
                            value: $draftSchedule.staggerSeconds, in: SchedulePolicy.staggerRange)
                    Spacer()
                    ForEach([0, 5, 8, 15, 30], id: \.self) { sec in
                        Button(sec == 0 ? "0s" : "\(sec)s") { draftSchedule.staggerSeconds = sec }
                            .buttonStyle(.bordered)
                            .tint(draftSchedule.staggerSeconds == sec ? .teal : .secondary)
                            .controlSize(.small)
                    }
                }
                Text("多台实例同时冷启动会叠加 QEMU 初始化与磁盘读取峰值。建议保持 8～15 秒间隔，期间可实时查看监控或随时跳过等待。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("CPU、GPU 与内存压力保护") {
                Toggle("开启整机 CPU / GPU 高负载保护", isOn: $draftSchedule.protectLoad)
                if draftSchedule.protectLoad {
                    Stepper("整机 CPU 暂停阈值      \(draftSchedule.cpuLimit)%",
                            value: $draftSchedule.cpuLimit, in: SchedulePolicy.loadLimitRange, step: 5)
                    Stepper("整机 GPU 暂停阈值      \(draftSchedule.gpuLimit)%",
                            value: $draftSchedule.gpuLimit, in: SchedulePolicy.loadLimitRange, step: 5)
                }
                Toggle("内存压力偏高或交换激增时暂停新增启动", isOn: $draftSchedule.pauseOnMemoryPressure)
                if draftSchedule.pauseOnMemoryPressure {
                    Stepper("近期交换空间增长阈值      \(draftSchedule.swapLimitMiB) MiB",
                            value: $draftSchedule.swapLimitMiB, in: SchedulePolicy.swapLimitRange, step: 128)
                }
                Toggle("高负载时后台实例自动进入临时动态节能（优先保障前台响应）", isOn: $draftSchedule.autoBackgroundEnergy)
            }
            Section("当前整机调度评估") {
                HStack(spacing: 16) {
                    Text("CPU " + metricValue(machine?.cpu, "%"))
                    Text("GPU " + metricValue(machine?.gpu, "%"))
                    Text("内存压力 " + (machine?.pressure?.label ?? "—"))
                    Text("交换变化 " + metricValue(SystemReading.swapChange(m.systemHistory), " MiB", digits: 0))
                    Spacer()
                    switch guardCheck {
                    case .proceed:
                        Label("允许新增启动", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                    case .waitForLoad(let reason, _), .pause(let reason):
                        Label(reason, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).lineLimit(1).help(reason)
                    }
                }.font(.callout.monospacedDigit())
            }
        }.formStyle(.grouped)
    }

    private var groupsPane: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    TextField("新分组名称（如 主力组）", text: $newGroupName)
                        .textFieldStyle(.roundedBorder)
                    Button("新建") { createGroup() }
                        .disabled(DeviceGroup.cleanName(newGroupName) == nil)
                }
                if !groupNotice.isEmpty {
                    Text(groupNotice).font(.caption).foregroundStyle(.orange).lineLimit(2)
                }
                if m.library.groups.isEmpty {
                    ContentUnavailableView("暂无实例分组", systemImage: "folder.badge.plus",
                        description: Text("创建分组后可按组错峰启动、设置后台帧率与专属窗口排列。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedGroupID) {
                        ForEach(m.library.groups) { g in
                            let members = m.library.devices(in: g.id, from: m.devices)
                            let online = members.filter(\.ready).count
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(g.name).fontWeight(.medium).lineLimit(1)
                                    Text("\(online)/\(members.count) 台在线 · \(g.policySummary)")
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                            }.padding(.vertical, 3).tag(g.id)
                        }
                    }.listStyle(.bordered)
                }
            }.padding(14).frame(width: 255)
            Divider()
            if let id = selectedGroupID, let group = m.library.groups.first(where: { $0.id == id }) {
                groupDetail(group)
            } else {
                ContentUnavailableView("选择或创建分组", systemImage: "square.stack.3d.up",
                    description: Text("在左侧新建分组或点击已有分组以配置分组策略与成员。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func groupDetail(_ group: DeviceGroup) -> some View {
        let members = m.library.devices(in: group.id, from: m.devices)
        let offMembers = members.filter { m.isOff($0) && !$0.conflict }
        let readyMembers = members.filter(\.ready)
        return Form {
            Section("分组信息与快捷操作") {
                HStack {
                    TextField("分组名称", text: $renameGroupText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { commitRename(group) }
                    if renameGroupText.trimmingCharacters(in: .whitespacesAndNewlines) != group.name {
                        Button("改名") { commitRename(group) }
                            .disabled(DeviceGroup.cleanName(renameGroupText) == nil)
                    }
                    Button("启动本组 (\(offMembers.count))") { m.startGroup(group) }
                        .disabled(offMembers.isEmpty)
                    Button("排列窗口 (\(readyMembers.count))") { m.tileWindows(group: group) }
                        .disabled(readyMembers.isEmpty)
                    Button(role: .destructive) {
                        m.deleteGroup(id: group.id)
                        selectedGroupID = m.library.groups.first?.id
                    } label: { Image(systemName: "trash") }.help("删除分组（保留设备）")
                }
            }
            Section("分组策略") {
                Picker("后台目标帧率", selection: Binding(
                    get: { group.mode },
                    set: { val in var c = group; c.mode = val; try? m.updateGroup(c) }
                )) {
                    ForEach(SessionMode.allCases, id: \.self) { mode in
                        Text(mode.groupLabel).tag(mode)
                    }
                }
                Picker("后台媒体声音", selection: Binding(
                    get: { group.mute },
                    set: { val in var c = group; c.mute = val; try? m.updateGroup(c) }
                )) {
                    ForEach(GroupMutePolicy.allCases, id: \.self) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                HStack {
                    Toggle("自定义本组错峰间隔", isOn: Binding(
                        get: { group.staggerSeconds != nil },
                        set: { on in
                            var c = group
                            c.staggerSeconds = on ? draftSchedule.staggerSeconds : nil
                            try? m.updateGroup(c)
                        }
                    ))
                    if let sec = group.staggerSeconds {
                        Spacer()
                        Stepper("\(sec) 秒", value: Binding(
                            get: { sec },
                            set: { v in var c = group; c.staggerSeconds = v; try? m.updateGroup(c) }
                        ), in: SchedulePolicy.staggerRange)
                    }
                }
                Picker("本组窗口排列", selection: Binding(
                    get: { group.layout?.rawValue ?? "" },
                    set: { raw in
                        var c = group; c.layout = WindowLayoutMode(rawValue: raw)
                        try? m.updateGroup(c)
                    }
                )) {
                    Text("跟随全局（\(draftLayout.rawValue)）").tag("")
                    ForEach(WindowLayoutMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode.rawValue)
                    }
                }
                if !members.isEmpty {
                    HStack {
                        Picker("批量套用配置模板", selection: $templateToApply) {
                            Text("新建默认值").tag("__standard__")
                            Text("多开轻量 · 30 Hz").tag("__light__")
                            ForEach(m.library.templates.keys.sorted(), id: \.self) { Text($0).tag($0) }
                        }
                        Button("套用到本组 (\(members.count))") {
                            let chosen: Profile = {
                                if templateToApply == "__light__" { return .lightweight }
                                if let custom = m.library.templates[templateToApply] { return custom }
                                return m.library.standard
                            }()
                            m.save(chosen, for: members, restart: false, closePanel: false)
                            groupNotice = "已将模板写入分组「\(group.name)」的 \(members.count) 台设备"
                        }
                    }
                }
            }
            Section("组内设备成员（勾选归入本组）") {
                if m.devices.isEmpty {
                    Text("暂无虚拟设备").foregroundStyle(.secondary)
                } else {
                    ForEach(m.devices) { d in
                        let currentGroup = m.library.group(for: d.name)
                        Toggle(isOn: Binding(
                            get: { currentGroup?.id == group.id },
                            set: { checked in m.assignGroup(checked ? group.id : nil, to: [d]) }
                        )) {
                            HStack {
                                Text(d.name)
                                Spacer()
                                if let other = currentGroup, other.id != group.id {
                                    Text("当前属于「\(other.name)」").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(d.ready ? "在线" : "未启动").font(.caption)
                                        .foregroundStyle(d.ready ? Color.teal : .secondary)
                                }
                            }
                        }
                    }
                }
            }
        }.formStyle(.grouped)
        .onAppear {
            if templateToApply.isEmpty { templateToApply = "__light__" }
        }
    }

    private var layoutPane: some View {
        Form {
            Section("默认多窗口自动排列模式") {
                Picker("排列模式", selection: $draftLayout) {
                    ForEach(WindowLayoutMode.allCases, id: \.self) { mode in
                        Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                    }
                }.pickerStyle(.radioGroup)
            }
            Section("布局说明") {
                Text("• 智能网格：根据屏幕可用区域与各实例横竖屏宽高比，自动计算最优行列数并居中对齐，预留模拟器侧边工具栏空间。")
                Text("• 主副聚焦：将当前前台操作或选中的主实例置于左侧大窗口（约 60% 宽度），其余后台挂机实例在右侧整齐叠列。")
                Text("• 横向并排：单行横向并列排布，适合竖屏应用或超宽显示器。")
                Text("• 阶梯层叠：保持约 80% 可用高度的大画面并按阶梯错开，完整露出每台实例标题栏，适合 5 开以上快速点击切换。")
            }.font(.callout).foregroundStyle(.secondary)
            Section {
                HStack {
                    Text("当前在线实例：\(m.ready.count) 台")
                    Spacer()
                    Button("立即按「\(draftLayout.rawValue)」排列窗口") {
                        m.library.windowLayout = draftLayout
                        m.tileWindows(mode: draftLayout)
                    }.disabled(m.ready.isEmpty)
                }
            }
        }.formStyle(.grouped)
    }

    private func createGroup() {
        do {
            let created = try m.createGroup(name: newGroupName)
            newGroupName = ""
            groupNotice = ""
            selectedGroupID = created.id
            renameGroupText = created.name
        } catch {
            groupNotice = error.localizedDescription
        }
    }

    private func commitRename(_ group: DeviceGroup) {
        var copy = group
        copy.name = renameGroupText
        do {
            try m.updateGroup(copy)
            renameGroupText = m.library.groups.first(where: { $0.id == group.id })?.name ?? copy.name
            groupNotice = ""
        } catch {
            groupNotice = error.localizedDescription
        }
    }
}
