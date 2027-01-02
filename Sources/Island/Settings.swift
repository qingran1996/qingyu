import SwiftUI
import Engine

struct Panel: Identifiable {
    enum Kind: String {
        case input = "输入控制", media = "截图与录屏", shortcut = "创建快捷方式"
        case performance = "性能监控", center = "多开性能中心", scheduler = "智能资源调度"
        case create = "新建设备", rename = "重命名设备", copy = "复制设备"
        case settings = "设备设置", batchSettings = "批量配置", defaults = "默认设置", configTransfer = "配置导入与导出", deviceBackup = "完整设备备份", deviceRestore = "导入设备备份", batch = "批量管理", game = "游戏配置"
    }
    let id = UUID()
    let kind: Kind
    let devices: [Device]
    var package = ""
    var initial: Profile?
    var initialSection = 0
}

struct WorkspaceSheet: View {
    @ObservedObject var m: Model
    let panel: Panel
    var body: some View {
        switch panel.kind {
        case .settings, .defaults: SettingsEditor(m: m, panel: panel)
        case .batchSettings: BatchSettingsEditor(m: m, devices: panel.devices)
        case .configTransfer: ConfigurationTransferPanel(m: m)
        case .deviceBackup: DeviceBackupPanel(m: m, device: panel.devices.first)
        case .deviceRestore: DeviceRestorePanel(m: m)
        case .create, .copy, .rename: NameEditor(m: m, panel: panel)
        case .batch: BatchManager(m: m)
        case .center: PerformanceCenter(m: m)
        case .scheduler: SchedulerCenter(m: m)
        case .performance: if let d = panel.devices.first { PerformanceView(m: m, device: d) }
        case .input: if let d = panel.devices.first { PlayerInputPanel(m: m, device: m.panelDevice(d) ?? d) }
        case .media: if let d = panel.devices.first { MediaCapturePanel(m: m, device: m.panelDevice(d) ?? d) }
        case .shortcut:
            if let d = panel.devices.first {
                AppShortcutPanel(m: m, device: d, package: panel.package)
            }
        case .game:
            if let d = panel.devices.first {
                GameEditor(m: m, device: d, package: panel.package, initial: m.drivers[panel.package] ?? .system)
            }
        }
    }
}

struct SettingsEditor: View {
    @ObservedObject var m: Model
    let panel: Panel
    @Environment(\.dismiss) var dismiss
    @State var draft: Profile
    @State private var section = 0
    @State private var targetSize: Int?
    private var canInitialize: Bool {
        guard panel.devices.count == 1, let d = panel.devices.first else { return false }
        return m.isOff(d) && m.sdk.canInitializeStorage(d)
    }
    @State private var templateName = ""
    @State private var restart = false
    @State private var deleting: String?
    @State private var notice = ""
    var global: Bool { panel.kind == .defaults }
    var active: [Device] { panel.devices.filter(\.ready) }
    init(m: Model, panel: Panel) {
        self.m = m
        self.panel = panel
        _draft = State(initialValue: panel.devices.first.map { m.profile($0) } ?? m.library.standard)
        _section = State(initialValue: panel.initialSection)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(systemName: "slider.horizontal.3").font(.title).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 4) {
                    Text(panel.kind.rawValue).font(.title2.bold())
                    Text(global ? "用于以后创建的设备，现有实例保持不变" : panel.devices.map(\.name).joined(separator: "、"))
                        .lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer()
                Text(draft.summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }.padding(22)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 5) {
                    ForEach(Array(["性能", "显示", "图形渲染", "存储空间", "后台策略", "配置模板", "剪贴板"].enumerated()), id: \.offset) { i, title in
                        Button { section = i } label: {
                            Label(title, systemImage: ["cpu","display","square.3.layers.3d","internaldrive","moon","square.stack","doc.on.clipboard"][i])
                                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                .background(section == i ? Color.teal.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    Button(global ? "恢复推荐值" : "套用默认配置") {
                        draft = global ? Profile() : m.library.standard
                        targetSize = canInitialize ? draft.capacity : nil
                        notice = ""
                    }.buttonStyle(.link).padding(.bottom, 6)
                }.padding(12).frame(width: 164)
                Divider()
                Form {
                    if section == 0 { performance }
                    else if section == 1 { display }
                    else if section == 2 { graphics }
                    else if section == 3 { storage }
                    else if section == 4 { backgroundOptions }
                    else if section == 6 {
                        Section("文本传输") {
                            Toggle("允许与 Mac 双向传输剪贴板文本", isOn: Binding(
                                get: { draft.clipboardEnabled == true },
                                set: { draft.clipboardEnabled = $0 }))
                            Text("下次启动时开启需要令牌的本机模拟器控制接口。点击设备详情页的「剪贴板」选择方向，接收端原有内容会被替换。")
                            Text("仅在点击时读取纯文本，最多 1 MiB。关闭此选项后请重启设备以停止服务。")
                                .foregroundStyle(.secondary)
                        }
                    }
                    else { templates }
                }.formStyle(.grouped)
            }.frame(height: 430)
            Divider()
            HStack {
                if let issue = draft.validation {
                    Text(issue).foregroundStyle(.orange).font(.caption)
                } else {
                    Text(global ? "新建时也可选择模板" : section == 4 ? "后台策略保存后自动应用" : "保存后下次启动生效").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if !active.isEmpty {
                    Button("保存并重启") { restart = true }.disabled(draft.validation != nil)
                }
                Button(global ? "保存默认值" : "保存设置") {
                    if global { m.library.standard = draft; m.panel = nil; m.message = "已更新新建设备的默认设置" }
                    else { m.save(draft, for: panel.devices, restart: false, storage: canInitialize ? targetSize : nil) }
                }.keyboardShortcut(.defaultAction).disabled(draft.validation != nil)
            }.padding(18)
        }.frame(width: 745)
        .alert("保存并重启运行中的设备？", isPresented: $restart) {
            Button("取消", role: .cancel) {}
            Button("重启") { m.save(draft, for: panel.devices, restart: true) }
        } message: { Text(active.map(\.name).joined(separator: "、") + " 将关闭并重新启动，请先保存游戏进度。") }
        .alert("删除模板？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { if let deleting { m.library.templates[deleting] = nil } }
        } message: { Text("不会影响已经套用模板的实例。") }
    }

    @ViewBuilder var performance: some View {
        Section("性能预设") {
            HStack {
                ForEach(Profile.presets, id: \.0) { title, cpu, ram in
                    Button {
                        draft.cores = cpu; draft.memory = ram
                    } label: {
                        let ramLabel = ram % 1024 == 0 ? "\(ram / 1024) GB" : "\(ram) MB"
                        VStack(spacing: 6) {
                            Text(title).fontWeight(.medium)
                            Text("\(cpu) 核 · \(ramLabel)").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(draft.cores == cpu && draft.memory == ram ? Color.teal.opacity(0.18) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        Section {
            Stepper("CPU 核心数      \(draft.cores) 核", value: $draft.cores, in: 1...8)
            Stepper("运行内存          \(draft.memory) MB", value: $draft.memory, in: 1536...8192, step: 256)
            if draft.cores == 4 && draft.memory == 1792 {
                Text("适合轻负载多开。若 Android 可用内存持续低于 256 MiB，或游戏频繁重载，请改用推荐档或更高内存。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("轻量游戏优化（裁剪外设与 Google 后台）", isOn: $draft.slim)
        } footer: {
            Text("轻量优化会自动关闭摄像头、基带、传感器等冗余模拟线程，并停用非必要的后台服务（保留 WebView、输入法与 ANGLE），大幅降低 macOS 内存与线程占用。")
        }
    }

    @ViewBuilder var backgroundOptions: some View {
        Section("模拟器窗口离开前台时") {
            Picker("游戏目标帧率", selection: Binding(get: {
                draft.dynamicFPS == true ? -1 : (draft.backgroundFPS ?? 0)
            }, set: { value in
                draft.dynamicFPS = value == -1
                draft.backgroundFPS = max(0, value)
            })) {
                Text("不限制").tag(0)
                Text("30 FPS").tag(30)
                Text("15 FPS").tag(15)
                Text("动态节能").tag(-1)
            }.pickerStyle(.segmented)
            if draft.dynamicFPS == true {
                Text("后台可见 15 FPS · 完全遮挡 10 FPS · 最小化或隐藏 5 FPS")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Toggle("自动静音 Android 媒体", isOn: Binding(get: { draft.muteInBackground ?? false }, set: { draft.muteInBackground = $0 }))
        }
        Section {
            Text("青屿运行时约每 5 秒检测一次。切回模拟器时恢复媒体音量和标准游戏模式。不会调整 Mac 的音量。")
            Text("仅向支持自定义模式且无其他干预的游戏请求限帧。可在性能监控中核对实测帧率。")
            if draft.dynamicFPS == true {
                Text("动态节能需连续确认后台状态。识别最小化需要辅助功能权限，无法判断时解除限制。")
            }
        }.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder var storage: some View {
        if global {
            Section("新设备的 Android 内部存储") {
                StoragePicker(size: $draft.capacity)
                Text("默认 32 GB。虚拟磁盘按使用量增长，格式化后的容量会略小。已创建的设备保持原有容量。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else if panel.devices.count == 1, let d = panel.devices.first {
            DeviceStorageSection(m: m, device: d, draft: $draft, firstBootSize: $targetSize)
        } else {
            Section("存储容量保持独立") {
                Text("批量设置不会改变现有设备的存储容量。如需原地扩容请打开单台设备的设置面板。")
                ForEach(panel.devices) { d in
                    LabeledContent(d.name, value: m.profile(d).storageGB.map { "\($0) GB" } ?? "未知")
                }
            }
        }
    }

    @ViewBuilder var display: some View {
        Section("屏幕方向") {
            Picker("方向", selection: $draft.orientation) {
                ForEach(Orientation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text("使用工具栏左右旋转时，请选择自动旋转并重启设备。固定横屏或竖屏会锁定方向。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Picker("屏幕刷新率", selection: $draft.refresh) {
                Text("30 Hz").tag(30)
                Text("60 Hz").tag(60)
            }
            Picker("分辨率", selection: Binding(get: { "\(draft.longEdge)x\(draft.shortEdge)" }, set: { s in
                let parts = s.split(separator: "x").compactMap { Int($0) }
                if parts.count == 2 { draft.longEdge = parts[0]; draft.shortEdge = parts[1] }
            })) {
                let sizes = ["1280x720","1600x900","1920x1080","2400x1080","2560x1440"]
                ForEach(sizes, id: \.self) { Text($0.replacingOccurrences(of: "x", with: " × ")).tag($0) }
                let current = "\(draft.longEdge)x\(draft.shortEdge)"
                if !sizes.contains(current) { Text("自定义").tag(current) }
            }
            HStack {
                number("长边", $draft.longEdge)
                number("短边", $draft.shortEdge)
                number("DPI", $draft.dpi)
            }
        } footer: {
            Text("可直接编辑像素和 DPI。方向控制初始屏幕及系统旋转偏好，部分游戏会自行指定方向。")
        }
    }
    func number(_ title: String, _ value: Binding<Int>) -> some View {
        HStack {
            Text(title)
            TextField(title, text: Binding(get: { value.wrappedValue == 0 ? "" : String(value.wrappedValue) },
                set: { value.wrappedValue = Int($0.filter(\.isNumber).prefix(4)) ?? 0 }))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).labelsHidden()
        }
    }

    @ViewBuilder var graphics: some View {
        Section("模拟器渲染") {
            Picker("渲染引擎", selection: $draft.renderer) {
                ForEach(Renderer.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Toggle("向 Android 提供 Vulkan", isOn: $draft.vulkan)
            if !draft.vulkan && draft.renderer == .auto {
                Text("当前自动模式将使用 SwiftShader，避免硬件加速初始化失败。").font(.callout).foregroundStyle(.secondary)
            }
        }
        Section {
            Label(draft.vulkan ? "游戏驱动按应用独立保存" : "关闭 Vulkan 可能使 ANGLE 应用无法正常显示",
                  systemImage: draft.vulkan ? "gamecontroller" : "exclamationmark.triangle")
                .foregroundStyle(draft.vulkan ? Color.teal : .orange)
            Text("启用 ANGLE 请前往设备的应用列表，打开「游戏配置」。存在 ASTC 贴图兼容需求的应用建议使用自动渲染、Vulkan 和 Android ANGLE。软件渲染会增加 CPU 负担。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder var templates: some View {
        let name = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
        Section("内置模板") {
            HStack {
                VStack(alignment: .leading) {
                    Text("多开轻量")
                    Text("2 核 · 1792 MB · 1280 × 720 · 200 DPI · 30 Hz · 轻量优化").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("套用轻量模板") { draft = .lightweight; notice = "已载入多开轻量，请保存设置" }
            }
        }
        Section("将当前参数另存为模板") {
            HStack {
                TextField("模板名称", text: $templateName)
                Button("另存") {
                    var item = draft
                    if !global { item.capacity = m.library.standard.capacity }
                    m.library.templates[name] = item
                    templateName = ""
                    notice = "已保存「\(name)」"
                }.disabled(name.isEmpty || name.count > 32 || m.library.templates[name] != nil || draft.validation != nil)
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.teal).font(.caption) }
            if m.library.templates[name] != nil { Text("名称已存在，请使用新名称。").foregroundStyle(.orange) }
        }
        Section("我的模板") {
            if m.library.templates.isEmpty { Text("暂无模板。模板不包含应用、账号或数据。").foregroundStyle(.secondary) }
            ForEach(m.library.templates.keys.sorted(), id: \.self) { key in
                if let item = m.library.templates[key] {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(key)
                            Text(item.summary + " · \(item.capacity) GB").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("套用") { draft = item; notice = "已载入「\(key)」，请保存设置" }
                        Button { deleting = key } label: { Image(systemName: "trash") }.help("删除模板")
                    }
                }
            }
            HStack {
                Text("支持将模板、分组、默认设置与实例参数导出为 JSON 备份或跨机导入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("配置导入与导出…") { m.present(.configTransfer) }
            }
        }
    }
}

struct StoragePicker: View {
    @Binding var size: Int
    var body: some View {
        Picker("Android 存储", selection: $size) {
            if !Profile.sizes.contains(size) { Text("\(size) GB").tag(size) }
            ForEach(Profile.sizes, id: \.self) { Text("\($0) GB").tag($0) }
        }.pickerStyle(.segmented)
    }
}
