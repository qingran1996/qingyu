import AppKit
import Engine

enum PlayerWindows {
    static func visibility(pid: pid_t, name: String) -> PlayerVisibility {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.executableURL?.lastPathComponent.hasPrefix("qemu-system-") == true else { return .unknown }
        if app.isHidden { return .hidden }
        if app.isActive { return .foreground }
        // Reading the standard window attribute is optional. Never prompt for access.
        if AXIsProcessTrusted() {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.15)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement] {
                for window in windows.prefix(12) {
                    AXUIElementSetMessagingTimeout(window, 0.15)
                    var title: CFTypeRef?, minimized: CFTypeRef?
                    AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                    guard (title as? String)?.contains(name + ":") == true else { continue }
                    AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
                    if minimized as? Bool == true { return .minimized }
                    break
                }
            }
        }
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String:Any]] else { return .unknown }
        var covers = [CGRect]()
        var area: CGFloat = 0
        var state = PlayerVisibility.unknown
        for row in rows {
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let owner = row[kCGWindowOwnerPID as String] as? Int32,
                  let raw = row[kCGWindowBounds as String] as? [String:Any],
                  let rect = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  !rect.isEmpty else { continue }
            if owner == pid {
                guard rect.width >= 120, rect.height >= 120, rect.width * rect.height > area else { continue }
                area = rect.width * rect.height
                state = PlayerVisibility.covered(rect, by: covers) ? .covered : .visible
            } else if (row[kCGWindowAlpha as String] as? Double ?? 0) >= 0.999 {
                covers.append(rect)
            }
        }
        return state
    }
}
