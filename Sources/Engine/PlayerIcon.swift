import AppKit

enum PlayerIcon {
    static func write(_ badge: String, over source: URL, to output: URL) throws {
        let fm = FileManager.default
        let folder = output.deletingLastPathComponent().appendingPathComponent("Player.iconset")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        guard let image = NSImage(contentsOf: source), image.isValid else { throw Issue("无法读取模拟器图标。") }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = size * scale
                let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                let png = try autoreleasepool { try draw(badge, on: image, pixels: pixels) }
                try png.write(to: folder.appendingPathComponent(file))
            }
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        task.arguments = ["-c", "icns", folder.path, "-o", output.path]
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0, NSImage(contentsOf: output)?.isValid == true else {
            throw Issue("生成实例编号图标失败。")
        }
    }

    private static func draw(_ badge: String, on image: NSImage, pixels: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Issue("无法绘制实例图标。") }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let scale = CGFloat(pixels) / 128
        context.cgContext.scaleBy(x: scale, y: scale)
        image.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
        let small = pixels <= 32
        let box = small ? NSRect(x: 15, y: 27, width: 98, height: 74) : NSRect(x: 53, y: 5, width: 70, height: 46)
        let path = NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14)
        NSColor(srgbRed: 0.04, green: 0.16, blue: 0.21, alpha: 1).setFill()
        path.fill()
        NSColor.white.setStroke()
        path.lineWidth = 3
        path.stroke()
        let fontSize = min(box.height * 0.75, (box.width - 8) / (CGFloat(badge.count) * 0.7))
        let text = NSAttributedString(string: badge, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy),
            .foregroundColor: NSColor.white
        ])
        text.draw(at: NSPoint(x: box.midX - text.size().width / 2, y: box.midY - text.size().height / 2))
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Issue("无法编码实例图标。") }
        return data
    }
}
