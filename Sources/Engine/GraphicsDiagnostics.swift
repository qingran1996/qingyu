import Foundation
import ImageIO
import CoreGraphics

struct GraphicsDiagnostics {
    static func capabilities(_ gles: String, features: String, display: String) -> String {
        let version = Int(gles).flatMap { $0 > 0 ? $0 : nil }.map { "\($0 >> 16).\($0 & 65535)" } ?? "未知"
        let vk = features.contains("feature:android.hardware.vulkan.version=") ? "已声明" : "未确认"
        let astc = display.lowercased().contains("texture_compression_astc") ? "合成器已声明" : "未确认"
        return "OpenGL ES \(version) · Vulkan \(vk) · ASTC \(astc)（设备信息不保证应用支持）"
    }

    static func dark(_ png: Data) -> Bool? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                                      bytesPerRow: 48, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 48))
        // Exclude status and navigation bars.
        var bright = 0
        for y in 5..<43 {
            for x in 3..<45 where bytes[y * 48 + x] > 12 { bright += 1 }
        }
        return bright < 16
    }

    static func screen(foreground: () -> Bool, capture: () -> Data?) -> String {
        for frame in 0..<2 {
            if frame == 1 { Thread.sleep(forTimeInterval: 0.6) }
            guard foreground(), let data = capture(), foreground(), let black = dark(data) else {
                return "黑屏未确认（非前台或画面不可读）"
            }
            if !black { return "采样时画面非全黑" }
        }
        return "疑似黑屏（连续两帧近黑，请排除加载画面和受保护内容）"
    }

    static func crash(_ logs: String, package: String) -> [String] {
        let lines = logs.components(separatedBy: .newlines)
        var result = [String]()
        if lines.contains(where: { $0.contains("Process: \(package), PID:") || $0.contains("Process: \(package):") }) {
            result.append("历史闪退（AndroidRuntime）")
        }
        if lines.contains(where: { $0.contains(">>> \(package) <<<") || $0.contains(">>> \(package):") }) {
            result.append("历史闪退（Native）")
        }
        return result
    }

    private static let patterns = [
        ("OpenGL ES", #"gl_invalid|gl_out_of_memory|egl_bad|gl ?error|egl ?error|gles.*(fail|error)"#),
        ("Vulkan", #"vk_error|vulkan.*(error|fail|unsupported|not supported)"#),
        ("ASTC 纹理", #"astc.*(fail|error|unsupported|not supported|missing|invalid)|(unsupported|not support|fail|invalid).*astc"#),
        ("着色器", #"(shader|glsl|compileprogram).*(fail|error|invalid)|(fail|error).*shader"#),
        ("GPU 渲染", #"gpu fault|gpu hang|context lost|device_lost|framebuffer.*(fail|incomplete)|colorbuffer.*fail|black screen"#),
        ("内存不足", #"out of memory|outofmemoryerror|allocation failed|out_of_memory"#),
        ("存储不足", #"enospc|no space left"#),
        ("闪退", #"fatal exception|fatal signal|sigsegv|sigabrt"#),
        ("资源加载", #"failed to (load|decode|open)|crc error|resource error|unsupported format"#)
    ]
    private(set) var categories = [String]()
    private(set) var evidence = [String]()
    private var seen = Set<String>()

    mutating func scan(_ logs: String) {
        for entry in logs.split(whereSeparator: \.isNewline) {
            guard let delimiter = entry.range(of: "): ") else { continue }
            let body = String(entry[delimiter.upperBound...])
            let text = body.lowercased()
            guard !text.contains("registered type"), !text.contains("binary shader cache exist"),
                  text.range(of: #"https?:|token|password|cookie|authorization|session|account|phone|openid|login|uid=|email|@|bearer|signature|secret"#, options: .regularExpression) == nil,
                  seen.insert(body).inserted else { continue }
            var matched = false
            for (name, pattern) in Self.patterns where text.range(of: pattern, options: .regularExpression) != nil {
                matched = true
                if !categories.contains(name) { categories.append(name) }
            }
            if evidence.count < 160 && (matched || text.range(of: #"angle|graphicsenvironment|gl_renderer|gl_vendor|vulkan|shader|texture|framebuffer|astc|etc2|colorbuffer|glsl|decompress"#, options: .regularExpression) != nil) {
                evidence.append(String(body.prefix(360)))
            }
        }
    }
}

extension Android {
    @discardableResult
    public func diagnose(_ package: String, on d: Device) throws -> URL {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Island")
        let report = try diagnosticReport(package, on: d)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("diagnostic-\(package).txt")
        try report.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func diagnosticReport(_ package: String, on d: Device) throws -> String {
        let match = try compatibility(package, on: d)
        let target = try verified(d)
        func shell(_ args: String...) -> String {
            (try? adb(target + ["shell"] + args)) ?? ""
        }
        let display = shell("dumpsys", "SurfaceFlinger")
        let caps = GraphicsDiagnostics.capabilities(shell("getprop", "ro.opengles.version"),
                                                     features: shell("pm", "list", "features"), display: display)
        var lines = [d.name, d.serial ?? "", package, match.environment, match.note, caps]
        if let drivers = try? gameDrivers(on: d) {
            lines.append("驱动偏好 · " + (drivers[package] ?? .system).label)
        }
        let pids = shell("pidof", package).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        var scan = GraphicsDiagnostics()
        if pids.isEmpty { lines.append("未找到运行进程，跳过画面和进程日志采集。") }
        else {
            lines.append(GraphicsDiagnostics.screen(foreground: {
                shell("dumpsys", "window").components(separatedBy: .newlines)
                    .contains { $0.contains("mCurrentFocus=Window{") && $0.contains(" \(package)/") }
            }, capture: { try? preview(on: d) }))
        }
        for pid in pids {
            lines.append("PID \(pid)")
            if let logs = try? adb(target + ["logcat", "-d", "-t", "2000", "--pid=\(pid)", "-v", "brief"]) {
                scan.scan(logs)
            } else { lines.append("进程日志不可读") }
        }
        if let crashes = try? adb(target + ["logcat", "-b", "crash", "-d", "-t", "500", "-v", "brief"]) {
            lines += GraphicsDiagnostics.crash(crashes, package: package)
        } else { lines.append("闪退记录不可读") }
        lines.append(scan.categories.isEmpty ? "可用进程日志未命中异常规则" : "异常线索 · " + scan.categories.joined(separator: "、"))
        if !scan.categories.isEmpty {
            lines.append("建议先保存游戏进度，在「游戏配置」中恢复系统默认并重启，再用同一场景对比。")
        }
        lines.append(shell("df", "-h", "/data"))
        lines += display.components(separatedBy: .newlines).filter { $0.contains("GLES:") }.prefix(2)
        lines += shell("cat", "/proc/meminfo").components(separatedBy: .newlines)
            .filter { $0.hasPrefix("MemTotal:") || $0.hasPrefix("MemAvailable:") }
        return (lines + scan.evidence).joined(separator: "\n")
    }
}
