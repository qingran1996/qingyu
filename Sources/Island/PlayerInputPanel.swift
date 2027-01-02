import SwiftUI
import Engine

struct PlayerInputPanel: View {
    @ObservedObject var m: Model
    let device: Device
    @State private var image: NSImage?
    @State private var selected = "A"
    @State private var key = AndroidKey.back
    @State private var picking = false
    @State private var point: TouchPoint?
    @State private var text = ""
    @State private var working = false
    @State private var note = "正在获取画面…"
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    private var mappings: [String: InputAction] { m.library.keyMaps[device.name] ?? [:] }
    private var online: Bool { m.ready.contains(device) && !device.conflict }
    private var clipboard: Bool { m.profile(device).clipboardEnabled == true && !m.library.pending.contains(device.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("输入控制", systemImage: "keyboard").font(.title2.bold())
                Text(m.playerLabel(device)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("刷新画面", systemImage: "arrow.clockwise") { refresh() }
                    .disabled(working || !online)
            }
            HStack(spacing: 18) {
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.88))
                        if let image {
                            display(image)
                        } else if working { ProgressView() }
                        else { Text("请刷新画面").foregroundStyle(.white) }
                    }
                    Text(picking ? "点击画面选取触点，保存后生效" : "点击或拖动画面操作设备，滚轮或双指滑动可滚屏")
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(width: 410)
                VStack(alignment: .leading, spacing: 10) {
                    Text("游戏快捷键").font(.headline)
                    let conflicts = (m.shortcutConflicts[device.name] ?? []).filter { mappings[$0] != nil }
                    Text(conflicts.isEmpty ? "模拟器在前台时，按住 ⌥ 再按已绑定的键。" :
                         "上次注册失败，请更换快捷键 · ⌥" + conflicts.joined(separator: "、⌥"))
                        .foregroundStyle(conflicts.isEmpty ? Color.secondary : .orange)
                        .font(.callout)
                    HStack {
                        Picker("⌥ +", selection: $selected) {
                            ForEach(PlayerShortcuts.keys, id: \.self) { Text($0).tag($0) }
                        }.frame(width: 97)
                        Picker("类型", selection: $picking) {
                            Text("按键").tag(false)
                            Text("触点").tag(true)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                    HStack {
                        if picking {
                            Text(point.map { InputAction.tap($0).label } ?? "请点击左侧画面").font(.callout)
                            Spacer()
                        } else {
                            Picker("按键", selection: $key) {
                                ForEach(AndroidKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden()
                        }
                        Button(mappings[selected] == nil ? "绑定" : "更新") {
                            m.library.keyMaps[device.name, default: [:]][selected] = picking ? point.map(InputAction.tap) : .key(key)
                            picking = false
                            point = nil
                            status("已保存 ⌥" + selected + " 的映射")
                        }.disabled(picking && point == nil)
                    }
                    List(mappings.keys.sorted(), id: \.self) { shortcut in
                        if let action = mappings[shortcut] {
                            HStack {
                                Text("⌥" + shortcut).monospaced().bold()
                                Text(action.label).lineLimit(1)
                                Spacer()
                                Button { send(action) } label: { Image(systemName: "play.fill") }.help("试用映射")
                                Button { m.library.keyMaps[device.name]?[shortcut] = nil } label: {
                                    Image(systemName: "trash")
                                }.help("删除映射")
                            }.buttonStyle(.borderless)
                        }
                    }.overlay {
                        if mappings.isEmpty { Text("还没有映射").foregroundStyle(.secondary) }
                    }.frame(minHeight: 100)
                    Divider()
                    Text("中文与多行文本").font(.headline)
                    TextEditor(text: $text).font(.body).frame(height: 64).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.35)))
                    Text(clipboard ? "先点选 Android 输入框。粘贴会替换设备剪贴板。" : "请在设备设置中开启剪贴板传输并重启。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("读取 Mac 剪贴板") {
                            if let content = NSPasteboard.general.string(forType: .string) { text = content }
                            else { status("Mac 剪贴板没有文本", error: true) }
                        }
                        Spacer()
                        Button("粘贴到设备") {
                            let value = text, target = device
                            refresh("已发送粘贴指令") { try $0.pasteText(value, on: target) }
                        }.disabled(!clipboard || text.isEmpty).buttonStyle(.borderedProminent)
                    }
                }.frame(width: 310)
            }.frame(height: 450).disabled(working || !online)
            Divider()
            HStack {
                if working { ProgressView().controlSize(.small) }
                Text(online ? note : "设备连接已变化，请关闭后重试。")
                    .foregroundStyle(failed || !online ? Color.orange : .secondary)
                    .font(.callout).lineLimit(2).help(note)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            }
        }.padding(20).interactiveDismissDisabled(working).onAppear { refresh() }
        .onChange(of: online ? device : nil) { _, current in
            image = nil
            point = nil
            if current != nil { refresh() }
        }
    }

    private func display(_ image: NSImage) -> some View {
        let landscape = image.size.width > image.size.height
        return Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    ForEach(mappings.keys.sorted(), id: \.self) { shortcut in
                        if case .tap(let p) = mappings[shortcut], p.landscape == landscape {
                            marker(shortcut, at: p, size: geo.size, color: .teal)
                        }
                    }
                    if picking, let point { marker(selected, at: point, size: geo.size, color: .orange) }
                    TouchSurface(landscape: landscape, enabled: !working && online) { action in
                        if picking {
                            if case .tap(let p) = action { point = p }
                        } else { send(action) }
                    }
                }
            }
    }

    private func marker(_ text: String, at point: TouchPoint, size: CGSize, color: Color) -> some View {
        Text(text).font(.caption.bold()).foregroundStyle(.white).frame(width: 24, height: 24)
            .background(color, in: Circle()).overlay(Circle().stroke(.white))
            .position(x: size.width * point.x, y: size.height * point.y).allowsHitTesting(false)
    }

    private func status(_ message: String, error: Bool = false) { note = message; failed = error }

    private func send(_ action: InputAction) {
        let target = device
        refresh("已发送 · " + action.label) { try $0.sendInput(action, to: target) }
    }

    private func refresh(_ success: String = "画面已刷新", operation: ((Android) throws -> Void)? = nil) {
        guard !working, let target = m.panelDevice(device), operation == nil || target == device else { return }
        working = true
        status(operation == nil ? "正在获取画面…" : "正在发送输入…")
        let engine = m.sdk, generation = m.powerGeneration
        Task {
            defer {
                working = false
                if let live = m.panelDevice(target), live != target || generation != m.powerGeneration {
                    refresh()
                }
            }
            do {
                if let operation {
                    try await Task.detached { try operation(engine) }.value
                    try await Task.sleep(for: .milliseconds(300))
                }
                let data = try await Task.detached { try engine.preview(on: target) }.value
                guard m.panelDevice(target) == target, generation == m.powerGeneration else { return }
                guard let next = NSImage(data: data) else { throw Issue("无法显示设备画面。") }
                if image?.size != next.size { point = nil }
                image = next
                status(success)
            } catch { status(error.localizedDescription, error: true) }
        }
    }
}

struct TouchSurface: NSViewRepresentable {
    let landscape: Bool
    let enabled: Bool
    let action: (InputAction) -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.landscape = landscape
        view.action = enabled ? action : nil
    }

    final class Surface: NSView {
        var landscape = false { didSet { if landscape != oldValue { origin = nil } } }
        var action: ((InputAction) -> Void)? { didSet { if action == nil { origin = nil } } }
        private var origin: (TouchPoint, TimeInterval)?
        override var isFlipped: Bool { true }
        private func point(_ event: NSEvent) -> TouchPoint? {
            let p = convert(event.locationInWindow, from: nil)
            return TouchPoint(x: p.x / bounds.width, y: p.y / bounds.height, landscape: landscape)
        }
        override func mouseDown(with event: NSEvent) {
            origin = action == nil ? nil : point(event).map { ($0, event.timestamp) }
        }
        override func mouseUp(with event: NSEvent) {
            defer { origin = nil }
            guard let (start, time) = origin, let end = point(event) else { return }
            let distance = hypot((start.x - end.x) * bounds.width, (start.y - end.y) * bounds.height)
            let ms = Int((event.timestamp - time) * 1000)
            action?(distance < 4 && ms < 450 ? .tap(end) : .swipe(start, end, ms))
        }
        override func scrollWheel(with event: NSEvent) {
            guard event.momentumPhase.isEmpty, let location = point(event),
                  let scroll = InputAction.scroll(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                                  at: location) else { return }
            action?(scroll)
        }
    }
}
