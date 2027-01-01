import Foundation

private struct MigrationFile: Equatable {
    let path: String
    let size: UInt64
    let modified: Date
    let inode: UInt64
}

extension AVDStore {
    private func inventory(_ source: URL, prefix: String = "") throws -> [MigrationFile] {
        let fm = FileManager.default
        var result = [MigrationFile]()
        for name in try fm.contentsOfDirectory(atPath: source.path).sorted() {
            let path = prefix + name
            if name.hasSuffix(".lock") || name.hasSuffix(".tmp") || name == ".DS_Store" ||
                ["hardware-qemu.ini", "emu-launch-params.txt", "tmpAdbCmds", "initrd"].contains(path) { continue }
            let file = source.appendingPathComponent(name)
            let attrs = try fm.attributesOfItem(atPath: file.path)
            switch attrs[.type] as? FileAttributeType {
            case .typeDirectory:
                result += try inventory(file, prefix: path + "/")
            case .typeRegular:
                guard let size = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date,
                      let inode = attrs[.systemFileNumber] as? NSNumber else { throw Issue("无法检查文件：\(path)") }
                result.append(MigrationFile(path: path, size: size.uint64Value, modified: date, inode: inode.uint64Value))
            default: throw Issue("不能迁移外链或特殊文件：\(path)")
            }
        }
        return result
    }

    func migrate(_ device: Device, to parent: URL, progress: ((String) -> Void)? = nil,
                 validate: (URL, Data) throws -> Void) throws -> URL {
        let fm = FileManager.default
        guard Android.valid(device.name), !device.conflict, parent.isFileURL else { throw Issue("设备或迁移位置无效。") }
        let descriptor = base.appendingPathComponent(device.name + ".ini")
        guard try fm.attributesOfItem(atPath: descriptor.path)[.type] as? FileAttributeType == .typeRegular else {
            throw Issue("设备描述符必须是普通文件。")
        }
        let original = try Data(contentsOf: descriptor)
        let source = try offline(device).resolvingSymlinksInPath().standardizedFileURL
        let folder = parent.resolvingSymlinksInPath().standardizedFileURL
        let target = folder.appendingPathComponent(device.name + ".avd", isDirectory: true)
        guard folder.path != source.path, !folder.path.hasPrefix(source.path + "/"),
              !folder.pathComponents.contains(where: { $0.lowercased().hasSuffix(".avd") }),
              target.path.utf8.count < 1024, target.path.rangeOfCharacter(from: .controlCharacters) == nil,
              fm.isWritableFile(atPath: folder.path), fm.isWritableFile(atPath: base.path),
              !fm.fileExists(atPath: target.path) else {
            throw Issue("请选择可写的父目录，不能位于设备内部或已有同名设备。")
        }
        let files = try inventory(source)
        guard files.contains(where: { $0.path == "config.ini" }) else { throw Issue("缺少设备配置。") }
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        var remaining = UInt64(max(0, free))
        for file in files {
            guard remaining >= file.size else { throw Issue("目标卷剩余空间不足。") }
            remaining -= file.size
        }
        guard remaining >= 512 * 1024 * 1024 else { throw Issue("目标卷需额外保留 512 MiB 用于启动验证。") }
        guard let text = String(data: original, encoding: .utf8) else { throw Issue("无法读取设备描述符。") }
        let fields = text.split(whereSeparator: \.isNewline).filter {
            let key = $0.prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces)
            return key != "path" && key != "path.rel"
        }
        let updated = Data((fields.joined(separator: "\n") + "\npath=" + target.path + "\n").utf8)
        func checkSource() throws {
            try Task.checkCancellation()
            guard try Data(contentsOf: descriptor) == original,
                  try offline(device).resolvingSymlinksInPath().standardizedFileURL.path == source.path,
                  try inventory(source) == files else { throw Issue("源设备已启动或文件有变化，取消迁移。") }
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // A removable volume can disappear or be replaced during a long copy.
        // URL resource identifiers may be cached. Pin the directory and compare live entries.
        let fd = open(target.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Issue("目标目录无法打开。") }
        defer { close(fd) }
        func stillOwnTarget() -> Bool {
            var pinned = stat()
            var current = stat()
            return fstat(fd, &pinned) == 0 && lstat(target.path, &current) == 0 &&
                pinned.st_dev == current.st_dev && pinned.st_ino == current.st_ino
        }
        var committed = false
        defer {
            if !committed && stillOwnTarget() && !inUse(target) { try? fm.removeItem(at: target) }
        }
        var hashes = [String: String]()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            guard stillOwnTarget() else { throw Issue("目标目录已断开或被替换。") }
            progress?("复制并核验 \(index + 1)/\(files.count) · \(file.path)")
            let from = source.appendingPathComponent(file.path)
            let to = target.appendingPathComponent(file.path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: to)
            let hash = try ChunkedSHA256.hash(fileAt: from)
            guard hash.logicalBytes == file.size, try ChunkedSHA256.hash(fileAt: to).sha256 == hash.sha256 else {
                throw Issue("迁移副本校验失败：\(file.path)")
            }
            hashes[file.path] = hash.sha256
        }
        try checkSource()
        progress?("正在从新位置只读冷启动，核对 Android 和 ADB…")
        try validate(target, updated)
        guard stillOwnTarget(), !inUse(target) else { throw Issue("验证进程未退出，保留原路径。") }
        progress?("正在复查数据并切换设备路径…")
        // The emulator may write preferences even when disks are opened read-only.
        for file in files {
            guard stillOwnTarget() else { throw Issue("目标目录已断开或被替换。") }
            let to = target.appendingPathComponent(file.path)
            if try ChunkedSHA256.hash(fileAt: to).sha256 != hashes[file.path] {
                try fm.removeItem(at: to)
                try fm.copyItem(at: source.appendingPathComponent(file.path), to: to)
                guard try ChunkedSHA256.hash(fileAt: to).sha256 == hashes[file.path] else {
                    throw Issue("启动后文件复核失败：\(file.path)")
                }
            }
        }
        try checkSource()
        guard stillOwnTarget() else { throw Issue("目标目录已断开或被替换。") }
        try updated.write(to: descriptor, options: .atomic)
        committed = true
        return source
    }
}

extension Android {
    public func storageLocation(for device: Device) throws -> URL { try AVDStore.standard.directory(device.name) }

    public func migrateStorage(for device: Device, to parent: URL, progress: ((String) -> Void)? = nil) throws -> URL {
        progress?("正在检查关机状态、镜像和目标空间…")
        guard missing.isEmpty else { throw Issue("缺少 " + missing.joined(separator: "、")) }
        let report = try inspectBackupReadiness(for: device)
        if let issue = report.safetyIssue { throw Issue(issue) }
        guard report.isOffline, !report.isBlank else { throw Issue("请先完成首次启动并关机，再迁移。") }
        guard let id = report.imageDependency.systemImageID, hasSystemImage(id) else { throw Issue("缺少原设备系统镜像。") }
        return try AVDStore.standard.migrate(device, to: parent, progress: progress) { target, descriptor in
            try verifyMigrationBoot(device, target: target, descriptor: descriptor)
        }
    }

    private func verifyMigrationBoot(_ device: Device, target: URL, descriptor: Data) throws {
        let fm = FileManager.default
        let probe = fm.temporaryDirectory.appendingPathComponent("island-boot-" + UUID().uuidString)
        try fm.createDirectory(at: probe, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: probe) }
        try descriptor.write(to: probe.appendingPathComponent(device.name + ".ini"))
        var env = ProcessInfo.processInfo.environment
        env["ANDROID_AVD_HOME"] = probe.path
        env["ANDROID_HOME"] = root.path
        env["ANDROID_SDK_ROOT"] = root.path
        var port = 0
        let process = try Ports.start { chosen in
            port = chosen
            let p = Process()
            p.executableURL = root.appendingPathComponent("emulator/emulator")
            p.environment = env
            p.arguments = ["-avd", device.name, "-datadir", target.path, "-port", String(chosen),
                           "-read-only", "-no-snapshot", "-no-window", "-no-audio", "-no-boot-anim",
                           "-gpu", "swiftshader_indirect", "-memory", "2048", "-cores", "2"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            return p
        }
        defer {
            if process.isRunning { process.terminate() }
            for _ in 0..<80 where process.isRunning { Thread.sleep(forTimeInterval: 0.25) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        let serial = "emulator-\(port)"
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline {
            try Task.checkCancellation()
            guard process.isRunning else { throw Issue("新位置启动失败，原设备位置未变。") }
            Thread.sleep(forTimeInterval: 1)
            if let value = try? adb(["-s", serial, "shell", "getprop", "sys.boot_completed"], timeout: 4),
               value == "1", try avdName(serial) == device.name,
               try adb(["-s", serial, "shell", "getprop", "ro.boot.qemu.avd_name"]) == device.name,
               process.isRunning { return }
        }
        throw Issue("新位置启动验证超时，原设备位置未变。")
    }
}
