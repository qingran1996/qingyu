import Foundation

public struct MiniWindow: Codable, Equatable {
    public let pid: Int32
    public let start: UInt64
    public let original: WindowMemory
    public let slot: Int

    public init(pid: Int32, start: UInt64, original: WindowMemory, slot: Int = 0) {
        self.pid = pid
        self.start = start
        self.original = original
        self.slot = slot
    }

    public func belongs(to host: HostSample) -> Bool {
        host.pid == pid && host.start == start
    }

    public func frame(on screens: [WindowScreen]) -> CGRect? {
        guard let screen = screens.first(where: { $0.id == original.screenID }) ?? screens.first,
              let current = original.restore(on: screens) else { return nil }
        let area = screen.workspace.insetBy(dx: 12, dy: 12)
        let bar = WindowLayout.titleBarHeight
        let contentHeight = current.height - bar
        guard area.width > 160, area.height > 160, contentHeight > 0 else { return nil }
        let scale = min(1, min(420, area.width - WindowLayout.toolbarReserve) / current.width,
                        min(420, area.height - bar) / contentHeight)
        let width = floor(current.width * scale)
        let height = floor(contentHeight * scale) + bar
        guard width >= 120, height >= 120 else { return nil }
        let stepX = 420 + WindowLayout.toolbarReserve + 12
        let stepY = 420 + bar + 12
        let columns = max(1, Int((area.width + 12) / stepX))
        let rows = max(1, Int((area.height + 12) / stepY))
        let index = max(0, slot) % (columns * rows)
        return CGRect(x: area.maxX - WindowLayout.toolbarReserve - width - CGFloat(index % columns) * stepX,
                      y: area.minY + CGFloat(index / columns) * stepY, width: width, height: height)
    }
}
