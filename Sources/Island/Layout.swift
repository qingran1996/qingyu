import AppKit
import Engine

extension Model {
    func tileWindows(mode: WindowLayoutMode? = nil, targets: [Device]? = nil, group: DeviceGroup? = nil) {
        guard AXIsProcessTrusted() else {
            error = "排列模拟器窗口需要辅助功能权限。可在「系统设置 → 隐私与安全性 → 辅助功能」中允许青屿，然后重试。"
            return
        }
        let candidates = (targets ?? group.map { library.devices(in: $0.id, from: ready) } ?? ready).filter(\.ready)
        guard !candidates.isEmpty else {
            message = "当前没有可排列的在线窗口"
            return
        }
        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else { return }
        let chosenMode = mode ?? group?.layout ?? library.windowLayout
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        struct LiveWindow {
            let device: Device
            let pid: Int32
            let app: NSRunningApplication
            let element: AXUIElement
        }

        var live = [String: LiveWindow]()
        var activePID: Int32?
        for d in candidates {
            guard let host = sdk.hostSample(d, gpu: nil),
                  let app = NSRunningApplication(processIdentifier: host.pid),
                  app.executableURL?.lastPathComponent.hasPrefix("qemu-system-") == true else { continue }
            if app.isHidden { app.unhide() }
            let axApp = AXUIElementCreateApplication(host.pid)
            AXUIElementSetMessagingTimeout(axApp, 0.4)
            var rawWindows: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &rawWindows) == .success,
                  let list = rawWindows as? [AXUIElement], !list.isEmpty else { continue }
            let matched = list.first { win in
                AXUIElementSetMessagingTimeout(win, 0.4)
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &title)
                guard let text = title as? String else { return false }
                return text.contains(d.name + ":") || text.hasSuffix(" " + d.name) || text == d.name
            } ?? (list.count == 1 ? list[0] : nil)
            guard let window = matched else { continue }
            AXUIElementSetMessagingTimeout(window, 0.4)
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success,
               minimized as? Bool == true {
                _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            if frontPID == host.pid { activePID = host.pid }
            live[d.name] = LiveWindow(device: d, pid: host.pid, app: app, element: window)
        }

        guard !live.isEmpty else {
            message = "未找到可排列的模拟器窗口"
            return
        }

        let targetScreen = Self.preferredScreen(for: activePID, screens: screens) ?? NSScreen.main ?? primaryScreen
        let workspace = WindowLayout.quartzWorkspace(
            visibleFrame: targetScreen.visibleFrame,
            primaryScreenHeight: primaryScreen.frame.height
        )

        let primaryName: String? = {
            if let activePID, let active = live.values.first(where: { $0.pid == activePID }) {
                return active.device.name
            }
            if let selected = selection, live[selected] != nil { return selected }
            return nil
        }()

        let items: [WindowLayoutItem] = live.values.map { entry in
            let p = profile(entry.device)
            let gIndex = library.groupMap[entry.device.name].flatMap { id in
                library.groups.firstIndex { $0.id == id }
            }
            return WindowLayoutItem(
                name: entry.device.name,
                contentWidth: p.width,
                contentHeight: p.height,
                groupIndex: gIndex,
                isPrimary: entry.device.name == primaryName
            )
        }

        let placements = WindowLayout.arrange(items, in: workspace, mode: chosenMode)
        var arranged = 0
        for placement in placements {
            guard let target = live[placement.name] else { continue }
            var origin = placement.frame.origin
            var size = placement.frame.size
            guard let posValue = AXValueCreate(.cgPoint, &origin),
                  let sizeValue = AXValueCreate(.cgSize, &size) else { continue }
            // Move-resize-move avoids screen-edge size clamping when migrating across cells.
            _ = AXUIElementSetAttributeValue(target.element, kAXPositionAttribute as CFString, posValue)
            let resized = AXUIElementSetAttributeValue(target.element, kAXSizeAttribute as CFString, sizeValue)
            let moved = AXUIElementSetAttributeValue(target.element, kAXPositionAttribute as CFString, posValue)
            if moved == .success && resized == .success { arranged += 1 }
        }
        let scope = group.map { "分组「\($0.name)」" } ?? ""
        let tail = arranged == candidates.count ? "" : "，部分窗口不支持移动或缩放"
        message = "已按「\(chosenMode.rawValue)」排列\(scope) \(arranged)/\(candidates.count) 个窗口" + tail
    }

    private static func preferredScreen(for pid: Int32?, screens: [NSScreen]) -> NSScreen? {
        guard let pid, let primary = screens.first,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        for row in rows {
            guard row[kCGWindowOwnerPID as String] as? Int32 == pid,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let raw = row[kCGWindowBounds as String] as? [String: Any],
                  let quartz = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  quartz.width >= 120, quartz.height >= 120 else { continue }
            let center = CGPoint(x: quartz.midX, y: primary.frame.height - quartz.midY)
            if let hit = screens.first(where: { $0.frame.contains(center) }) { return hit }
        }
        return nil
    }
}
