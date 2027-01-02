import SwiftUI
import Engine

struct NameEditor: View {
    @ObservedObject var m: Model
    let panel: Panel
    @State private var name = ""
    @State private var template = ""
    @State private var size: Int?
    @State private var groupID = ""
    var selected: Profile {
        if template == "builtin:light" {
            var light = Profile.lightweight
            light.capacity = m.library.standard.capacity
            return light
        }
        return m.library.templates[template] ?? panel.initial ?? m.library.standard
    }
    var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var duplicate: Bool { m.devices.contains { $0.name.caseInsensitiveCompare(clean) == .orderedSame } }
    var body: some View {
        let config = selected
        VStack(alignment: .leading, spacing: 16) {
            Text(panel.kind.rawValue).font(.title2.bold())
            if let d = panel.devices.first { Text("源设备  ·  " + d.name).foregroundStyle(.secondary) }
            TextField("设备名称", text: $name).textFieldStyle(.roundedBorder)
            Text(duplicate ? "设备名已存在" : "用英文字母或数字开头，可含下划线和短横线，最长 48 个字符。")
                .font(.caption).foregroundStyle(duplicate ? Color.orange : .secondary)
            if panel.kind == .create {
                Picker("配置模板", selection: $template) {
                    Text(panel.initial == nil ? "新建默认值" : "沿用设备设置").tag("")
                    Text("多开轻量 · 30 Hz").tag("builtin:light")
                    ForEach(m.library.templates.keys.sorted(), id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: template) { _, _ in size = nil }
                StoragePicker(size: Binding(get: { size ?? config.capacity }, set: { size = $0 }))
                if !m.library.groups.isEmpty {
                    Picker("所属分组", selection: $groupID) {
                        Text("未分组").tag("")
                        ForEach(m.library.groups) { g in Text(g.name).tag(g.id) }
                    }
                }
                if panel.initial != nil { Text("创建空白设备，原设备不变。不会复制应用数据。").foregroundStyle(.secondary) }
                Text("Android 15  ·  ARM64  ·  " + config.summary).font(.callout).foregroundStyle(.secondary)
            } else if panel.kind == .copy {
                if !m.library.groups.isEmpty {
                    Picker("所属分组", selection: $groupID) {
                        Text("未分组").tag("")
                        ForEach(m.library.groups) { g in Text(g.name).tag(g.id) }
                    }
                }
                Label("请保持源设备关机。副本包含应用、账号登录状态和本地数据，不含快照。", systemImage: "lock.doc")
                    .fixedSize(horizontal: false, vertical: true)
                Text("同一 APFS 卷优先快速复制。副本独立写入，随修改占用更多空间。不支持时自动使用普通复制。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("同时更新 Android SDK 中的设备名称和青屿的配置。").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { m.panel = nil }.keyboardShortcut(.cancelAction)
                Button(panel.kind == .create ? "创建" : panel.kind.rawValue) {
                    var chosen = config
                    chosen.capacity = size ?? config.capacity
                    m.manage(panel.kind, source: panel.devices.first, name: clean, settings: chosen,
                             groupID: groupID.isEmpty ? nil : groupID)
                }.keyboardShortcut(.defaultAction).disabled(!Android.valid(clean) || duplicate)
            }
        }.padding(26).frame(width: 475)
        .onAppear {
            if let src = panel.devices.first { groupID = m.library.groupMap[src.name] ?? "" }
            if panel.kind == .rename { name = panel.devices.first?.name ?? ""; return }
            let prefix = String((panel.devices.first?.name ?? "Island").prefix(37))
            var n = 1
            repeat {
                name = prefix + (panel.kind == .copy ? "_copy_" : "_") + String(n)
                n += 1
            } while duplicate
        }
    }
}

struct GameEditor: View {
    @ObservedObject var m: Model
    let device: Device
    let package: String
    @State private var recommendation: Compatibility?
    @State private var status = "正在匹配兼容配置…"
    @State var selection: GameDriver
    init(m: Model, device: Device, package: String, initial: GameDriver) {
        self.m = m; self.device = device; self.package = package
        _selection = State(initialValue: initial)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("游戏配置").font(.title2.bold())
            Text(device.name + "  ·  " + package).foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 7) {
                    if let recommendation {
                        Text(recommendation.environment).font(.headline)
                        Text(recommendation.note).fixedSize(horizontal: false, vertical: true)
                        if let driver = recommendation.driver {
                            Button("选用推荐驱动") { selection = driver }
                            Text("硬件与刷新率仅供参考，可在设备设置中调整。").foregroundStyle(.secondary)
                        }
                    } else {
                        Text(status)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }.task {
                let engine = m.sdk, pkg = package, target = device
                do {
                    recommendation = try await Task.detached { try engine.compatibility(pkg, on: target) }.value
                } catch { status = "无法匹配兼容配置，请检查连接后重试。" }
            }
            Picker("图形驱动", selection: $selection) {
                ForEach(GameDriver.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if m.sdk.autoAnglePackages.contains(package) {
                Text("首次识别兼容预设内的应用时，支持 Vulkan 的设备会自动选用 Android ANGLE。手动应用「系统默认」或「原生 GLES」后，本设备将保留你的选择。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if selection == .angle && !m.profile(device).vulkan {
                Label("设备配置已关闭 Vulkan，建议先启用 Vulkan 并重启设备。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Text("仅更改此应用的驱动。遇到 ASTC 贴图缺失时可试用 Android ANGLE，部分游戏不支持原生 GLES。").foregroundStyle(.secondary)
            }
            Text("恢复默认或应用设置都会立即重启游戏，请先保存进度。")
            HStack {
                Button("恢复系统默认并重启") { apply(.system) }
                Spacer()
                Button("取消") { m.panel = nil }.keyboardShortcut(.cancelAction)
                Button("应用并重启游戏") { apply(selection) }.buttonStyle(.borderedProminent)
            }
        }.padding(26).frame(width: 510)
    }

    private func apply(_ driver: GameDriver) {
        guard !m.busy else { return }
        m.panel = nil
        m.execute("正在切换图形驱动…", success: "已设置 " + driver.label) {
            try $0.setDriver(driver, package: package, on: device)
            return nil
        }
    }
}

struct BatchManager: View {
    @ObservedObject var m: Model
    @State private var checked = Set<String>()
    @State private var confirm: Model.Operation?
    @State private var configure = false
    var selected: [Device] { m.devices.filter { checked.contains($0.name) && !$0.conflict } }
    var ready: [Device] { selected.filter(\.ready) }
    var off: [Device] { selected.filter { m.isOff($0) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("批量管理").font(.title2.bold())
                Text("已选 \(selected.count) 台").foregroundStyle(.secondary)
                Spacer()
                if !m.library.groups.isEmpty {
                    Menu("按分组勾选") {
                        ForEach(m.library.groups) { g in
                            Button(g.name) {
                                checked = Set(m.library.devices(in: g.id, from: m.devices).filter { !$0.conflict }.map(\.name))
                            }
                        }
                        Divider()
                        Button("未分组") {
                            checked = Set(m.library.devices(in: nil, from: m.devices).filter { !$0.conflict }.map(\.name))
                        }
                    }.fixedSize()
                }
                Button("全选") { checked = Set(m.devices.filter { !$0.conflict }.map(\.name)) }
                Button("清空") { checked = [] }
            }
            if m.launchQueue != nil {
                LaunchQueueBanner(m: m)
            }
            List(m.devices) { d in
                let group = m.library.group(for: d.name)
                HStack {
                    Toggle(d.name, isOn: Binding(get: { checked.contains(d.name) }, set: {
                        if $0 { checked.insert(d.name) } else { checked.remove(d.name) }
                    })).toggleStyle(.checkbox).disabled(d.conflict)
                    if let group {
                        Text(group.name).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.teal.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    Text(m.profile(d).summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(d.conflict ? "连接冲突" : d.ready ? "已就绪" : m.queueStatus(d) ?? (m.isOff(d) ? "已关机" : "启动中"))
                        .font(.callout).frame(width: 96, alignment: .trailing)
                        .foregroundStyle(d.ready ? Color.teal : m.isQueued(d) ? Color.orange : .secondary)
                }.padding(.vertical, 6)
            }.listStyle(.bordered)
            HStack {
                Button("错峰启动 (\(off.count))") { m.run(.start, on: off) }.disabled(off.isEmpty)
                Button("重启 (\(ready.count))") { confirm = .restart }.disabled(ready.isEmpty)
                Button("关机 (\(ready.count))") { confirm = .stop }.disabled(ready.isEmpty)
                Button("安装 APK") {
                    let targets = ready
                    m.panel = nil
                    Task { try? await Task.sleep(for: .milliseconds(300)); m.install(targets) }
                }.disabled(ready.isEmpty)
                Button("按字段配置") { configure = true }.disabled(selected.isEmpty)
                if !m.library.groups.isEmpty {
                    Menu("归入分组") {
                        ForEach(m.library.groups) { g in
                            Button(g.name) { m.assignGroup(g.id, to: selected) }
                        }
                        Divider()
                        Button("移出分组") { m.assignGroup(nil, to: selected) }
                    }.fixedSize().disabled(selected.isEmpty)
                }
                Spacer()
                Button("完成") { m.panel = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text("当前调度：" + m.library.schedule.summary)
                    .font(.caption).foregroundStyle(.secondary)
                Button("调度与分组设置…") { m.present(.scheduler) }
                    .buttonStyle(.link).font(.caption)
                Button("配置导入与导出…") { m.present(.configTransfer) }
                    .buttonStyle(.link).font(.caption)
                Spacer()
            }
        }.padding(24).frame(width: 700, height: 460)
        .sheet(isPresented: $configure) {
            BatchSettingsEditor(m: m, devices: selected)
        }
        .alert("确认执行批量操作？", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("取消", role: .cancel) {}
            if let op = confirm { Button(op.rawValue) { m.run(op, on: ready) } }
        } message: { Text(ready.map(\.name).joined(separator: "、") + " 将" + (confirm?.rawValue ?? "") + "，请先保存进度。") }
    }
}

