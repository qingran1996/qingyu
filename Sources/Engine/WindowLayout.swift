import CoreGraphics
import Foundation

public enum WindowLayoutMode: String, Codable, CaseIterable, Sendable {
    case smartGrid = "智能网格"
    case focusPrimary = "主副聚焦"
    case horizontal = "横向并排"
    case cascade = "阶梯层叠"

    public var icon: String {
        switch self {
        case .smartGrid: return "rectangle.grid.2x2"
        case .focusPrimary: return "sidebar.left"
        case .horizontal: return "rectangle.split.3x1"
        case .cascade: return "macwindow.on.rectangle"
        }
    }
}

public struct WindowLayoutItem: Equatable {
    public let name: String
    public let contentWidth: Int
    public let contentHeight: Int
    public let groupIndex: Int?
    public let isPrimary: Bool

    public init(name: String, contentWidth: Int, contentHeight: Int,
                groupIndex: Int? = nil, isPrimary: Bool = false) {
        self.name = name
        self.contentWidth = max(320, contentWidth)
        self.contentHeight = max(320, contentHeight)
        self.groupIndex = groupIndex
        self.isPrimary = isPrimary
    }
}

public struct WindowPlacement: Equatable {
    public let name: String
    public let frame: CGRect
}

public enum WindowLayout {
    public static let titleBarHeight: CGFloat = 28
    public static let toolbarReserve: CGFloat = 46
    public static let cellSpacing: CGFloat = 10
    public static let maxScale: CGFloat = 1.15

    // Converts AppKit bottom-left screen visibleFrame into Accessibility top-left global coordinates.
    public static func quartzWorkspace(visibleFrame: CGRect, primaryScreenHeight: CGFloat,
                                       inset: CGFloat = 8) -> CGRect {
        let trimmed = visibleFrame.insetBy(dx: inset, dy: inset)
        guard trimmed.width > 160, trimmed.height > 160 else {
            return CGRect(x: visibleFrame.minX, y: primaryScreenHeight - visibleFrame.maxY,
                          width: max(160, visibleFrame.width), height: max(160, visibleFrame.height))
        }
        return CGRect(
            x: trimmed.minX,
            y: primaryScreenHeight - trimmed.maxY,
            width: trimmed.width,
            height: trimmed.height
        )
    }

    public static func ordered(_ items: [WindowLayoutItem], mode: WindowLayoutMode) -> [WindowLayoutItem] {
        func naturalOrder(_ a: WindowLayoutItem, _ b: WindowLayoutItem) -> Bool {
            switch (a.groupIndex, b.groupIndex) {
            case let (ga?, gb?) where ga != gb: return ga < gb
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        var sorted = items.sorted(by: naturalOrder)
        if mode == .focusPrimary, let index = sorted.firstIndex(where: \.isPrimary), index > 0 {
            let primary = sorted.remove(at: index)
            sorted.insert(primary, at: 0)
        }
        return sorted
    }

    public static func bestGrid(for items: [WindowLayoutItem], in area: CGRect) -> (columns: Int, rows: Int) {
        let count = items.count
        guard count > 1 else { return (1, 1) }
        var best = (columns: Int(ceil(sqrt(Double(count)))), rows: Int(ceil(Double(count) / ceil(sqrt(Double(count))))))
        var bestScore: CGFloat = -1

        for columns in 1...count {
            let rows = Int(ceil(Double(count) / Double(columns)))
            if (columns - 1) * rows >= count { continue }
            let totalGapX = CGFloat(max(0, columns - 1)) * cellSpacing
            let totalGapY = CGFloat(max(0, rows - 1)) * cellSpacing
            let cellW = (area.width - totalGapX) / CGFloat(columns)
            let cellH = (area.height - totalGapY) / CGFloat(rows)
            guard cellW > 120, cellH > 120 else { continue }

            var areaSum: CGFloat = 0
            var minArea = CGFloat.greatestFiniteMagnitude
            for item in items {
                let fitted = fittedSize(for: item, in: CGSize(width: cellW, height: cellH))
                let contentArea = fitted.width * max(1, fitted.height - titleBarHeight)
                areaSum += contentArea
                minArea = min(minArea, contentArea)
            }
            let emptySlots = CGFloat(columns * rows - count)
            let balancePenalty = 1.0 - min(0.12, emptySlots * 0.025)
            let score = (areaSum / CGFloat(count) * 0.65 + minArea * 0.35) * balancePenalty
            if score > bestScore {
                bestScore = score
                best = (columns, rows)
            }
        }
        return best
    }

    public static func arrange(_ rawItems: [WindowLayoutItem], in area: CGRect,
                               mode: WindowLayoutMode) -> [WindowPlacement] {
        guard !rawItems.isEmpty, area.width > 100, area.height > 100 else { return [] }
        let items = ordered(rawItems, mode: mode)
        if items.count == 1 {
            return [place(items[0], in: area, alignLeading: false)]
        }

        switch mode {
        case .smartGrid:
            let grid = bestGrid(for: items, in: area)
            return placeGrid(items, columns: grid.columns, rows: grid.rows, in: area)

        case .horizontal:
            return placeGrid(items, columns: items.count, rows: 1, in: area)

        case .focusPrimary:
            let primaryRatio: CGFloat = items.count == 2 ? 0.58 : 0.62
            let leftWidth = max(200, (area.width - cellSpacing) * primaryRatio)
            let rightWidth = max(160, area.width - cellSpacing - leftWidth)
            let leftRect = CGRect(x: area.minX, y: area.minY, width: leftWidth, height: area.height)
            let rightRect = CGRect(x: area.minX + leftWidth + cellSpacing, y: area.minY,
                                   width: rightWidth, height: area.height)
            let others = Array(items.dropFirst())
            let sideCols = others.count >= 5 ? 2 : 1
            let sideRows = Int(ceil(Double(others.count) / Double(sideCols)))
            return [place(items[0], in: leftRect, alignLeading: false)]
                + placeGrid(others, columns: sideCols, rows: sideRows, in: rightRect)

        case .cascade:
            let stepX: CGFloat = 34
            let stepY: CGFloat = 32
            let maxSpanX = CGFloat(min(items.count - 1, 7)) * stepX
            let maxSpanY = CGFloat(min(items.count - 1, 7)) * stepY
            let box = CGSize(
                width: max(220, min(area.width * 0.78, area.width - maxSpanX)),
                height: max(200, min(area.height * 0.80, area.height - maxSpanY))
            )
            return items.enumerated().map { index, item in
                let size = fittedSize(for: item, in: box)
                let availX = max(0, area.width - size.width - toolbarReserve)
                let availY = max(0, area.height - size.height)
                let rawOffsetX = CGFloat(index) * stepX
                let rawOffsetY = CGFloat(index) * stepY
                let dx = availX > 0 ? min(availX, rawOffsetX.truncatingRemainder(dividingBy: availX + stepX)) : 0
                let dy = availY > 0 ? min(availY, rawOffsetY.truncatingRemainder(dividingBy: availY + stepY)) : 0
                let rect = CGRect(x: (area.minX + dx).rounded(), y: (area.minY + dy).rounded(),
                                  width: size.width, height: size.height)
                return WindowPlacement(name: item.name, frame: rect)
            }
        }
    }

    private static func placeGrid(_ items: [WindowLayoutItem], columns: Int, rows: Int,
                                  in area: CGRect) -> [WindowPlacement] {
        guard !items.isEmpty, columns > 0, rows > 0 else { return [] }
        let gapX = CGFloat(max(0, columns - 1)) * cellSpacing
        let gapY = CGFloat(max(0, rows - 1)) * cellSpacing
        let cellW = max(100, (area.width - gapX) / CGFloat(columns))
        let cellH = max(100, (area.height - gapY) / CGFloat(rows))
        return items.enumerated().map { index, item in
            let col = index % columns
            let row = index / columns
            let cell = CGRect(
                x: area.minX + CGFloat(col) * (cellW + cellSpacing),
                y: area.minY + CGFloat(row) * (cellH + cellSpacing),
                width: cellW,
                height: cellH
            )
            return place(item, in: cell, alignLeading: false)
        }
    }

    private static func fittedSize(for item: WindowLayoutItem, in cell: CGSize) -> CGSize {
        let usableW = max(96, cell.width - toolbarReserve)
        let usableH = max(96, cell.height - titleBarHeight)
        let scale = min(maxScale, min(usableW / CGFloat(item.contentWidth), usableH / CGFloat(item.contentHeight)))
        let finalScale = max(0.1, scale)
        let width = min(cell.width, (CGFloat(item.contentWidth) * finalScale).rounded())
        let height = min(cell.height, (CGFloat(item.contentHeight) * finalScale + titleBarHeight).rounded())
        return CGSize(width: width, height: height)
    }

    private static func place(_ item: WindowLayoutItem, in cell: CGRect, alignLeading: Bool) -> WindowPlacement {
        let size = fittedSize(for: item, in: cell.size)
        let occupiedWidth = min(cell.width, size.width + toolbarReserve)
        let x = alignLeading ? cell.minX : cell.minX + max(0, (cell.width - occupiedWidth) / 2)
        let y = cell.minY + max(0, (cell.height - size.height) / 2)
        return WindowPlacement(
            name: item.name,
            frame: CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        )
    }
}
