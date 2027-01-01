import Foundation

public struct RestorePreview: Sendable {
    public let manifest: DeviceBackupManifest
    public let requiredBytes: UInt64
    public let availableBytes: UInt64
    let imagePath: String
    let archive: URL
    let store: AVDStore

    public func checkName(_ name: String, library: Library) throws {
        try store.checkNew(name)
        var reserved = Set(library.players.keys)
        reserved.formUnion(library.profiles.keys)
        reserved.formUnion(library.keyMaps.keys)
        reserved.formUnion(library.favorites.keys)
        reserved.formUnion(library.groupMap.keys)
        reserved.formUnion(library.windowMemory.keys)
        reserved.formUnion(library.pending)
        guard !reserved.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw Issue("该名称已有本机配置，请换一个设备名。")
        }
    }
}

extension Android {
    public func previewRestore(at archive: URL) throws -> RestorePreview {
        try previewRestore(at: archive, store: .standard)
    }

    func previewRestore(at archive: URL, store: AVDStore, staged: Bool = false) throws -> RestorePreview {
        let manifest = try inspectDeviceBackup(at: archive)
        let dep = manifest.imageDependency
        let fm = FileManager.default
        guard missing.isEmpty else { throw Issue("请先安装 " + missing.joined(separator: "、")) }
        guard let id = dep.systemImageID,
              id.range(of: #"^system-images;android-[A-Za-z0-9_.-]+;[A-Za-z0-9][A-Za-z0-9_.-]*;arm64-v8a\z"#, options: .regularExpression) != nil,
              id.split(separator: ";")[1] == dep.targetAPI, dep.abi == "arm64-v8a",
              dep.systemImageRelPath == id.replacingOccurrences(of: ";", with: "/") + "/" else {
            throw Issue("归档中的系统镜像路径、API 或 ABI 不兼容。")
        }
        guard hasSystemImage(id) else { throw Issue("请先安装匹配的系统镜像 \(id)。同 API 的其他镜像不能直接替代。") }
        let paths = Set(manifest.files.map(\.relativePath))
        guard manifest.isBlank || paths.contains("userdata-qemu.img") || paths.contains("userdata-qemu.img.qcow2"),
              !manifest.encryptedFBE || paths.contains("encryptionkey.img") else {
            throw Issue("归档缺少用户数据盘或加密密钥盘。")
        }
        if !paths.isDisjoint(with: ["system.img.qcow2", "vendor.img.qcow2"]),
           !fm.isExecutableFile(atPath: root.appendingPathComponent("emulator/qemu-img").path) {
            throw Issue("缺少 SDK emulator/qemu-img，无法迁移系统磁盘。")
        }
        try fm.createDirectory(at: store.base, withIntermediateDirectories: true)
        let values = try store.base.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        let free = UInt64(max(0, values.volumeAvailableCapacity ?? 0))
        let compressed = staged ? 0 : try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let reserve = UInt64(compressed) + 256 * 1024 * 1024
        guard fm.isWritableFile(atPath: store.base.path), free >= reserve,
              manifest.totalLogicalBytes <= free - reserve else {
            throw Issue("AVD 目录不可写或空间不足。可用 \(DiskFormatting.bytes(free))，需容纳归档副本、逻辑磁盘和 256 MiB 余量。")
        }
        return RestorePreview(manifest: manifest, requiredBytes: manifest.totalLogicalBytes + reserve,
                              availableBytes: free, imagePath: id.replacingOccurrences(of: ";", with: "/") + "/",
                              archive: archive, store: store)
    }
}

// Keep the descriptor invisible until every disk and the candidate library are ready.
public final class StagedRestore: Sendable {
    private let workspace: URL
    private let preview: RestorePreview
    private let name: String
    private var data: URL { workspace.appendingPathComponent("payload") }

    fileprivate init(workspace: URL, preview: RestorePreview, name: String) {
        self.workspace = workspace
        self.preview = preview
        self.name = name
    }

    deinit { try? FileManager.default.removeItem(at: workspace) }

    public func publish(into library: inout Library) throws {
        try preview.checkName(name, library: library)
        let manifest = preview.manifest
        var updated = library
        updated.assignPlayerNumbers([name])
        try updated.setPlayerTitle(manifest.customTitle ?? "", for: name)
        updated.profiles[name] = manifest.profile
        updated.keyMaps[name] = manifest.keyMap
        updated.favorites[name] = Set(manifest.favorites)
        if let group = manifest.groupName {
            let existing = updated.groups.first { $0.name.caseInsensitiveCompare(group) == .orderedSame }
            let destination = try existing ?? updated.createGroup(name: group)
            updated.assign([name], to: destination.id)
        }
        _ = try JSONEncoder().encode(updated)
        let base = preview.store.base
        let target = base.appendingPathComponent(name + ".avd")
        let descriptor = base.appendingPathComponent(name + ".ini")
        let temporary = workspace.appendingPathComponent("descriptor")
        let text = "avd.ini.encoding=UTF-8\npath=\(target.path)\ntarget=\(manifest.imageDependency.targetAPI)\n"
        try Data(text.utf8).write(to: temporary, options: .withoutOverwriting)
        try Task.checkCancellation()
        guard renamex_np(data.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw Issue("无法创建新设备目录，请检查重名和写入权限。")
        }
        guard renamex_np(temporary.path, descriptor.path, UInt32(RENAME_EXCL)) == 0 else {
            try FileManager.default.removeItem(at: target)
            throw Issue("注册设备失败，已撤销新设备目录。")
        }
        library = updated
    }
}

extension Android {
    public func stageRestore(_ preview: RestorePreview, as name: String,
                             progress: ((String) -> Void)? = nil) throws -> StagedRestore {
        let fm = FileManager.default
        try preview.store.checkNew(name)
        let workspace = preview.store.base.appendingPathComponent(".island-restore-" + UUID().uuidString)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            progress?("正在暂存备份并复查环境…")
            let copy = workspace.appendingPathComponent("archive")
            try fm.copyItem(at: preview.archive, to: copy)
            let current = try previewRestore(at: copy, store: preview.store, staged: true)
            guard current.manifest == preview.manifest else { throw Issue("备份已变化，请重新选择。") }
            let dir = workspace.appendingPathComponent("payload")
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try extractVerifiedBackup(copy, manifest: current.manifest, into: dir, progress: progress)
            try fm.removeItem(at: copy)
            try fm.removeItem(at: dir.appendingPathComponent(DeviceBackupManifest.manifestFileName))
            progress?("正在迁移设备配置和磁盘引用…")
            try prepareRestoredFiles(dir, preview: current, name: name)
            return StagedRestore(workspace: workspace, preview: current, name: name)
        } catch {
            try fm.removeItem(at: workspace)
            throw error
        }
    }

    private func prepareRestoredFiles(_ dir: URL, preview: RestorePreview, name: String) throws {
        let fm = FileManager.default
        let store = preview.store
        let paths = Set(preview.manifest.files.map(\.relativePath))
        let actual = try fm.subpathsOfDirectory(atPath: dir.path)
        var files = Set<String>()
        for path in actual {
            let attrs = try fm.attributesOfItem(atPath: dir.appendingPathComponent(path).path)
            let type = attrs[.type] as? FileAttributeType
            if type == .typeDirectory, paths.contains(where: { $0.hasPrefix(path + "/") }) { continue }
            guard type == .typeRegular, (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else {
                throw Issue("不支持的归档条目：\(path)")
            }
            files.insert(path)
        }
        guard files == paths else { throw Issue("解包目录与清单不一致。") }
        for path in paths {
            let parts = path.components(separatedBy: "/")
            if parts.count > 1 {
                guard Self.allowedRootDataDirectories.contains(parts[0]) else { throw Issue("未知数据目录：\(path)") }
                continue
            }
            let file = dir.appendingPathComponent(path)
            if path == "hardware-qemu.ini" {
                try fm.removeItem(at: file) // regenerated by Emulator with local paths
            } else if path == "config.ini" || path == "config.ini.island-original" {
                var config = try store.values(file)
                config = config.filter { !$0.key.hasPrefix("image.sysdir.") }
                config["image.sysdir.1"] = preview.imagePath
                config["abi.type"] = preview.manifest.imageDependency.abi
                for key in ["avd.id", "avd.name", "avd.ini.displayname", "AvdId"] { config[key] = name }
                if config["skin.path"]?.hasPrefix("/") == true { config.removeValue(forKey: "skin.path") }
                for (key, value) in config where key != "image.sysdir.1" {
                    guard !value.hasPrefix("/"), !value.split(separator: "/").contains("..") else {
                        throw Issue("配置 \(key) 引用了外部路径。")
                    }
                }
                let text = config.keys.sorted().map { "\($0)=\(config[$0]!)\n" }.joined()
                try text.write(to: file, atomically: true, encoding: .utf8)
            } else if path.hasSuffix(".qcow2") {
                if ["system.img.qcow2", "vendor.img.qcow2"].contains(path) {
                    try migrateBacking(file, preview: preview)
                } else {
                    try store.validateBacking(file)
                }
            } else if !Self.allowedRootConfigFiles.contains(path) && !path.hasSuffix(".img") {
                throw Issue("不支持的设备文件：\(path)")
            }
        }
    }

    private func migrateBacking(_ file: URL, preview: RestorePreview) throws {
        let base = file.deletingPathExtension().lastPathComponent
        let suffix = preview.imagePath + base
        let local = root.appendingPathComponent(suffix)
        func backing() throws -> String? {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard let header = try handle.read(upToCount: 20), header.count == 20,
                  header.prefix(4) == Data([81, 70, 73, 251]) else { throw Issue("系统磁盘格式异常。") }
            let offset = header[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let size = header[16..<20].reduce(0) { $0 << 8 | Int($1) }
            if size == 0 && offset == 0 { return nil }
            try handle.seek(toOffset: offset)
            guard (1...4096).contains(size), let bytes = try handle.read(upToCount: size),
                  bytes.count == size, let path = String(data: bytes, encoding: .utf8),
                  !path.utf8.contains(0) else { throw Issue("系统磁盘引用异常。") }
            return path
        }
        guard let old = try backing() else { return }
        if old == base { return try preview.store.validateBacking(file) }
        guard old.hasSuffix("/" + suffix), FileManager.default.isReadableFile(atPath: local.path) else {
            throw Issue("基础镜像与备份依赖不匹配或缺失：\(base)")
        }
        if old != local.path {
            try Self.runBinary(root.appendingPathComponent("emulator/qemu-img"),
                               ["rebase", "-u", "-f", "qcow2", "-F", "raw", "-b", local.path, file.path])
            guard try backing() == local.path else { throw Issue("系统磁盘引用重写失败。") }
        }
    }
}
