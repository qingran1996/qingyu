import Foundation

public struct ManagedBoot: Sendable {
    public let process: Process
    public let snapshot: SnapshotAttempt?
}

/// A protected loading attempt belongs to exactly one launch and its unique log.
public struct SnapshotAttempt: Sendable {
    public let name: String
    public let backup: URL
    public let log: URL

    public enum Outcome: Equatable {
        case unknown, loaded
        case failed(reason: String, nativeColdBoot: Bool)

        public func shouldRetry(exitedAbnormally: Bool, wasReady: Bool, stopRequested: Bool,
                                offline: Bool) -> Bool {
            guard case .failed(_, false) = self else { return false }
            return exitedAbnormally && !wasReady && !stopRequested && offline
        }
    }

    static func protect(directory: URL, name: String, log: URL) throws -> Self {
        guard SnapshotEntry.validName(name) else { throw Issue("快照名称无效。") }
        let fm = FileManager.default
        let source = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard source.isDirectory == true, source.isSymbolicLink != true else {
            throw Issue("无法核实快照所在的 AVD 目录，已取消加载。")
        }
        let root = directory.deletingLastPathComponent().appendingPathComponent(".island-snapshot-recovery")
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Issue("快照保护目录不能是符号链接。")
        }
        let backup = root.appendingPathComponent(directory.lastPathComponent + "-" + UUID().uuidString)
        // clonefile duplicates the directory tree while sharing unmodified APFS blocks.
        // The QCOW tags, encryption keys and RAM must come from the same offline state.
        guard clonefile(directory.path, backup.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw Issue("无法创建快照保护副本，已取消加载。请检查 APFS 支持及剩余空间，或选择冷启动。")
        }
        return Self(name: name, backup: backup, log: log)
    }

    public func discardTemporaryCopy() {
        try? FileManager.default.removeItem(at: backup)
    }

    public func outcome() -> Outcome {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return .unknown }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 512 * 1024) else { return .unknown }
        return Self.classify(String(decoding: data, as: UTF8.self), name: name)
    }

    static func classify(_ text: String, name: String) -> Outcome {
        let tag = "'\(name.lowercased())'"
        var loading = false
        var failed = false
        var reason = "快照加载失败"
        var native = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.lowercased()
            if line.contains("successfully loaded snapshot " + tag) { return .loaded }
            if line.contains("loading snapshot " + tag) { loading = true }
            if line.contains("failed to load snapshot " + tag) ||
                line.contains("could not load snapshot " + tag) ||
                (loading && line.contains("failed to load snapshot, because")) {
                failed = true
            }
            guard loading || failed else { continue }
            if line.contains("does not have the requested snapshot") || line.contains("snapshot not found") {
                reason = "缺少快照数据"
            } else if line.contains("different renderer") || line.contains("snapshot was created with gfxstream") {
                reason = "快照与当前渲染器不匹配"
            } else if line.contains("snapshot") && (line.contains("corrupt") || line.contains("invalid snapshot")) {
                reason = "快照数据损坏或无效"
            } else if line.contains("different hardware") || line.contains("different configuration") {
                reason = "快照与设备配置不匹配"
            }
            if line.contains("starting from scratch") || line.contains("performing a full startup") ||
                line.contains("boot completed in") { native = true }
        }
        return failed ? .failed(reason: reason, nativeColdBoot: native) : .unknown
    }
}
