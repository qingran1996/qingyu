import Foundation

public struct WindowScreen {
    public let id: String
    public let workspace: CGRect

    public init(id: String, workspace: CGRect) {
        self.id = id
        self.workspace = workspace
    }
}

// Keep dimensions in points and position as a fraction of the available travel on each axis.
public struct WindowMemory: Codable, Equatable {
    public let screenID: String
    private let size: CGSize
    private let x, y: CGFloat

    public init?(frame: CGRect, screens: [WindowScreen]) {
        guard frame.width >= 120, frame.height >= 120, !frame.isInfinite, !frame.isNull else { return nil }
        func area(_ screen: WindowScreen) -> CGFloat {
            let r = frame.intersection(screen.workspace)
            return r.isNull ? 0 : r.width * r.height
        }
        guard let screen = screens.max(by: { area($0) < area($1) }), area(screen) > 0 else { return nil }
        let bounds = screen.workspace
        screenID = screen.id
        size = frame.size
        x = min(1, max(0, (frame.minX - bounds.minX) / max(1, bounds.width - frame.width)))
        y = min(1, max(0, (frame.minY - bounds.minY) / max(1, bounds.height - frame.height)))
    }

    public func restore(on screens: [WindowScreen]) -> CGRect? {
        guard let screen = screens.first(where: { $0.id == screenID }) ?? screens.first,
              size.width >= 120, size.height >= 120, (0...1).contains(x), (0...1).contains(y) else { return nil }
        let bounds = screen.workspace
        guard bounds.width >= 120, bounds.height >= 120 else { return nil }
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        let width = floor(size.width * scale), height = floor(size.height * scale)
        return CGRect(x: bounds.minX + floor((bounds.width - width) * x + 0.5),
                      y: bounds.minY + floor((bounds.height - height) * y + 0.5),
                      width: width, height: height)
    }
}
