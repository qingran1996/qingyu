import Foundation

public struct InstanceLog: Identifiable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let device: String
    public let modified: Date
    public let bytes: Int64
    public let active: Bool
    public let exitSummary: String?
}

public struct InstanceLogs: Sendable {
    public static let standard = InstanceLogs(root: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Island/Instances", isDirectory: true))
    public static let daysKey = "IslandLogRetentionDays"
    public static let sizeKey = "IslandLogLimitMiB"
    public static let days = [7, 14, 30, 90]
    public static let sizes = [64, 128, 256, 512, 1024]
    public let root: URL

    public init(root: URL) { self.root = root }

    private func realDirectory(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return info.isDirectory == true && info.isSymbolicLink != true
    }

    func directory(_ name: String) throws -> URL {
        guard Android.valid(name) else { throw Issue("实例名称无法用于日志目录。") }
        let fm = FileManager.default
        let folder = root.appendingPathComponent(name, isDirectory: true)
        for path in [root, folder] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard realDirectory(path) else { throw Issue("日志目录不能是符号链接。") }
        }
        return folder
    }

    // The emulator inherits this descriptor. A second manager must not prune its open log.
    static func attach(_ handle: FileHandle, to process: Process) throws {
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw Issue("无法锁定当前运行日志。") }
        process.terminationHandler = { child in
            defer { flock(handle.fileDescriptor, LOCK_UN) }
            let kind = child.terminationReason == .uncaughtSignal ? "signal" : "exit"
            let record = "\n[Island] \(kind)=\(child.terminationStatus)\n"
            try? handle.write(contentsOf: Data(record.utf8))
        }
    }

    func openLog(_ url: URL) -> FileHandle? {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              Android.valid(folder.lastPathComponent), realDirectory(root), realDirectory(folder),
              url.pathExtension == "log", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            try? handle.close()
            return nil
        }
        return handle
    }

    static func tail(_ handle: FileHandle, limit: Int) throws -> String {
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: size > limit ? size - UInt64(limit) : 0)
        return String(decoding: try handle.read(upToCount: limit) ?? Data(), as: UTF8.self)
    }

    private func entry(_ url: URL) -> InstanceLog? {
        guard let handle = openLog(url) else { return nil }
        defer { try? handle.close() }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        let active = flock(handle.fileDescriptor, LOCK_SH | LOCK_NB) != 0
        var summary: String?
        if !active, let tail = try? Self.tail(handle, limit: 128),
           let line = tail.split(separator: "\n").last {
            if line.hasPrefix("[Island] signal="), let n = Int32(line.dropFirst("[Island] signal=".count)) {
                summary = "终止信号 \(n)"
            } else if line.hasPrefix("[Island] exit="), let n = Int32(line.dropFirst("[Island] exit=".count)) {
                summary = n == 0 ? "正常退出" : "退出码 \(n)"
            }
        }
        return InstanceLog(url: url, device: url.deletingLastPathComponent().lastPathComponent,
                           modified: date, bytes: Int64(size), active: active, exitSummary: summary)
    }

    public func entries() throws -> [InstanceLog] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        guard realDirectory(root) else { throw Issue("日志目录不可用。") }
        var records = [InstanceLog]()
        for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where Android.valid(folder.lastPathComponent) && realDirectory(folder) {
            for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                if let record = entry(url) { records.append(record) }
            }
        }
        return records.sorted { $0.modified > $1.modified }
    }

    @discardableResult
    public func prune(days: Int, limit: Int64, now: Date = Date()) throws -> Int {
        guard days > 0, limit > 0 else { throw Issue("无效的日志保留设置。") }
        let logs = try entries()
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        var total = logs.reduce(Int64(0)) { $0 + $1.bytes }
        var removed = 0
        for item in logs.reversed() where !item.active && (item.modified < cutoff || total > limit) {
            guard let handle = openLog(item.url) else { continue }
            defer { try? handle.close() }
            var fdInfo = stat(), pathInfo = stat()
            guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0,
                  fstat(handle.fileDescriptor, &fdInfo) == 0, lstat(item.url.path, &pathInfo) == 0,
                  fdInfo.st_dev == pathInfo.st_dev, fdInfo.st_ino == pathInfo.st_ino,
                  fdInfo.st_size == item.bytes else { continue }
            try FileManager.default.removeItem(at: item.url)
            total -= item.bytes
            removed += 1
        }
        return removed
    }

    public func maintain() throws -> Int {
        let savedDays = UserDefaults.standard.integer(forKey: Self.daysKey)
        let savedSize = UserDefaults.standard.integer(forKey: Self.sizeKey)
        return try prune(days: Self.days.contains(savedDays) ? savedDays : 30,
                         limit: Int64(Self.sizes.contains(savedSize) ? savedSize : 256) * 1_048_576)
    }
}
