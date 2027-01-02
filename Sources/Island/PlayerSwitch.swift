import SwiftUI
import Engine

extension Model {
    func playerLabel(_ d: Device) -> String {
        library.players[d.name]?.label(for: d.name) ?? d.name
    }

    func focusPlayer(_ d: Device) {
        guard !busy, !d.conflict, ready.contains(d),
              let host = sdk.hostSample(d, gpu: nil),
              let app = NSRunningApplication(processIdentifier: host.pid),
              app.executableURL?.lastPathComponent.hasPrefix("qemu-system-") == true,
              !app.isTerminated else {
            error = "无法确认该实例的模拟器进程，请刷新设备列表。"
            return
        }
        selection = d.name
        if app.isHidden { app.unhide() }
        if AXIsProcessTrusted(), let window = PlayerWindows.element(pid: host.pid, name: d.name) {
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success,
               minimized as? Bool == true {
                _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        guard app.activate(options: []) || app.isActive else {
            error = "无法激活该实例，请检查窗口是否仍然打开。"
            return
        }
        message = "已请求切换到 " + playerLabel(d)
    }

    func updatePlayerTitle(_ d: Device) {
        guard d.ready, !d.conflict, let identity = library.players[d.name],
              let host = sdk.hostSample(d, gpu: nil) else { return }
        let instance = identity.title == nil ? identity.badge : identity.label(for: d.name)
        let port = d.serial?.replacingOccurrences(of: "emulator-", with: "") ?? ""
        let title = instance + " · " + d.name + ":" + port
        Task.detached {
            guard AXIsProcessTrusted(),
                  let app = NSRunningApplication(processIdentifier: host.pid),
                  app.executableURL?.lastPathComponent.hasPrefix("qemu-system-") == true,
                  let window = PlayerWindows.element(pid: host.pid, name: d.name) else { return }
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(window, kAXTitleAttribute as CFString, &writable) == .success,
                  writable.boolValue else { return }
            _ = AXUIElementSetAttributeValue(window, kAXTitleAttribute as CFString, title as CFString)
        }
    }
}

struct PlayerCommands: Commands {
    @ObservedObject var m: Model

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("切换右侧工具栏") {
                if let d = m.current { m.toggleToolbar(d) }
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(m.current?.conflict != false || m.busy || m.panel != nil || m.setup || m.powerState != .awake)
        }
        CommandMenu("切换实例") {
            let online = m.ready.filter { !$0.conflict }.sorted {
                (m.library.players[$0.name]?.number ?? Int.max) < (m.library.players[$1.name]?.number ?? Int.max)
            }
            if online.isEmpty { Text("暂无在线实例") }
            ForEach(online) { d in
                let number = m.library.players[d.name]?.number ?? 0
                let button = Button(m.playerLabel(d)) { m.focusPlayer(d) }
                    .disabled(m.busy || m.panel != nil || m.setup)
                if (1...9).contains(number) {
                    button.keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [.command, .option])
                } else {
                    button
                }
            }
        }
    }
}

struct PlayerTitleEditor: View {
    @ObservedObject var m: Model
    let device: Device
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(m: Model, device: Device) {
        self.m = m
        self.device = device
        _text = State(initialValue: m.library.players[device.name]?.title ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("实例标题").font(.title2.bold())
            Text("设备 " + device.name + "  ·  编号 " + (m.library.players[device.name]?.badge ?? "—"))
                .foregroundStyle(.secondary)
            TextField("留空使用设备名称", text: $text).textFieldStyle(.roundedBorder)
            if let issue = validationError {
                Text(issue).foregroundStyle(.orange)
            } else {
                Text("青屿内立即生效，Dock 名称和编号图标下次启动生效。模拟器原生标题栏需要辅助功能权限及 SDK 支持。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("恢复默认") { text = "" }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try m.library.setPlayerTitle(text, for: device.name)
                        if let live = m.devices.first(where: { $0.name == device.name }) {
                            m.updatePlayerTitle(live)
                        }
                        m.message = "已保存实例标题，设备名称未改变"
                        dismiss()
                    } catch { m.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(validationError != nil)
            }
        }.padding(24).frame(width: 440)
    }

    private var validationError: String? {
        do { _ = try PlayerIdentity.normalized(text); return nil }
        catch { return error.localizedDescription }
    }
}
