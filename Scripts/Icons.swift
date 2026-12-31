// Draw both icons at each target resolution, including the small Dock sizes.
import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: 1)
}
func tile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x:x, y:y, width:w, height:h), xRadius:r, yRadius:r)
}
func fill(_ path: NSBezierPath, _ hex: Int) { color(hex).setFill(); path.fill() }
func shade(_ path: NSBezierPath, _ palette: [Int], angle: CGFloat = -90) {
    NSGradient(colors: palette.map(color))!.draw(in:path, angle:angle)
}
func shadow(_ radius: CGFloat, _ y: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let s = NSShadow()
    s.shadowColor = NSColor.black.withAlphaComponent(0.24)
    s.shadowBlurRadius = radius * CGFloat(NSGraphicsContext.current!.cgContext.ctm.a)
    s.shadowOffset = NSSize(width:0, height:y * NSGraphicsContext.current!.cgContext.ctm.a)
    s.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}
func artwork(player: Bool, pixels: Int) {
    let base = tile(10,10,108,108,25)
    shadow(2, -1.5) { fill(base,player ? 0xbc3a21 : 0x00477a) }
    shade(base, player ? [0xffc660,0xff7337,0xed374d] : [0x22dbcb,0x0389b6,0x103677], angle:-72)
    NSGraphicsContext.saveGraphicsState()
    base.addClip()
    if player {
        let body = tile(20,32,88,64,15)
        shadow(3,-3) { fill(body,0x953344) }
        shade(body,[0xffffff,0xffe0ce])
        shade(tile(25,37,78,54,10),[0x39375d,0x191830],angle:-70)
        let play = NSBezierPath()
        play.move(to:.init(x:55,y:80))
        play.curve(to:.init(x:51,y:77),controlPoint1:.init(x:53,y:81),controlPoint2:.init(x:51,y:80))
        play.line(to:.init(x:51,y:51))
        play.curve(to:.init(x:56,y:48.5),controlPoint1:.init(x:51,y:48),controlPoint2:.init(x:54,y:47.5))
        play.line(to:.init(x:79,y:61.5))
        play.curve(to:.init(x:79,y:66.5),controlPoint1:.init(x:81,y:63),controlPoint2:.init(x:81,y:65))
        play.close()
        shade(play,[0xffee99,0xff8d42])
        if pixels >= 32 { fill(tile(55,40,18,1.8,0.9),0x827895) }
    } else {
        shade(NSBezierPath(ovalIn:NSRect(x:73,y:73,width:25,height:25)),[0xfff5bc,0xffba56])
        let peak = NSBezierPath()
        peak.move(to:.init(x:12,y:45))
        peak.curve(to:.init(x:46,y:86),controlPoint1:.init(x:23,y:48),controlPoint2:.init(x:38,y:78))
        peak.curve(to:.init(x:58,y:85),controlPoint1:.init(x:50,y:91),controlPoint2:.init(x:54,y:91))
        peak.line(to:.init(x:89,y:48))
        peak.line(to:.init(x:82,y:40)); peak.close()
        shade(peak,[0xf5ffed,0x56f2ce])
        let ridge = NSBezierPath()
        ridge.move(to:.init(x:52,y:89))
        ridge.curve(to:.init(x:55,y:49),controlPoint1:.init(x:62,y:75),controlPoint2:.init(x:49,y:70))
        ridge.line(to:.init(x:95,y:42)); ridge.line(to:.init(x:58,y:85)); ridge.close()
        shade(ridge,[0x5aecbd,0x0da79e])
        let water = NSBezierPath()
        water.move(to:.init(x:4,y:52))
        water.curve(to:.init(x:124,y:55),controlPoint1:.init(x:51,y:25),controlPoint2:.init(x:76,y:80))
        water.line(to:.init(x:125,y:0)); water.line(to:.init(x:0,y:0)); water.close()
        shade(water,[0xb4fff5,0x30cdf0,0x0474ca])
        let wave = NSBezierPath()
        wave.move(to:.init(x:3,y:43))
        wave.curve(to:.init(x:125,y:44),controlPoint1:.init(x:50,y:13),controlPoint2:.init(x:80,y:67))
        wave.curve(to:.init(x:4,y:22),controlPoint1:.init(x:82,y:52),controlPoint2:.init(x:64,y:3))
        wave.close()
        shade(wave,[0x0877ab,0x143579])
    }
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.35).setStroke()
    base.lineWidth = 0.7
    base.stroke()
}
func chunk(_ type: String, _ data: Data) -> Data {
    var length = UInt32(data.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + data
}
// Finder decodes the small 1x slots as planar ARGB. Use literal runs of
// at most 128 samples per channel, with straight (unpremultiplied) RGB.
func smallIcon(_ bitmap: NSBitmapImageRep) -> Data {
    var planes = Array(repeating: [UInt8](), count: 4)
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
            let c = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            for (i, value) in [c.alphaComponent, c.redComponent, c.greenComponent, c.blueComponent].enumerated() {
                planes[i].append(UInt8(clamping: Int((value * 255).rounded())))
            }
        }
    }
    var data = Data("ARGB".utf8)
    for plane in planes {
        for start in stride(from: 0, to: plane.count, by: 128) {
            let run = plane[start..<min(start + 128, plane.count)]
            data.append(UInt8(run.count - 1))
            data.append(contentsOf: run)
        }
    }
    return data
}

// A valid NSImage can still contain corrupt thumbnails. Check every slot
// after macOS has decoded the finished ICNS, including both Retina scales.
func verify(_ icon: URL, originals: URL, files: [String]) throws {
    let decoded = destination.appendingPathComponent(UUID().uuidString + ".iconset")
    defer { try? FileManager.default.removeItem(at: decoded) }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "iconset", icon.path, "-o", decoded.path]
    try tool.run()
    tool.waitUntilExit()
    precondition(tool.terminationStatus == 0, "Cannot unpack \(icon.path)")
    func pixels(_ url: URL) throws -> [UInt8] {
        let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url))!
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(bitmap.cgImage!, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
    }
    for file in files {
        let expected = try pixels(originals.appendingPathComponent(file))
        let actual = try pixels(decoded.appendingPathComponent(file))
        precondition(expected.count == actual.count, "Invalid dimensions in \(file)")
        var difference = 0
        for i in actual.indices { difference += abs(Int(expected[i]) - Int(actual[i])) }
        // The legacy ARGB slots are color-converted by macOS. Permit up to
        // three levels of mean channel error there. PNG slots are lossless.
        let legacy = file == "icon_16x16.png" || file == "icon_32x32.png"
        if difference > (legacy ? 3 : 0) * actual.count {
            throw NSError(domain: "IconBuild", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Icon round-trip failed for \(icon.lastPathComponent) / \(file)"
            ])
        }
    }
    print("Verified \(files.count) sizes in \(icon.lastPathComponent)")
}

for name in ["Island", "Player"] {
    let tags = ["ic04","ic11","ic05","ic12","ic07","ic13","ic08","ic14","ic09","ic10"]
    var payload = Data()
    var files = [String]()
    let folder = destination.appendingPathComponent(name + ".iconset")
    try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
    for size in [16,32,128,256,512] {
        for scale in [1,2] {
            let n = size * scale
            let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            NSGraphicsContext.saveGraphicsState()
            let g = NSGraphicsContext(bitmapImageRep:rep)!
            NSGraphicsContext.current = g
            g.cgContext.scaleBy(x:CGFloat(n)/128,y:CGFloat(n)/128)
            artwork(player:name == "Player",pixels:n)
            NSGraphicsContext.restoreGraphicsState()
            let file = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
            let data = rep.representation(using:.png, properties:[:])!
            try data.write(to:folder.appendingPathComponent(file))
            payload += chunk(tags[files.count], size <= 32 && scale == 1 ? smallIcon(rep) : data)
            files.append(file)
        }
    }
    let output = destination.appendingPathComponent(name + ".icns")
    try chunk("icns", payload).write(to: output, options: .atomic)
    precondition(NSImage(contentsOf: output)?.isValid == true)
    try verify(output, originals: folder, files: files)
}
