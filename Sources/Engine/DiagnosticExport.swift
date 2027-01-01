import Foundation

extension InstanceLogs {
    // Export only known categories, never untrusted log lines, command arguments, or environment values.
    static func indicators(_ text: String) -> [String] {
        let rules = [
            ("failed to load snapshot", "快照加载失败"), ("starting from scratch", "模拟器自行冷启动"),
            ("successfully loaded snapshot", "快照已载入"), ("boot completed in", "Android 已开机"),
            ("out of memory", "内存不足"), ("no space left", "磁盘空间不足"),
            ("address already in use", "端口占用"), ("device offline", "ADB 离线"),
            ("failed to initialize vulkan", "Vulkan 初始化失败"), ("segmentation fault", "进程段错误"),
            ("panic:", "模拟器严重错误")
        ]
        let lower = text.lowercased()
        return rules.compactMap { lower.contains($0.0) ? $0.1 : nil }
    }

    public func export(device: String, to destination: URL) throws {
        guard Android.valid(device), destination.isFileURL, destination.pathExtension.lowercased() == "zip" else {
            throw Issue("请选择实例和 ZIP 保存位置。")
        }
        let logs = try entries().filter { $0.device == device }.prefix(5)
        guard !logs.isEmpty else { throw Issue("该实例还没有运行日志。") }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = temp.appendingPathComponent("QingYu")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let meta = Bundle.main.infoDictionary
        let version = meta?["CFBundleShortVersionString"] as? String ?? "—"
        let build = meta?["CFBundleVersion"] as? String ?? "—"
        let date = ISO8601DateFormatter()
        let summary = """
        青屿 \(version)（构建 \(build)）
        实例  \(device)
        系统  \(ProcessInfo.processInfo.operatingSystemVersionString)
        生成时间  \(date.string(from: Date()))
        最近 \(logs.count) 次运行，每次仅从末尾 512 KiB 提取已知事件。未包含原始日志或快照。
        """
        try summary.write(to: folder.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        for (i, log) in logs.enumerated() {
            guard let file = openLog(log.url) else { throw Issue("日志已变化，请刷新后重新导出。") }
            defer { try? file.close() }
            let events = Self.indicators(try Self.tail(file, limit: 512 * 1024))
            let state = log.active ? "运行中" : log.exitSummary ?? "未记录退出状态"
            let detail = """
            最后修改  \(date.string(from: log.modified))
            日志大小  \(log.bytes) 字节
            状态  \(state)
            事件  \(events.isEmpty ? "未匹配已知事件" : events.joined(separator: "、"))
            """
            try detail.write(to: folder.appendingPathComponent("run-\(i + 1).txt"), atomically: true, encoding: .utf8)
        }
        let zip = temp.appendingPathComponent("report.zip")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-c", "-k", "--norsrc", "--keepParent", folder.path, zip.path]
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Issue("无法压缩诊断报告。") }
        try Data(contentsOf: zip).write(to: destination, options: .atomic)
    }

    public static var snapshotRoot: URL {
        AVDStore.standard.base.appendingPathComponent(".island-snapshot-recovery", isDirectory: true)
    }
}
