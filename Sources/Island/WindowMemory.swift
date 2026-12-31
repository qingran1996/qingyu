import AppKit
import Engine

extension PlayerWindows {
    @MainActor static func screens() -> [WindowScreen] {
        guard let primary = NSScreen.screens.first else { return [] }
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
            return WindowScreen(id: CFUUIDCreateString(nil, uuid) as String,
                                workspace: WindowLayout.quartzWorkspace(visibleFrame: screen.visibleFrame,
                                                                       primaryScreenHeight: primary.frame.height, inset: 0))
        }
    }

    static func checkedWindow(_ d: Device, engine: Android) throws -> (AXUIElement, HostSample) {
        guard AXIsProcessTrusted() else {
            throw Issue("请在「系统设置 → 隐私与安全性 → 辅助功能」中允许青屿控制窗口。")
        }
        guard d.ready, !d.conflict, let host = engine.hostSample(d, gpu: nil),
              let app = NSRunningApplication(processIdentifier: host.pid),
              app.executableURL?.lastPathComponent.hasPrefix("qemu-system-") == true,
              !app.isHidden, let window = element(pid: host.pid, name: d.name) else {
            throw Issue("未找到可用的模拟器窗口。")
        }
        func attribute(_ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, key as CFString, &value) == .success else { return nil }
            return value
        }
        guard attribute(kAXMinimizedAttribute) as? Bool == false,
              attribute("AXFullScreen") as? Bool != true,
              attribute(kAXSubroleAttribute) as? String != kAXDialogSubrole else {
            throw Issue("请先将模拟器恢复为普通窗口。")
        }
        return (window, host)
    }

    static func readFrame(_ window: AXUIElement, screens: [WindowScreen]) throws -> WindowMemory {
        func attribute(_ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, key as CFString, &value) == .success else { return nil }
            return value
        }
        var point = CGPoint.zero, size = CGSize.zero
        guard let pos = attribute(kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let dim = attribute(kAXSizeAttribute), CFGetTypeID(dim) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &point),
              AXValueGetValue(dim as! AXValue, .cgSize, &size),
              let result = WindowMemory(frame: CGRect(origin: point, size: size), screens: screens) else {
            throw Issue("无法读取窗口位置或尺寸，已保留原记录。")
        }
        return result
    }

    static func access(_ d: Device, engine: Android, screens: [WindowScreen],
                       restore memory: WindowMemory?) throws -> WindowMemory {
        let (window, _) = try checkedWindow(d, engine: engine)
        if let memory {
            guard let frame = memory.restore(on: screens), place(window, in: frame) else {
                throw Issue("当前窗口无法恢复位置或尺寸。")
            }
            return memory
        }
        return try readFrame(window, screens: screens)
    }
}

extension Model {
    func rememberWindow(_ d: Device, restore: Bool) {
        guard !busy, d.ready, !d.conflict, miniWindows[d.name] == nil else { return }
        let saved = restore ? library.windowMemory[d.name] : nil
        if restore && saved == nil { return }
        Task {
            do {
                try await applyWindowMemory(d, saved: saved)
                message = restore ? "已恢复 \(d.name) 的窗口" : "已记住 \(d.name) 的窗口位置和尺寸"
            } catch { self.error = error.localizedDescription }
        }
    }

    func applyWindowMemory(_ d: Device, saved: WindowMemory?) async throws {
        let screens = PlayerWindows.screens(), engine = sdk
        let original = library.windowMemory[d.name]
        let result = try await Task.detached {
            try PlayerWindows.access(d, engine: engine, screens: screens, restore: saved)
        }.value
        guard devices.contains(d), sdk.root == engine.root, library.windowMemory[d.name] == original else { return }
        if saved == nil { library.windowMemory[d.name] = result }
    }

    func saveWindowBeforeStop(_ d: Device) async {
        guard let saved = library.windowMemory[d.name],
              PlayerWindows.screens().contains(where: { $0.id == saved.screenID }) else { return }
        if let mini = miniWindows[d.name] {
            if let host = sdk.hostSample(d, gpu: nil), mini.belongs(to: host) {
                library.windowMemory[d.name] = mini.original
            }
            return
        }
        try? await applyWindowMemory(d, saved: nil)
    }
}
