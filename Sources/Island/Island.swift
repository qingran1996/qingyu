import SwiftUI
import Engine

@MainActor
final class IslandDelegate: NSObject, NSApplicationDelegate {
    weak var model: Model?
    private var earlyURLs = [URL]()

    func bind(_ target: Model) {
        model = target
        guard !earlyURLs.isEmpty else { return }
        let queued = earlyURLs
        earlyURLs.removeAll()
        for url in queued { target.handleOpenURL(url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let model {
                model.handleOpenURL(url)
            } else {
                earlyURLs.append(url)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Load the packaged artwork directly. Launch Services can still have
        // a generic icon cached for an earlier build at the same path.
        guard let url = Bundle.main.url(forResource: "Island", withExtension: "icns"),
              let image = NSImage(contentsOf: url), image.isValid else { return }
        NSApp.applicationIconImage = image
        NSApp.dockTile.display()
    }
}

@main struct IslandApp: App {
    @StateObject private var model = Model()
    @NSApplicationDelegateAdaptor(IslandDelegate.self) private var delegate

    var body: some Scene {
        Window("青屿 · Android", id: "main") {
            Dashboard(m: model)
                .frame(minWidth: 925, minHeight: 610)
                .tint(.teal)
                .onAppear { delegate.bind(model) }
                .onOpenURL { url in model.handleOpenURL(url) }
        }.defaultSize(width: 1010, height: 675)
        .commands { PlayerCommands(m: model) }
    }
}

struct Dashboard: View {
    @ObservedObject var m: Model
    @State private var titleDevice: Device?
    @State private var pendingDrop: FileDrop?
    @State private var targetingFiles = false
    @State private var showingLogs = false
    @State private var bulk = false
    @State private var screen: NSImage?
    @State private var restartDevice: Device?

    var body: some View {
        NavigationSplitView {
            List(selection: $m.selection) {
                if m.library.groups.isEmpty {
                    Section("虚拟设备 · \(m.ready.count) / \(m.devices.count) 在线") {
                        ForEach(m.devices) { d in sidebarRow(d) }
                    }
                } else {
                    ForEach(m.library.groups) { group in
                        let members = m.library.devices(in: group.id, from: m.devices)
                        let online = members.filter(\.ready).count
                        let off = members.filter { m.isOff($0) && !$0.conflict }
                        Section {
                            ForEach(members) { d in sidebarRow(d) }
                        } header: {
                            HStack(spacing: 6) {
                                Text("\(group.name) · \(online)/\(members.count)")
                                Spacer()
                                Menu {
                                    let editable = members.filter { !$0.conflict }
                                    Button("错峰启动本组 (\(off.count))") { m.startGroup(group) }
                                        .disabled(off.isEmpty)
                                    Button("按字段配置本组 (\(editable.count))…") { m.present(.batchSettings, editable) }
                                        .disabled(editable.isEmpty)
                                    Button("排列本组窗口 (\(online))") { m.tileWindows(group: group) }
                                        .disabled(online == 0)
                                    Button("关机本组 (\(online))") { m.run(.stop, on: members.filter(\.ready)) }
                                        .disabled(online == 0)
                                    Divider()
                                    Button("分组与调度设置…") { m.present(.scheduler) }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }.menuStyle(.borderlessButton).fixedSize()
                            }
                        }
                    }
                    let ungrouped = m.library.devices(in: nil, from: m.devices)
                    if !ungrouped.isEmpty {
                        Section("未分组 · \(ungrouped.filter(\.ready).count)/\(ungrouped.count)") {
                            ForEach(ungrouped) { d in sidebarRow(d) }
                        }
                    }
                }
            }.navigationSplitViewColumnWidth(min: 195, ideal: 225, max: 300)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 13) {
                    Button("新建设备", systemImage: "plus.circle", action: add)
                    Button("多开性能中心", systemImage: "chart.xyaxis.line") { m.present(.center) }
                    Button("智能调度与分组", systemImage: "gauge.with.dots.needle.33percent") { m.present(.scheduler) }
                    Button("批量管理", systemImage: "rectangle.stack") { m.present(.batch) }.disabled(m.devices.isEmpty)
                    if m.ready.count > 1 {
                        HStack(spacing: 8) {
                            Button("排列窗口", systemImage: m.library.windowLayout.icon) { m.tileWindows() }
                            Spacer()
                            Menu {
                                ForEach(WindowLayoutMode.allCases, id: \.self) { mode in
                                    Button {
                                        m.library.windowLayout = mode
                                        m.tileWindows(mode: mode)
                                    } label: {
                                        Label(mode.rawValue + (m.library.windowLayout == mode ? "（默认）" : ""),
                                              systemImage: mode.icon)
                                    }
                                }
                                if !m.library.groups.isEmpty {
                                    Divider()
                                    ForEach(m.library.groups) { g in
                                        let count = m.library.devices(in: g.id, from: m.ready).count
                                        if count > 0 {
                                            Button("仅排列「\(g.name)」(\(count))") { m.tileWindows(group: g) }
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "chevron.down.circle").foregroundStyle(.secondary)
                            }.menuStyle(.borderlessButton).fixedSize().help("切换多窗口排列模式")
                        }
                    }
                    Divider()
                    Button("默认设置与模板", systemImage: "slider.horizontal.3") { m.present(.defaults) }
                    Button("导入设备备份…", systemImage: "archivebox") { m.present(.deviceRestore) }.disabled(m.busy)
                    Button("配置导入与导出", systemImage: "arrow.up.arrow.down.square") { m.present(.configTransfer) }
                    Button("运行日志与诊断", systemImage: "doc.text.magnifyingglass") { showingLogs = true }
                    Button("运行环境", systemImage: "gearshape") { m.setup = true }
                }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        } detail: {
            VStack(spacing: 0) {
                if m.launchQueue != nil {
                    LaunchQueueBanner(m: m).padding(.horizontal, 20).padding(.top, 14)
                }
                if !m.launchNotices.isEmpty {
                    LaunchWarningBanner(m: m)
                }
                if let d = m.current { device(d) } else { welcome }
                Divider()
                HStack {
                    if m.busy { ProgressView().controlSize(.small) }
                    Text(m.message).lineLimit(2).help(m.message)
                    Spacer()
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await m.refresh(manual: true) } }
                        .keyboardShortcut("r").buttonStyle(.plain)
                }.font(.callout).foregroundStyle(.secondary).padding(14)
            }.navigationTitle(m.current.map { m.playerLabel($0) } ?? "青屿")
        }
        .disabled(m.busy || (m.powerState != .awake && !m.devices.isEmpty))
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            m.handleSleep()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            Task { await m.handleWake() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in m.endMonitoring() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { event in
            if let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                m.playerActivated(app.processIdentifier)
            }
        }
        .onDisappear { m.endMonitoring() }
        .task {
            m.ending = false
            var nextCleanup = Date.distantPast
            await m.refresh(manual: true)
            await m.sample()
            while !Task.isCancelled {
                if Date() >= nextCleanup {
                    nextCleanup = Date().addingTimeInterval(86400)
                    Task.detached(priority: .utility) { _ = try? InstanceLogs.standard.maintain() }
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
                await m.refresh()
                await m.sample()
            }
        }
        .onChange(of: m.selection) { _, _ in m.packages = []; m.appCatalogItems = [:]; Task { await m.loadApps() } }
        .sheet(isPresented: Binding(get: { screen != nil }, set: { if !$0 { screen = nil } })) {
            if let screen {
                VStack {
                    Image(nsImage: screen).resizable().scaledToFit().frame(maxWidth: 840, maxHeight: 500)
                    Button("关闭") { self.screen = nil }.keyboardShortcut(.cancelAction)
                }.padding()
            }
        }
        .sheet(item: $titleDevice) { PlayerTitleEditor(m: m, device: $0) }
        .sheet(item: $pendingDrop) { FileDropReview(m: m, drop: $0) }
        .sheet(item: $m.panel) { panel in WorkspaceSheet(m: m, panel: panel) }
        .alert("重启设备？", isPresented: Binding(get: { restartDevice != nil }, set: { if !$0 { restartDevice = nil } })) {
            Button("取消", role: .cancel) {}
            if let device = restartDevice {
                Button("重启") { m.run(.restart, on: [device]) }
            }
        } message: { Text("请先保存游戏进度。重启将应用已保存的设备设置。") }
        .sheet(isPresented: $showingLogs) { LogPanel(m) }
        .sheet(isPresented: $m.setup) { environment }
        .alert("操作提示", isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } })) {
            Button("好") { m.error = nil }
        } message: { Text(m.error ?? "") }
        .confirmationDialog("安装到所有已就绪的设备？", isPresented: $bulk, titleVisibility: .visible) {
            Button("选择 APK 并安装") { m.install(m.ready) }
        } message: { Text(m.ready.map(\.name).joined(separator: "、")) }
        .confirmationDialog(
            m.pendingShortcutPrompt.map { "实例「\(m.library.players[$0.deviceName]?.label(for: $0.deviceName) ?? $0.deviceName)」尚未启动" } ?? "实例尚未启动",
            isPresented: Binding(get: { m.pendingShortcutPrompt != nil }, set: { if !$0 { m.pendingShortcutPrompt = nil } }),
            titleVisibility: .visible
        ) {
            if let req = m.pendingShortcutPrompt {
                Button("启动实例并打开「\(req.appTitle)」") { m.confirmShortcutBoot(req, cold: false) }
                Button("冷启动并打开「\(req.appTitle)」") { m.confirmShortcutBoot(req, cold: true) }
                Button("仅定位到该实例", role: .cancel) { m.pendingShortcutPrompt = nil }
            }
        } message: {
            if let req = m.pendingShortcutPrompt {
                Text("目标实例开机就绪后，青屿会自动拉起「\(req.appTitle)」并切换到模拟器窗口。")
            }
        }
    }

    private func toolbarButton(_ device: Device) -> some View {
        let hidden = m.sdk.toolbarHidden(for: device)
        return Button(hidden ? "显示右侧工具栏" : "隐藏右侧工具栏",
                      systemImage: hidden ? "sidebar.right" : "eye.slash") {
            m.toggleToolbar(device, hidden: !hidden)
        }.disabled(device.conflict || m.busy)
    }

    @ViewBuilder func sidebarRow(_ d: Device) -> some View {
        HStack {
            Text(m.library.players[d.name]?.badge ?? "—")
                .font(.system(.callout, design: .rounded, weight: .bold)).monospacedDigit()
                .frame(minWidth: 28, minHeight: 28)
                .background(.teal.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(m.library.players[d.name]?.title ?? d.name).lineLimit(1).help(d.name)
                HStack(spacing: 5) {
                    Circle().fill(m.recordings[d.name] != nil ? Color.red : d.ready ? Color.green : m.isQueued(d) ? Color.orange : .secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(m.recordings[d.name] != nil ? "录屏中 · " + status(d) : status(d))
                        .font(.caption).foregroundStyle(m.recordings[d.name] != nil ? Color.red : .secondary)
                        .lineLimit(1)
                }
            }
            if d.ready && !d.conflict {
                Spacer(minLength: 0)
                Button { m.focusPlayer(d) } label: { Image(systemName: "macwindow.on.rectangle").frame(width: 22, height: 24) }
                    .buttonStyle(.borderless).help("切换到 " + m.playerLabel(d))
            }
        }.padding(.vertical, 6).tag(d.name)
        .contextMenu {
            Button("切换到模拟器窗口") { m.focusPlayer(d) }.disabled(!d.ready || d.conflict)
            Button("编辑实例标题…") { titleDevice = d }
            toolbarButton(d)
            Button("一键截图") { m.captureScreenshot(on: d) }.disabled(!d.ready || d.conflict || m.capturingMedia.contains(d.name))
            Button("截图与录屏…") { m.present(.media, [d]) }.disabled(!d.ready || d.conflict)
            Button("输入控制…") { m.present(.input, [d]) }.disabled(!d.ready || d.conflict)
            Button("设备设置") { m.present(.settings, [d]) }
            Button("存储扩容与快照…") { m.panel = Panel(kind: .settings, devices: [d], initialSection: 3) }
            Button("完整归档备份…") { m.present(.deviceBackup, [d]) }
            Menu("所属分组") {
                let assigned = m.library.groupMap[d.name]
                Button(assigned == nil ? "✓ 未分组" : "未分组") { m.assignGroup(nil, to: [d]) }
                if !m.library.groups.isEmpty {
                    Divider()
                    ForEach(m.library.groups) { g in
                        Button((assigned == g.id ? "✓ " : "") + g.name) { m.assignGroup(g.id, to: [d]) }
                    }
                }
                Divider()
                Button("管理分组与调度…") { m.present(.scheduler) }
            }
            if m.isQueued(d) {
                Button("移出启动队列") { m.removeQueued(d) }
            }
            Button("重命名") { m.present(.rename, [d]) }.disabled(!m.isOff(d))
            Button("复制设备") { m.present(.copy, [d]) }.disabled(!m.isOff(d))
        }
    }

    func status(_ d: Device) -> String {
        if d.conflict { return "设备连接冲突" }
        if m.launches[d.name]?.stopRequested == true { return "正在关机" }
        if d.ready { return d.serial ?? "运行中" }
        if m.launches[d.name]?.health.reachedReady == true { return "等待重新连接" }
        if let queued = m.queueStatus(d) { return queued }
        return d.serial != nil || m.starting[d.name] != nil ? "启动中" : "已关机"
    }

    func add() {
        guard m.canCreate else { m.setup = true; return }
        m.present(.create)
    }

    var welcome: some View {
        VStack(spacing: 18) {
            Image(systemName: "square.stack.3d.up.fill").font(.system(size: 56))
                .foregroundStyle(.linearGradient(colors: [.mint, .teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(m.canCreate ? "创建第一台 Android 设备" : "准备 Android 运行环境").font(.largeTitle.bold())
            Text(m.canCreate ? "每台设备都有独立的应用和存储空间。" : "配置 Android SDK 后，即可创建设备、安装 APK 和多开应用。")
                .foregroundStyle(.secondary)
            Button(m.canCreate ? "新建设备" : "配置运行环境", action: add).controlSize(.large).buttonStyle(.borderedProminent)
            Button("选择已有 SDK 目录") { m.selectSDK() }.buttonStyle(.link)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func device(_ d: Device) -> some View {
        let profile = m.profile(d)
        let pinned = m.library.favorites[d.name] ?? []
        let apps = m.packages.sorted { a, b in
            if pinned.contains(a) != pinned.contains(b) {
                return pinned.contains(a)
            }
            let cmp = m.appTitle(a).localizedStandardCompare(m.appTitle(b))
            return cmp == .orderedSame ? a < b : (cmp == .orderedAscending)
        }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Image(systemName: profile.width > profile.height ? "ipad.landscape" : "iphone.gen3")
                    .font(.system(size: 30)).foregroundStyle(.teal)
                    .frame(width: 60, height: 60).background(.teal.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading) {
                    HStack(spacing: 8) {
                        Text(m.playerLabel(d)).font(.title.bold()).lineLimit(1).help(d.name)
                        if let group = m.library.group(for: d.name) {
                            Button { m.present(.scheduler) } label: {
                                Text(group.name).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.teal.opacity(0.14), in: Capsule())
                            }.buttonStyle(.plain).help("所属分组 · 点击管理分组策略")
                        }
                    }
                    Text((m.library.players[d.name]?.title == nil ? "" : d.name + " · ") + status(d)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("设备设置", systemImage: "slider.horizontal.3") { m.present(.settings, [d]) }
                if d.conflict {
                    Text("操作已暂停").foregroundStyle(.orange)
                } else if d.serial != nil {
                    Button("重启", systemImage: "arrow.clockwise") { restartDevice = d }.disabled(!d.ready)
                    Button("关机", systemImage: "power") { m.run(.stop, on: [d]) }.disabled(!d.ready)
                } else if m.isQueued(d) {
                    Button("取消排队", systemImage: "xmark.circle") { m.removeQueued(d) }
                } else if m.isOff(d) {
                    Button("启动", systemImage: "play.fill") { m.boot(d) }.buttonStyle(.borderedProminent)
                    Button("冷启动") { m.boot(d, cold: true) }
                } else { ProgressView().controlSize(.small) }
            }.controlSize(.large)
            HStack(spacing: 0) {
                metric("CPU", "\(profile.cores) 核", "cpu")
                metric("内存", "\(profile.memory) MB", "memorychip")
                metric("存储", profile.storageGB.map { "\($0) GB" } ?? "—", "internaldrive")
                metric("分辨率", "\(profile.width) × \(profile.height)", "display")
                metric("密度", "\(profile.dpi) DPI", "viewfinder")
                metric("渲染", profile.effectiveRenderer.label, "square.3.layers.3d")
            }.padding(16).background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                if m.library.pending.contains(d.name) {
                    Label("配置待启动生效", systemImage: "clock").foregroundStyle(.orange)
                } else {
                    Text(m.library.profiles[d.name] == nil ? "使用 AVD 原始配置" : profile.orientation.rawValue + (profile.vulkan ? " · Vulkan 开启" : " · Vulkan 关闭") + (profile.slim ? " · 轻量游戏优化" : ""))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    let saved = m.library.windowMemory[d.name] != nil
                    let mini = m.miniWindows[d.name] != nil
                    let available = d.ready && !d.conflict
                    Button("切换到模拟器窗口", systemImage: "macwindow.on.rectangle") { m.focusPlayer(d) }.disabled(!available)
                    Button("编辑实例标题…", systemImage: "pencil") { titleDevice = d }
                    Divider()
                    Button(mini ? "退出迷你模式" : "进入迷你模式", systemImage: mini ? "arrow.up.left.and.arrow.down.right" : "pip.enter") {
                        m.changeWindow(d, action: .mini)
                    }.disabled(!available)
                    toolbarButton(d)
                    Button("窗口置顶", systemImage: "pin") { m.changeWindow(d, action: .pin(true)) }.disabled(!available)
                    Button("取消置顶", systemImage: "pin.slash") { m.changeWindow(d, action: .pin(false)) }.disabled(!available)
                    Divider()
                    Button(saved ? "更新记忆位置与尺寸" : "记住窗口位置与尺寸") {
                        m.rememberWindow(d, restore: false)
                    }.disabled(!available || mini)
                    Button("立即恢复窗口") { m.rememberWindow(d, restore: true) }
                        .disabled(!saved || !available || mini)
                    Divider()
                    Button("清除窗口记忆") { m.library.windowMemory[d.name] = nil }.disabled(!saved)
                } label: { Label(m.miniWindows[d.name] == nil ? "窗口" : "迷你", systemImage: "macwindow") }.fixedSize()
                    .help("记住后，通过青屿关机或重启时更新位置，下次启动自动恢复")
                Button("重命名", systemImage: "pencil") { m.present(.rename, [d]) }.disabled(!m.isOff(d) || m.sdk.manager == nil)
                Button("复制设备", systemImage: "plus.square.on.square") { m.present(.copy, [d]) }.disabled(!m.isOff(d))
                Button("完整备份", systemImage: "archivebox") { m.present(.deviceBackup, [d]) }.disabled(!m.isOff(d))
            }.font(.callout).help("关机后可重命名或复制设备")
            if d.ready {
                let latest = m.history[d.name]?.last
                HStack(spacing: 15) {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(.teal)
                    Text("CPU " + metricValue(latest?.cpu, "%"))
                    Text(metricValue(latest?.memory, " GiB", digits: 2)).help("进程账面内存")
                    if let advice = latest?.host?.pressure?.advice {
                        Image(systemName: "memorychip").foregroundStyle(.orange).help(advice).accessibilityLabel(advice)
                    }
                    Text(metricValue(latest?.fps, " FPS"))
                    if let guest = latest?.guest {
                        Text("剩余 " + metricValue(guest.free, " GB")).foregroundStyle(guest.storageWarning ? Color.orange : .secondary)
                    }
                    Spacer()
                    Button("性能监控") { m.present(.performance, [d]) }
                }.font(.callout.monospacedDigit())
            }
            Divider()
            HStack {
                Button("返回", systemImage: "chevron.left") { m.action(.back, d, "已返回") }
                Button("主页", systemImage: "house") { m.action(.home, d, "已返回主页") }
                Button("最近任务", systemImage: "rectangle.stack") { m.action(.recents, d, "已打开最近任务") }
                Spacer()
                Menu {
                    if profile.clipboardEnabled == true && !m.library.pending.contains(d.name) {
                        Button("Mac → Android") { m.transferClipboard(on: d, sending: true) }
                        Button("Android → Mac") { m.transferClipboard(on: d, sending: false) }
                        Divider()
                    } else if profile.clipboardEnabled == true {
                        Text("重启设备后生效")
                    }
                    Button("剪贴板设置…") {
                        m.panel = Panel(kind: .settings, devices: [d], initialSection: 6)
                    }
                } label: { Label("剪贴板", systemImage: "doc.on.clipboard") }
                    .fixedSize().disabled(d.conflict)
                Button("安装 APK", systemImage: "plus") { m.install([d]) }.buttonStyle(.borderedProminent)
                Menu {
                    Button("安装到全部运行中的设备（\(m.ready.count)）") { bulk = true }
                } label: { Image(systemName: "ellipsis") }.fixedSize().disabled(m.ready.count < 2)
            }.disabled(!d.ready)
            HStack {
                Text("已安装应用").font(.headline)
                if d.ready && !d.conflict {
                    Label(targetingFiles ? "松开发送到 " + d.name : "拖入 APK 安装或文件传输", systemImage: "tray.and.arrow.down")
                        .font(.callout).lineLimit(1).foregroundStyle(.teal)
                }
                Spacer()
                Button("输入控制", systemImage: "keyboard") { m.present(.input, [d]) }
                    .disabled(!d.ready || d.conflict)
                Button("一键截图", systemImage: "camera") { m.captureScreenshot(on: d) }
                    .disabled(!d.ready || d.conflict || m.capturingMedia.contains(d.name))
                    .help("截取当前实例画面并保存到 Mac")
                if m.recordings[d.name] != nil {
                    Button(m.recordingStopping.contains(d.name) ? "导出中…" : "停止录屏", systemImage: "stop.circle.fill") {
                        m.stopDeviceRecording(on: d)
                    }
                    .tint(.red)
                    .disabled(!d.ready || d.conflict || m.recordingStopping.contains(d.name))
                }
                Button("截图与录屏", systemImage: "record.circle") { m.present(.media, [d]) }
                    .disabled(!d.ready || d.conflict)
                Button("预览屏幕", systemImage: "camera.viewfinder") {
                    let sdk = m.sdk
                    Task {
                        do {
                            let data = try await Task.detached { try sdk.preview(on: d) }.value
                            screen = NSImage(data: data)
                        } catch { m.error = error.localizedDescription }
                    }
                }.disabled(!d.ready)
            }
            if d.conflict {
                ContentUnavailableView("无法核对 Android 设备", systemImage: "exclamationmark.triangle",
                    description: Text("请关闭对应的 Android Emulator 窗口，再从青屿启动设备。"))
            } else if m.packages.isEmpty || !d.ready {
                ContentUnavailableView(d.ready ? "暂无第三方应用" : "等待设备就绪", systemImage: "square.grid.2x2",
                    description: Text(d.ready ? "选择本机 APK 文件进行安装。" : "Android 将在独立窗口中运行。"))
            } else {
                List(apps, id: \.self) { package in
                    HStack(spacing: 10) {
                        Button {
                            if pinned.contains(package) { m.library.favorites[d.name]?.remove(package) }
                            else { m.library.favorites[d.name, default: []].insert(package) }
                        } label: {
                            Image(systemName: pinned.contains(package) ? "star.fill" : "star")
                                .foregroundStyle(pinned.contains(package) ? Color.orange : .secondary)
                        }.buttonStyle(.plain).help("置顶或取消置顶")
                        appIconBadge(package)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m.appTitle(package))
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                                .help("\(m.appTitle(package)) (\(package))")
                            Text(m.appSubtitle(package))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if m.ready.count > 1 {
                            Menu("重装到") {
                                ForEach(m.ready.filter { $0.name != d.name }) { other in
                                    Button(other.name) {
                                        m.execute("正在传输 APK…", success: "已在 " + other.name + " 安装应用，未复制数据") {
                                            try $0.installCopy(package, from: d, to: other)
                                            return nil
                                        }
                                    }
                                }
                            }.fixedSize().help("只安装 APK，不覆盖已有应用，不复制账号、存档或游戏资源。")
                            Button("全部打开") {
                                let targets = m.ready
                                m.execute("正在多开…", success: "已请求在 \(targets.count) 台设备上打开 \(m.appTitle(package))", work: {
                                    try $0.perform(.launch(package), across: targets)
                                    return nil
                                })
                            }.help("在所有就绪设备上打开此应用")
                        }
                        Button("快捷方式") { m.panel = Panel(kind: .shortcut, devices: [d], package: package) }
                            .help("在桌面或指定目录创建此实例应用的独立快捷启动包")
                        Button("游戏配置") { m.panel = Panel(kind: .game, devices: [d], package: package) }
                        Button("诊断") {
                            m.execute("正在采集图形及存储信息…", success: "诊断报告已保存到 ~/Library/Logs/Island") {
                                let report = try $0.diagnose(package, on: d)
                                DispatchQueue.main.async { NSWorkspace.shared.open(report) }
                                return nil
                            }
                        }.help("分析图形与闪退日志，前台应用会采样画面检测黑屏。仅保存并打开文字报告。")
                        Button("打开") { m.action(.launch(package), d, "已请求打开 \(m.appTitle(package))") }
                    }
                    .padding(.vertical, 6)
                    .contextMenu {
                        Button("打开应用") { m.action(.launch(package), d, "已请求打开 \(m.appTitle(package))") }
                        Button("创建桌面快捷方式") {
                            m.createAppShortcut(package: package, on: d,
                                                customDirectory: AppShortcut.defaultDirectory.path,
                                                revealInFinder: false)
                        }
                        Button("自定义快捷方式…") { m.panel = Panel(kind: .shortcut, devices: [d], package: package) }
                        Divider()
                        Button("游戏配置…") { m.panel = Panel(kind: .game, devices: [d], package: package) }
                        Button("导出图形诊断报告") {
                            m.execute("正在采集图形及存储信息…", success: "诊断报告已保存到 ~/Library/Logs/Island") {
                                let report = try $0.diagnose(package, on: d)
                                DispatchQueue.main.async { NSWorkspace.shared.open(report) }
                                return nil
                            }
                        }
                        Divider()
                        Button("复制包名") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(package, forType: .string)
                            m.message = "已复制包名：" + package
                        }
                    }
                }.listStyle(.inset)
            }
        }.padding(26).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .overlay {
            if targetingFiles && d.ready && !d.conflict && !m.busy {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.teal, style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
                    .background(.teal.opacity(0.07)).padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { files, _ in
            guard !m.busy, m.current == d, pendingDrop == nil else { return false }
            do {
                pendingDrop = try FileDrop(files: files, device: d)
                return true
            } catch {
                m.error = error.localizedDescription
                return false
            }
        } isTargeted: { targetingFiles = $0 }
    }

    @ViewBuilder func appIconBadge(_ package: String) -> some View {
        if let icon = m.appIcon(package) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        } else {
            let initial = String(m.appTitle(package).trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.linearGradient(colors: [.teal.opacity(0.85), .cyan.opacity(0.65)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 34, height: 34)
                .overlay(
                    Text(initial.isEmpty ? "A" : initial)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
        }
    }

    func metric(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var environment: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("运行环境").font(.title.bold())
            Text(m.sdk.root.path).textSelection(.enabled).foregroundStyle(.secondary)
            Group {
                check("Android Emulator 和 ADB", m.sdk.missing.isEmpty)
                check("Android 命令行工具", m.sdk.manager != nil)
                check(m.sdk.hasAOSPImage ? "Android 15 · ARM64 · 纯净轻量镜像 (AOSP)" : "Android 15 · ARM64 · 系统镜像", m.sdk.hasImage)
            }
            Text("配置脚本会在终端中运行。首次配置需要从 Google 官网下载命令行工具，并自行阅读和确认许可。请预留 10 GB 空间。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("选择 SDK 目录") { m.selectSDK() }
                Spacer()
                Button("完成") { m.setup = false; Task { await m.refresh(manual: true) } }.keyboardShortcut(.cancelAction)
                Button("在终端配置") { m.configure() }.buttonStyle(.borderedProminent)
            }
        }.padding(28).frame(width: 480)
    }
    func check(_ title: String, _ ok: Bool) -> some View {
        Label(title, systemImage: ok ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(ok ? Color.teal : .secondary)
    }

}
