import Foundation

public enum MediaKind: String, Codable, CaseIterable, Sendable {
    case screenshot = "截图"
    case recording = "录屏"

    public var fileExtension: String {
        switch self {
        case .screenshot: "png"
        case .recording: "mp4"
        }
    }
}

public struct RecordingOptions: Codable, Equatable, Sendable {
    public static let allowedBitRates = [4, 8, 16]
    public static let allowedLimits = [60, 180, 600]

    public var bitRateMbps: Int
    public var timeLimitSeconds: Int

    public init(bitRateMbps: Int = 8, timeLimitSeconds: Int = 180) {
        self.bitRateMbps = Self.allowedBitRates.contains(bitRateMbps) ? bitRateMbps : 8
        self.timeLimitSeconds = (10...1800).contains(timeLimitSeconds) ? timeLimitSeconds : 180
    }
}

public struct CapturedMedia: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let deviceName: String
    public let kind: MediaKind
    public let url: URL
    public let bytes: UInt64
    public let createdAt: Date
}

public final class RecordingSession: @unchecked Sendable {
    public let id = UUID()
    public let deviceName: String
    public let serial: String
    public let token: String
    public let remotePath: String
    public let startedAt: Date
    public let options: RecordingOptions
    public let process: Process
    private let errorFile: URL

    init(deviceName: String, serial: String, token: String, remotePath: String,
         startedAt: Date = Date(), options: RecordingOptions, process: Process, errorFile: URL) {
        self.deviceName = deviceName
        self.serial = serial
        self.token = token
        self.remotePath = remotePath
        self.startedAt = startedAt
        self.options = options
        self.process = process
        self.errorFile = errorFile
    }

    deinit {
        try? FileManager.default.removeItem(at: errorFile)
    }

    public var isRunning: Bool { process.isRunning }

    func errorOutput() -> String {
        guard let data = try? Data(contentsOf: errorFile) else { return "" }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cleanupTempLog() {
        try? FileManager.default.removeItem(at: errorFile)
    }
}

public enum MediaCapture {
    private static let pngHeader: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    private static let pngTrailer: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/青屿", isDirectory: true)
    }

    public static func validatePNG(_ data: Data) -> Bool {
        data.count >= pngHeader.count + pngTrailer.count
            && data.starts(with: pngHeader)
            && Array(data.suffix(pngTrailer.count)) == pngTrailer
    }

    public static func validateMP4(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 16), header.count >= 12 else { return false }
        let boxSize = (UInt32(header[0]) << 24) | (UInt32(header[1]) << 16) | (UInt32(header[2]) << 8) | UInt32(header[3])
        let boxType = String(decoding: header[4..<8], as: UTF8.self)
        guard boxType == "ftyp", boxSize >= 8 else { return false }
        let total = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        return total >= 32
    }

    public static func validateCustomPath(_ raw: String?) throws -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.hasPrefix("/"),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              !trimmed.split(separator: "/").contains("..") else {
            throw Issue("保存目录必须是有效的本机绝对路径。")
        }
        var isDir: ObjCBool = false
        let fm = FileManager.default
        if fm.fileExists(atPath: trimmed, isDirectory: &isDir) {
            guard isDir.boolValue else { throw Issue("所选路径是文件而非文件夹。") }
            let attrs = try? fm.attributesOfItem(atPath: trimmed)
            if attrs?[.type] as? FileAttributeType == .typeSymbolicLink {
                throw Issue("不支持将符号链接设为保存目录。")
            }
        }
        return trimmed
    }

    public static func prepareDirectory(customPath: String?) throws -> URL {
        let fm = FileManager.default
        let target: URL
        if let clean = try validateCustomPath(customPath) {
            target = URL(fileURLWithPath: clean, isDirectory: true)
        } else {
            target = defaultDirectory
        }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw Issue("保存路径已被同名普通文件占用：\(target.path)") }
            let attrs = try? fm.attributesOfItem(atPath: target.path)
            if attrs?[.type] as? FileAttributeType == .typeSymbolicLink {
                throw Issue("不支持将符号链接设为保存目录。")
            }
        } else {
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } catch {
                throw Issue("无法创建保存目录「\(target.path)」：\(error.localizedDescription)")
            }
        }
        guard fm.isWritableFile(atPath: target.path) else {
            throw Issue("保存目录不可写，请重新选择有写入权限的文件夹：\(target.path)")
        }
        return target.resolvingSymlinksInPath()
    }

    public static func timestampString(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    public static func uniqueDestination(in directory: URL, deviceName: String,
                                         kind: MediaKind, date: Date = Date()) throws -> URL {
        guard Android.valid(deviceName) else { throw Issue("设备名称格式无效。") }
        let stamp = timestampString(date)
        let baseName = "\(deviceName)_\(kind.rawValue)_\(stamp)"
        let ext = kind.fileExtension
        let fm = FileManager.default
        for attempt in 1...999 {
            let suffix = attempt == 1 ? "" : "-\(attempt)"
            let candidate = directory.appendingPathComponent("\(baseName)\(suffix).\(ext)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        throw Issue("同一秒内生成文件过多，请稍后重试。")
    }

    // AVD names are strictly ASCII [A-Za-z0-9_-], so "_截图_" and "_录屏_" delimit deviceName unambiguously.
    public static func parseFilename(_ filename: String) -> (deviceName: String, kind: MediaKind)? {
        let lower = filename.lowercased()
        for kind in MediaKind.allCases {
            let marker = "_\(kind.rawValue)_"
            let ext = "." + kind.fileExtension
            guard lower.hasSuffix(ext), let range = filename.range(of: marker) else { continue }
            let prefix = String(filename[..<range.lowerBound])
            guard Android.valid(prefix) else { continue }
            return (prefix, kind)
        }
        return nil
    }

    public static func listFiles(in directory: URL, forDevice deviceName: String? = nil) -> [CapturedMedia] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return []
        }
        var items = [CapturedMedia]()
        for url in urls {
            guard let parsed = parseFilename(url.lastPathComponent) else { continue }
            if let deviceName, parsed.deviceName != deviceName { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let size = UInt64(max(0, values.fileSize ?? 0))
            let created = values.creationDate ?? values.contentModificationDate ?? .distantPast
            items.append(CapturedMedia(deviceName: parsed.deviceName, kind: parsed.kind,
                                       url: url.resolvingSymlinksInPath(), bytes: size, createdAt: created))
        }
        return items.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return a.url.lastPathComponent > b.url.lastPathComponent
        }
    }
}

extension Android {
    public func saveScreenshot(on device: Device, customDirectory: String? = nil,
                               now: Date = Date()) throws -> CapturedMedia {
        guard device.ready, !device.conflict else { throw Issue("请先选择已就绪的设备。") }
        let directory = try MediaCapture.prepareDirectory(customPath: customDirectory)
        let data = try preview(on: device)
        guard MediaCapture.validatePNG(data) else {
            throw Issue("截图数据不完整，已取消保存。")
        }
        for _ in 0..<8 {
            let destination = try MediaCapture.uniqueDestination(
                in: directory, deviceName: device.name, kind: .screenshot, date: now
            )
            do {
                try data.write(to: destination, options: .withoutOverwriting)
                return CapturedMedia(
                    deviceName: device.name,
                    kind: .screenshot,
                    url: destination,
                    bytes: UInt64(data.count),
                    createdAt: now
                )
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw Issue("写入截图文件失败，请重试。")
    }

    public func startRecording(on device: Device, options: RecordingOptions = RecordingOptions()) throws -> RecordingSession {
        guard device.ready, !device.conflict, let serial = device.serial else {
            throw Issue("请先选择已就绪的设备。")
        }
        let target = try verified(device)
        _ = try adb(target + ["shell", "mkdir", "-p", "/sdcard/Movies"])

        let rawToken = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let token = String(rawToken.prefix(12))
        let remotePath = "/sdcard/Movies/island-rec-\(token).mp4"

        let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("island-rec-\(token).err")
        try Data().write(to: errURL)
        let errHandle = try FileHandle(forWritingTo: errURL)

        let p = Process()
        p.executableURL = root.appendingPathComponent("platform-tools/adb")
        p.arguments = target + [
            "shell", "screenrecord",
            "--bit-rate", "\(options.bitRateMbps)M",
            "--time-limit", String(options.timeLimitSeconds),
            remotePath
        ]
        var env = ProcessInfo.processInfo.environment
        env["ANDROID_HOME"] = root.path
        env["ANDROID_SDK_ROOT"] = root.path
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = errHandle
        p.standardError = errHandle
        p.terminationHandler = { _ in try? errHandle.close() }

        do {
            try p.run()
        } catch {
            try? errHandle.close()
            try? FileManager.default.removeItem(at: errURL)
            throw Issue("无法启动录屏进程：\(error.localizedDescription)")
        }

        // Brief probe catches immediate encoder/display errors before reporting active state.
        Thread.sleep(forTimeInterval: 0.25)
        if !p.isRunning {
            try? errHandle.close()
            let detail = (try? String(contentsOf: errURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try? FileManager.default.removeItem(at: errURL)
            _ = try? adb(target + ["shell", "rm", "-f", remotePath], timeout: 5)
            throw Issue(detail.isEmpty ? "Android 录屏未能启动，请确认设备画面已初始化。" : "录屏启动失败：\(detail)")
        }

        return RecordingSession(
            deviceName: device.name,
            serial: serial,
            token: token,
            remotePath: remotePath,
            options: options,
            process: p,
            errorFile: errURL
        )
    }

    public func stopRecording(_ session: RecordingSession, on device: Device,
                              customDirectory: String? = nil, now: Date = Date()) throws -> CapturedMedia {
        defer { session.cleanupTempLog() }
        guard device.name == session.deviceName else {
            throw Issue("录屏会话与目标设备不匹配。")
        }
        let directory = try MediaCapture.prepareDirectory(customPath: customDirectory)
        let target = try verified(device)

        if session.process.isRunning {
            // Send SIGINT inside Android so screenrecord flushes the MP4 moov index cleanly.
            let stopScript = "pkill -SIGINT -f 'island-rec-\(session.token)\\.mp4' 2>/dev/null || kill -2 $(pgrep -f 'island-rec-\(session.token)\\.mp4') 2>/dev/null || true"
            _ = try? adb(target + ["shell", stopScript], timeout: 5)
            for _ in 0..<32 {
                if !session.process.isRunning { break }
                Thread.sleep(forTimeInterval: 0.2)
            }
            if session.process.isRunning {
                session.process.terminate()
                session.process.waitUntilExit()
            }
        }

        // Wait briefly for Android guest VFS flush if screenrecord just exited.
        let waitScript = "for i in 1 2 3 4 5; do pgrep -f 'island-rec-\(session.token)\\.mp4' >/dev/null || break; sleep 0.2; done; ls -l '\(session.remotePath)' 2>/dev/null || echo MISSING"
        let check = (try? adb(target + ["shell", waitScript], timeout: 6)) ?? ""
        if check.contains("MISSING") {
            let reason = session.errorOutput()
            throw Issue(reason.isEmpty ? "未找到录屏生成的视频文件。" : "录屏异常中断：\(reason)")
        }

        let fm = FileManager.default
        let staging = directory.appendingPathComponent(".island-export-\(session.token).mp4")
        defer { try? fm.removeItem(at: staging) }
        if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) }

        do {
            _ = try adb(target + ["pull", session.remotePath, staging.path], timeout: 180)
        } catch {
            throw Issue("导出录屏视频失败（设备端临时文件仍保留在 \(session.remotePath)）：\n\(error.localizedDescription)")
        }

        guard MediaCapture.validateMP4(at: staging) else {
            _ = try? adb(target + ["shell", "rm", "-f", session.remotePath], timeout: 5)
            throw Issue("导出的视频文件头校验未通过（可能录制时长过短或编码未完成）。")
        }

        var exportedURL: URL?
        for _ in 0..<8 {
            let destination = try MediaCapture.uniqueDestination(
                in: directory, deviceName: device.name, kind: .recording, date: now
            )
            do {
                try fm.moveItem(at: staging, to: destination)
                exportedURL = destination
                break
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        guard let finalURL = exportedURL else {
            throw Issue("保存录屏文件失败，请检查目标目录。")
        }

        _ = try? adb(target + ["shell", "rm", "-f", session.remotePath], timeout: 6)
        let size = (try? fm.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        return CapturedMedia(
            deviceName: device.name,
            kind: .recording,
            url: finalURL,
            bytes: size,
            createdAt: now
        )
    }

    public func discardRecording(_ session: RecordingSession, on device: Device?) {
        if session.process.isRunning {
            if let device, let target = try? verified(device) {
                let stopScript = "pkill -SIGINT -f 'island-rec-\(session.token)\\.mp4' 2>/dev/null || true; rm -f '\(session.remotePath)' 2>/dev/null || true"
                _ = try? adb(target + ["shell", stopScript], timeout: 3)
            }
            session.process.terminate()
        }
        session.cleanupTempLog()
    }
}
