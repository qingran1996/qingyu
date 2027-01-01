import AppKit
import CryptoKit
import Foundation

public struct ShortcutLaunchRequest: Equatable, Identifiable, Sendable {
    public var id: String { "\(deviceName)::\(package)::\(nonce ?? "")" }
    public let deviceName: String
    public let package: String
    public let appTitle: String
    public let autoBoot: Bool
    public let nonce: String?

    public init(deviceName: String, package: String, appTitle: String? = nil,
                autoBoot: Bool = false, nonce: String? = nil) throws {
        guard Android.valid(deviceName) else {
            throw Issue("快捷方式指向的实例名称格式无效。")
        }
        guard Android.safePackage(package) else {
            throw Issue("快捷方式指向的应用包名格式无效。")
        }
        self.deviceName = deviceName
        self.package = package
        let trimmed = appTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.appTitle = trimmed.isEmpty ? package : String(trimmed.prefix(80))
        self.autoBoot = autoBoot
        self.nonce = nonce
    }

    public init(url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "island",
              components.host?.lowercased() == "launch" else {
            throw Issue("不支持的快捷方式链接。")
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        guard let device = value("device"), !device.isEmpty else {
            throw Issue("快捷方式缺少目标实例名称。")
        }
        guard let pkg = value("package"), !pkg.isEmpty else {
            throw Issue("快捷方式缺少目标应用包名。")
        }
        let bootFlag = value("boot")?.lowercased()
        let auto = (bootFlag == "auto" || bootFlag == "1" || bootFlag == "true")
        try self.init(
            deviceName: device,
            package: pkg,
            appTitle: value("title"),
            autoBoot: auto,
            nonce: value("nonce")
        )
    }

    public var launchURL: URL {
        var components = URLComponents()
        components.scheme = "island"
        components.host = "launch"
        components.queryItems = [
            URLQueryItem(name: "device", value: deviceName),
            URLQueryItem(name: "package", value: package),
            URLQueryItem(name: "title", value: appTitle),
            URLQueryItem(name: "boot", value: autoBoot ? "auto" : "prompt")
        ]
        return components.url!
    }
}

public struct CreatedShortcut: Equatable, Sendable {
    public let bundleURL: URL
    public let displayName: String
    public let bundleIdentifier: String
    public let request: ShortcutLaunchRequest
}

public enum ShortcutIcon {
    private static let icnsSlots: [(tag: String, size: Int, scale: Int)] = [
        ("ic04", 16, 1), ("ic11", 16, 2),
        ("ic05", 32, 1), ("ic12", 32, 2),
        ("ic07", 128, 1), ("ic13", 128, 2),
        ("ic08", 256, 1), ("ic14", 256, 2),
        ("ic09", 512, 1), ("ic10", 512, 2)
    ]

    public static func renderPreview(iconPNG: Data?, appTitle: String, badge: String?, pixels: Int = 128) -> NSImage? {
        guard let rep = try? renderBitmap(iconPNG: iconPNG, appTitle: appTitle, badge: badge, pixels: pixels) else {
            return nil
        }
        let img = NSImage(size: NSSize(width: pixels, height: pixels))
        img.addRepresentation(rep)
        return img
    }

    public static func writeICNS(iconPNG: Data?, appTitle: String, badge: String?, to outputURL: URL) throws {
        var payload = Data()
        for slot in icnsSlots {
            let px = slot.size * slot.scale
            let slotData = try autoreleasepool { () -> Data in
                let rep = try renderBitmap(iconPNG: iconPNG, appTitle: appTitle, badge: badge, pixels: px)
                if slot.size <= 32 && slot.scale == 1 {
                    return encodeLegacyARGB(rep)
                }
                guard let png = rep.representation(using: .png, properties: [:]) else {
                    throw Issue("无法编码快捷方式图标。")
                }
                return png
            }
            payload += icnsChunk(slot.tag, slotData)
        }
        let fileData = icnsChunk("icns", payload)
        try fileData.write(to: outputURL, options: .atomic)
        guard let verified = NSImage(contentsOf: outputURL), verified.isValid else {
            throw Issue("生成的快捷方式图标校验未通过。")
        }
    }

    private static func renderBitmap(iconPNG: Data?, appTitle: String, badge: String?, pixels: Int) throws -> NSBitmapImageRep {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw Issue("无法创建快捷方式图标画布。")
        }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let scale = CGFloat(pixels) / 128.0
        context.cgContext.scaleBy(x: scale, y: scale)
        context.imageInterpolation = .high

        let tileRect = NSRect(x: 10, y: 10, width: 108, height: 108)
        let squircle = NSBezierPath(roundedRect: tileRect, xRadius: 24, yRadius: 24)

        // Subtle macOS icon elevation shadow
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 2.2 * scale
        shadow.shadowOffset = NSSize(width: 0, height: -1.4 * scale)
        shadow.set()
        NSColor(srgbRed: 0.10, green: 0.18, blue: 0.24, alpha: 1).setFill()
        squircle.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        squircle.addClip()
        if let iconPNG, let appImage = NSImage(data: iconPNG), appImage.isValid {
            let backing = NSGradient(colors: [
                NSColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 1),
                NSColor(srgbRed: 0.91, green: 0.94, blue: 0.97, alpha: 1)
            ])
            backing?.draw(in: squircle, angle: -90)
            appImage.draw(in: tileRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else {
            let fallbackGrad = NSGradient(colors: [
                NSColor(srgbRed: 0.13, green: 0.82, blue: 0.76, alpha: 1),
                NSColor(srgbRed: 0.04, green: 0.52, blue: 0.72, alpha: 1),
                NSColor(srgbRed: 0.07, green: 0.23, blue: 0.48, alpha: 1)
            ])
            fallbackGrad?.draw(in: squircle, angle: -72)
            let symbol = monogram(for: appTitle)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 52, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.95)
            ]
            let attributed = NSAttributedString(string: symbol, attributes: attrs)
            let sz = attributed.size()
            attributed.draw(at: NSPoint(x: tileRect.midX - sz.width / 2, y: tileRect.midY - sz.height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.32).setStroke()
        squircle.lineWidth = 0.8
        squircle.stroke()

        if let cleanBadge = badge?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanBadge.isEmpty {
            let small = pixels <= 32
            let box = small
                ? NSRect(x: 30, y: 4, width: 92, height: 62)
                : NSRect(x: 56, y: 4, width: 68, height: 44)
            let pill = NSBezierPath(roundedRect: box, xRadius: 13, yRadius: 13)
            NSColor(srgbRed: 0.04, green: 0.16, blue: 0.21, alpha: 1).setFill()
            pill.fill()
            NSColor.white.setStroke()
            pill.lineWidth = 2.8
            pill.stroke()

            let maxFontByWidth = (box.width - 8) / max(1, CGFloat(cleanBadge.count) * 0.68)
            let fontSize = min(box.height * 0.72, maxFontByWidth)
            let badgeText = NSAttributedString(string: cleanBadge, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy),
                .foregroundColor: NSColor.white
            ])
            let bSize = badgeText.size()
            badgeText.draw(at: NSPoint(x: box.midX - bSize.width / 2, y: box.midY - bSize.height / 2))
        }

        return bitmap
    }

    private static func monogram(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            return String(first).uppercased()
        }
        return "A"
    }

    private static func icnsChunk(_ type: String, _ data: Data) -> Data {
        var length = UInt32(data.count + 8).bigEndian
        return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + data
    }

    // Finder expects planar RLE ARGB for 16x16 and 32x32 1x slots.
    private static func encodeLegacyARGB(_ bitmap: NSBitmapImageRep) -> Data {
        var planes = Array(repeating: [UInt8](), count: 4)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let c = (bitmap.colorAt(x: x, y: y) ?? .clear).usingColorSpace(.sRGB) ?? .clear
                let channels = [c.alphaComponent, c.redComponent, c.greenComponent, c.blueComponent]
                for (i, val) in channels.enumerated() {
                    planes[i].append(UInt8(clamping: Int((val * 255).rounded())))
                }
            }
        }
        var out = Data("ARGB".utf8)
        for plane in planes {
            for start in stride(from: 0, to: plane.count, by: 128) {
                let run = plane[start..<min(start + 128, plane.count)]
                out.append(UInt8(run.count - 1))
                out.append(contentsOf: run)
            }
        }
        return out
    }
}

public enum AppShortcut {
    public static let bundleIDPrefix = "local.island.Android.Shortcut."

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
    }

    public static func validateCustomDirectory(_ raw: String?) throws -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.hasPrefix("/"),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              !trimmed.split(separator: "/").contains("..") else {
            throw Issue("快捷方式保存目录必须是有效的本机绝对路径。")
        }
        var isDir: ObjCBool = false
        let fm = FileManager.default
        if fm.fileExists(atPath: trimmed, isDirectory: &isDir) {
            guard isDir.boolValue else { throw Issue("所选路径是文件而非文件夹。") }
            let attrs = try? fm.attributesOfItem(atPath: trimmed)
            if attrs?[.type] as? FileAttributeType == .typeSymbolicLink {
                throw Issue("不支持将符号链接设为快捷方式保存目录。")
            }
        }
        return trimmed
    }

    public static func prepareDirectory(customPath: String?) throws -> URL {
        let fm = FileManager.default
        let target: URL
        if let clean = try validateCustomDirectory(customPath) {
            target = URL(fileURLWithPath: clean, isDirectory: true)
        } else {
            target = defaultDirectory
        }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw Issue("快捷方式保存路径已被同名文件占用：\(target.path)") }
            let attrs = try? fm.attributesOfItem(atPath: target.path)
            if attrs?[.type] as? FileAttributeType == .typeSymbolicLink {
                throw Issue("不支持将符号链接设为快捷方式保存目录。")
            }
        } else {
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } catch {
                throw Issue("无法创建快捷方式目录「\(target.path)」：\(error.localizedDescription)")
            }
        }
        guard fm.isWritableFile(atPath: target.path) else {
            throw Issue("快捷方式目录不可写，请重新选择有写入权限的文件夹：\(target.path)")
        }
        return target.resolvingSymlinksInPath()
    }

    public static func sanitizeNameComponent(_ raw: String, maxLength: Int = 40) -> String {
        var scalars = [Character]()
        for ch in raw {
            if ch == "/" || ch == ":" || ch == "\\" || ch.isNewline {
                scalars.append(" ")
            } else if ch.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                scalars.append(ch)
            }
        }
        let collapsed = String(scalars)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return String(collapsed.prefix(maxLength))
    }

    public static func instanceSuffix(deviceName: String, identity: PlayerIdentity?) -> String {
        if let identity {
            if let custom = identity.title.map({ sanitizeNameComponent($0, maxLength: 24) }), !custom.isEmpty {
                return "\(identity.badge) \(custom)"
            }
            return "\(identity.badge) \(deviceName)"
        }
        return deviceName
    }

    public static func displayName(appTitle: String, package: String,
                                   deviceName: String, identity: PlayerIdentity?) -> String {
        let cleanTitle = sanitizeNameComponent(appTitle, maxLength: 40)
        let appPart = cleanTitle.isEmpty ? sanitizeNameComponent(package, maxLength: 40) : cleanTitle
        let instPart = instanceSuffix(deviceName: deviceName, identity: identity)
        return "\(appPart) · \(instPart)"
    }

    public static func bundleIdentifier(deviceName: String, package: String) -> String {
        let digest = SHA256.hash(data: Data("\(deviceName)::\(package)".utf8))
            .prefix(10)
            .map { String(format: "%02x", $0) }
            .joined()
        return bundleIDPrefix + digest
    }

    private static func canOverwriteExistingBundle(at url: URL, deviceName: String, package: String) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType != .typeSymbolicLink else {
            return false
        }
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID.hasPrefix(bundleIDPrefix),
              plist["IslandShortcutDevice"] as? String == deviceName,
              plist["IslandShortcutPackage"] as? String == package else {
            return false
        }
        return true
    }

    private static func resolveDestinationBundle(in directory: URL, baseDisplayName: String,
                                                 deviceName: String, package: String) throws -> (url: URL, finalName: String) {
        let fm = FileManager.default
        for attempt in 1...99 {
            let candidateName = attempt == 1 ? baseDisplayName : "\(baseDisplayName) \(attempt)"
            let candidateURL = directory.appendingPathComponent("\(candidateName).app", isDirectory: true)
            if !fm.fileExists(atPath: candidateURL.path) {
                return (candidateURL, candidateName)
            }
            if canOverwriteExistingBundle(at: candidateURL, deviceName: deviceName, package: package) {
                return (candidateURL, candidateName)
            }
        }
        throw Issue("目标目录中同名应用包过多，请清理后重试。")
    }

    public static func create(
        request: ShortcutLaunchRequest,
        identity: PlayerIdentity?,
        iconPNG: Data?,
        customDirectory: String? = nil,
        launcherExecutable: URL? = nil,
        hostAppBundleURL: URL? = nil,
        hostBundleIdentifier: String = "local.island.Android",
        codesign: Bool = true
    ) throws -> CreatedShortcut {
        let directory = try prepareDirectory(customPath: customDirectory)
        let helper = launcherExecutable ?? Bundle.main.url(forAuxiliaryExecutable: "ShortcutLauncher")
        guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw Issue("缺少快捷方式启动器（ShortcutLauncher），请重新构建青屿应用包。")
        }

        let baseName = displayName(
            appTitle: request.appTitle,
            package: request.package,
            deviceName: request.deviceName,
            identity: identity
        )
        let resolved = try resolveDestinationBundle(
            in: directory,
            baseDisplayName: baseName,
            deviceName: request.deviceName,
            package: request.package
        )
        let bundleID = bundleIdentifier(deviceName: request.deviceName, package: request.package)

        let fm = FileManager.default
        let stageURL = directory.appendingPathComponent(".island-shortcut-\(UUID().uuidString).app", isDirectory: true)
        defer { try? fm.removeItem(at: stageURL) }

        let contentsURL = stageURL.appendingPathComponent("Contents", isDirectory: true)
        let macosURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: macosURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        let execDest = macosURL.appendingPathComponent("ShortcutLauncher")
        try fm.copyItem(at: helper, to: execDest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execDest.path)

        let iconDest = resourcesURL.appendingPathComponent("ShortcutIcon.icns")
        try ShortcutIcon.writeICNS(
            iconPNG: iconPNG,
            appTitle: request.appTitle,
            badge: identity?.badge,
            to: iconDest
        )

        let detectedHostApp: String = {
            if let explicit = hostAppBundleURL {
                return explicit.path
            }
            let mainURL = Bundle.main.bundleURL
            if mainURL.pathExtension.lowercased() == "app" {
                return mainURL.path
            }
            return ""
        }()

        let cfgLines = [
            request.launchURL.absoluteString,
            detectedHostApp,
            hostBundleIdentifier
        ].joined(separator: "\n") + "\n"
        try Data(cfgLines.utf8).write(to: resourcesURL.appendingPathComponent("launch.cfg"), options: .atomic)

        let plist: [String: Any] = [
            "CFBundleName": resolved.finalName,
            "CFBundleDisplayName": resolved.finalName,
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": "ShortcutLauncher",
            "CFBundleIconFile": "ShortcutIcon.icns",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1.0",
            "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
            "IslandShortcutVersion": 1,
            "IslandShortcutDevice": request.deviceName,
            "IslandShortcutPackage": request.package,
            "IslandShortcutAppName": request.appTitle,
            "IslandShortcutBadge": identity?.badge ?? "",
            "IslandShortcutAutoBoot": request.autoBoot,
            "IslandShortcutURL": request.launchURL.absoluteString
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"), options: .atomic)

        if codesign {
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", stageURL.path]
            sign.standardOutput = FileHandle.nullDevice
            sign.standardError = FileHandle.nullDevice
            try sign.run()
            sign.waitUntilExit()
            guard sign.terminationStatus == 0 else {
                throw Issue("快捷方式签名校验失败，请检查系统 codesign 工具。")
            }
        }

        if fm.fileExists(atPath: resolved.url.path) {
            _ = try fm.replaceItemAt(resolved.url, withItemAt: stageURL)
        } else {
            try fm.moveItem(at: stageURL, to: resolved.url)
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: resolved.url.path)

        return CreatedShortcut(
            bundleURL: resolved.url,
            displayName: resolved.finalName,
            bundleIdentifier: bundleID,
            request: request
        )
    }
}
