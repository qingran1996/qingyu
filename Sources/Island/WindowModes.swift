import AppKit
import Engine

extension Model {
    enum WindowAction { case mini, pin(Bool) }

    func changeWindow(_ d: Device, action: WindowAction) {
        guard !busy, d.ready, !d.conflict, devices.contains(d) else { return }
        let previous = miniWindows[d.name], engine = sdk, screens = PlayerWindows.screens()
        let others = Array(miniWindows.values)
        busy = true
        message = "正在调整 \(d.name) 的窗口…"
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { () throws -> MiniWindow? in
                    let (window, host) = try PlayerWindows.checkedWindow(d, engine: engine)
                    switch action {
                    case .pin(let enabled):
                        try EmulatorPin(pid: host.pid).set(enabled)
                        return previous
                    case .mini:
                        if let previous {
                            guard previous.belongs(to: host) else { throw Issue("模拟器进程已更换，请刷新设备。") }
                            guard let frame = previous.original.restore(on: screens),
                                  PlayerWindows.place(window, in: frame) else {
                                throw Issue("窗口恢复失败，已保留进入迷你模式前的位置，请重试。")
                            }
                            return nil
                        }
                        let original = try PlayerWindows.readFrame(window, screens: screens)
                        let occupied = Set(others.filter { $0.original.screenID == original.screenID }.map(\.slot))
                        let slot = (0...occupied.count).first { !occupied.contains($0) } ?? 0
                        let mini = MiniWindow(pid: host.pid, start: host.start, original: original, slot: slot)
                        guard let frame = mini.frame(on: screens) else { throw Issue("当前窗口尺寸不适合迷你模式。") }
                        guard PlayerWindows.place(window, in: frame) else {
                            if let before = original.restore(on: screens) { _ = PlayerWindows.place(window, in: before) }
                            throw Issue("模拟器不支持当前缩放比例，无法进入迷你模式。")
                        }
                        return mini
                    }
                }.value
                switch action {
                case .mini:
                    miniWindows[d.name] = result
                    message = d.name + (result == nil ? " 已退出迷你模式" : " 已进入迷你模式")
                case .pin(let enabled):
                    message = d.name + (enabled ? " 已启用模拟器原生置顶" : " 已取消模拟器原生置顶")
                }
                // Re-evaluate coverage without changing the user's FPS or mute preferences.
                energyTrackers[d.name] = nil
                windows[d.name] = nil
            } catch {
                self.error = error.localizedDescription
                message = "窗口调整未完成"
            }
        }
    }
}

// The emulator exposes its topmost switch in the Qt Extended Controls window.
// Scope every lookup to the verified process. Never raise unrelated windows or send global keys.
private struct EmulatorPin {
    let app: AXUIElement
    private let unavailable = Issue("无法操作原生置顶开关。请在目标模拟器打开「… → Settings → General」，确认能看到 Emulator always on top 后再试。")

    init(pid: Int32) {
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
    }

    private func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
        return result
    }

    private var windows: [AXUIElement] { value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] }

    private func controls() -> AXUIElement? {
        windows.first {
            let title = value($0, kAXTitleAttribute) as? String ?? ""
            return title.localizedCaseInsensitiveContains("Extended Controls") || title.contains("扩展控制")
        }
    }

    private func find(_ roots: [AXUIElement], roles: Set<String>, names: [String]) -> AXUIElement? {
        var queue = roots
        var index = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        while index < queue.count && index < 400 && ProcessInfo.processInfo.systemUptime < deadline {
            let node = queue[index]
            index += 1
            if let role = value(node, kAXRoleAttribute) as? String, roles.contains(role) {
                for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute, kAXValueAttribute] {
                    guard let text = value(node, key) as? String else { continue }
                    let label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if names.contains(label) || names.contains(where: { label.hasPrefix($0 + " (") }) { return node }
                }
            }
            if let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(400))
            }
        }
        return nil
    }

    private func press(_ node: AXUIElement) throws {
        guard AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else { throw unavailable }
    }

    private func select(_ node: AXUIElement) throws {
        if AXUIElementSetAttributeValue(node, kAXSelectedAttribute as CFString, kCFBooleanTrue) != .success {
            try press(node)
        }
        Thread.sleep(forTimeInterval: 0.12)
    }

    func set(_ enabled: Bool) throws {
        let opened = controls() == nil
        if opened {
            guard let more = find(windows, roles: [kAXButtonRole], names: ["more", "more_button", "extended controls", "更多"]) else {
                throw unavailable
            }
            try press(more)
            for _ in 0..<15 {
                if controls() != nil { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        guard let panel = controls() else { throw unavailable }
        func checkbox() -> AXUIElement? {
            find([panel], roles: [kAXCheckBoxRole], names: ["emulator always on top", "模拟器始终置顶"])
        }
        let tabs: Set<String> = [kAXButtonRole, kAXRadioButtonRole, kAXRowRole, "AXTab", "AXCell"]
        if checkbox() == nil, let settings = find([panel], roles: tabs, names: ["settings", "设置"]) {
            try select(settings)
        }
        if checkbox() == nil, let general = find([panel], roles: tabs, names: ["general", "常规"]) {
            try select(general)
        }
        guard let box = checkbox() else { throw unavailable }
        try WindowPin.set(enabled, read: {
            guard let current = checkbox() else { return nil }
            return (value(current, kAXValueAttribute) as? NSNumber)?.intValue
        }, press: { try press(box) }, retryDelay: { Thread.sleep(forTimeInterval: 0.12) })
        if opened, let close = value(panel, kAXCloseButtonAttribute), CFGetTypeID(close) == AXUIElementGetTypeID() {
            try? press(close as! AXUIElement)
        }
    }
}

extension Model {
    func toggleToolbar(_ device: Device) {
        let hidden = !sdk.toolbarHidden(for: device)
        guard !busy, !device.conflict, devices.contains(device) else { return }
        let engine = sdk
        busy = true
        Task {
            defer { busy = false }
            do {
                let applied = try await Task.detached {
                    try engine.setToolbarHidden(hidden, for: device)
                }.value
                let action = hidden ? "隐藏" : "显示"
                if applied {
                    message = "\(device.name) 已\(action)右侧工具栏"
                } else {
                    message = "已保存设置，下次从青屿开发版启动 \(device.name) 时\(action)右侧工具栏"
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
