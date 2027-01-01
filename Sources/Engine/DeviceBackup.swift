import CryptoKit
import Darwin
import Foundation

public enum ChunkedSHA256 {
    public static let algorithmIdentifier = "sha256-4m-tree"
    public static let chunkBytes = 4 * 1024 * 1024

    private static let zeroChunkDigest: [UInt8] = {
        let zeros = Data(repeating: 0, count: chunkBytes)
        return Array(SHA256.hash(data: zeros))
    }()

    public static func hash(fileAt url: URL) throws -> (logicalBytes: UInt64, sha256: String) {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw Issue("无法打开文件计算校验值：\(url.lastPathComponent)")
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw Issue("无法读取文件状态：\(url.lastPathComponent)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw Issue("备份对象必须是普通文件：\(url.lastPathComponent)")
        }
        let logicalSize = UInt64(max(0, st.st_size))

        var root = SHA256()
        var leLength = logicalSize.littleEndian
        withUnsafeBytes(of: &leLength) { root.update(bufferPointer: $0) }

        if logicalSize == 0 {
            let digest = root.finalize()
            return (0, digest.map { String(format: "%02x", $0) }.joined())
        }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkBytes, alignment: 4096)
        defer { buffer.deallocate() }

        var offset: UInt64 = 0
        while offset < logicalSize {
            let nextDataOffset = Darwin.lseek(fd, off_t(offset), SEEK_DATA)
            let holeEnd: UInt64?
            if nextDataOffset >= 0 {
                holeEnd = UInt64(nextDataOffset)
            } else if errno == ENXIO {
                holeEnd = logicalSize
            } else {
                holeEnd = nil
            }

            if let holeEnd, holeEnd >= offset + UInt64(chunkBytes) {
                let cappedEnd = min(holeEnd, logicalSize)
                while offset + UInt64(chunkBytes) <= cappedEnd {
                    zeroChunkDigest.withUnsafeBytes { root.update(bufferPointer: $0) }
                    offset += UInt64(chunkBytes)
                }
                continue
            }

            let toRead = Int(min(UInt64(chunkBytes), logicalSize - offset))
            var readSoFar = 0
            while readSoFar < toRead {
                let n = Darwin.pread(
                    fd,
                    buffer.advanced(by: readSoFar),
                    toRead - readSoFar,
                    off_t(offset) + off_t(readSoFar)
                )
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Issue("读取文件失败：\(url.lastPathComponent)")
                }
                if n == 0 {
                    throw Issue("文件在备份期间被截断：\(url.lastPathComponent)")
                }
                readSoFar += n
            }
            let chunkDigest = SHA256.hash(data: UnsafeRawBufferPointer(start: buffer, count: toRead))
            withUnsafeBytes(of: chunkDigest) { root.update(bufferPointer: $0) }
            offset += UInt64(toRead)
        }

        let finalDigest = root.finalize()
        return (logicalSize, finalDigest.map { String(format: "%02x", $0) }.joined())
    }
}

public enum DeviceBackupFileCategory: String, Codable, Equatable, Sendable {
    case config = "配置与硬件描述"
    case disk = "虚拟磁盘与加密元数据"
    case snapshot = "快照数据"
    case runtimeData = "模拟器组件数据"
}

public struct DeviceImageDependency: Codable, Equatable, Sendable {
    public let targetAPI: String
    public let systemImageID: String?
    public let systemImageRelPath: String?
    public let abi: String

    public init(targetAPI: String, systemImageID: String?, systemImageRelPath: String?, abi: String) {
        self.targetAPI = targetAPI
        self.systemImageID = systemImageID
        self.systemImageRelPath = systemImageRelPath
        self.abi = abi
    }

    public var displayLabel: String {
        switch systemImageID {
        case Android.aospImage:
            return "Android 15 AOSP（\(abi)）"
        case Android.googleImage:
            return "Android 15 Google APIs（\(abi)）"
        case let id? where !id.isEmpty:
            return "\(id)（\(abi)）"
        default:
            return "\(targetAPI)（\(abi)）"
        }
    }
}

public struct DeviceBackupSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let isQuickboot: Bool
    public let hasFolder: Bool
    public let hasQcowTag: Bool
    public let allocatedBytes: UInt64
    public let modifiedAt: Date?

    public init(from entry: SnapshotEntry) {
        self.name = entry.name
        self.isQuickboot = entry.isQuickboot
        self.hasFolder = entry.hasFolder
        self.hasQcowTag = entry.hasQcowTag
        self.allocatedBytes = entry.bytes
        self.modifiedAt = entry.modifiedAt
    }

    public init(name: String, isQuickboot: Bool, hasFolder: Bool, hasQcowTag: Bool,
                allocatedBytes: UInt64, modifiedAt: Date?) {
        self.name = name
        self.isQuickboot = isQuickboot
        self.hasFolder = hasFolder
        self.hasQcowTag = hasQcowTag
        self.allocatedBytes = allocatedBytes
        self.modifiedAt = modifiedAt
    }
}

public struct DeviceBackupFileEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String { relativePath }
    public let relativePath: String
    public let category: DeviceBackupFileCategory
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public let sha256: String

    public init(relativePath: String, category: DeviceBackupFileCategory,
                logicalBytes: UInt64, allocatedBytes: UInt64, sha256: String) {
        self.relativePath = relativePath
        self.category = category
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.sha256 = sha256
    }
}

public struct DeviceBackupManifest: Codable, Equatable, Sendable {
    public static let formatIdentifier = "local.island.device-backup"
    public static let currentSchemaVersion = 1
    public static let manifestFileName = "island-backup-manifest.json"
    public static let archiveExtension = "islandbackup"

    public var format: String
    public var schemaVersion: Int
    public var digestAlgorithm: String
    public var createdAt: Date
    public var appVersion: String
    public var deviceName: String
    public var customTitle: String?
    public var groupName: String?
    public var configuredStorageGB: Int
    public var isBlank: Bool
    public var encryptedFBE: Bool
    public var filesystemUUID: String?
    public var imageDependency: DeviceImageDependency
    public var profile: Profile
    public var keyMap: [String: InputAction]
    public var favorites: [String]
    public var snapshots: [DeviceBackupSnapshot]
    public var files: [DeviceBackupFileEntry]
    public var totalLogicalBytes: UInt64
    public var totalAllocatedBytes: UInt64

    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasSuffix("/"),
              path != Self.manifestFileName,
              path.rangeOfCharacter(from: .controlCharacters) == nil else {
            return false
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." { return false }
        }
        return true
    }

    public func validate() throws {
        guard format == Self.formatIdentifier else {
            throw Issue("不是有效的青屿设备归档备份文件。")
        }
        guard schemaVersion == Self.currentSchemaVersion else {
            throw Issue("不支持的设备备份归档版本（v\(schemaVersion)），当前版本仅支持 v\(Self.currentSchemaVersion)。")
        }
        guard digestAlgorithm == ChunkedSHA256.algorithmIdentifier else {
            throw Issue("不支持的备份校验算法（\(digestAlgorithm)）。")
        }
        guard Android.valid(deviceName) else {
            throw Issue("备份清单中的设备名称「\(deviceName)」无效。")
        }
        if let title = customTitle {
            _ = try PlayerIdentity.normalized(title)
        }
        if let group = groupName, DeviceGroup.cleanName(group) != group {
            throw Issue("备份清单中的分组名称「\(group)」无效。")
        }
        guard (1...1024).contains(configuredStorageGB) else {
            throw Issue("备份清单中的存储容量（\(configuredStorageGB) GB）无效。")
        }
        guard imageDependency.targetAPI.range(of: #"^android-[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil else {
            throw Issue("备份清单中的目标系统 API「\(imageDependency.targetAPI)」无效。")
        }
        if let err = profile.validation {
            throw Issue("备份清单中的设备配置无效：\(err)")
        }
        for (key, action) in keyMap {
            guard ConfigurationArchive.validShortcutKeys.contains(key) else {
                throw Issue("备份清单包含无效快捷键「\(key)」。")
            }
            switch action {
            case .key: break
            case .tap(let pt):
                guard pt.x.isFinite, pt.y.isFinite, (0...1).contains(pt.x), (0...1).contains(pt.y) else {
                    throw Issue("备份清单中的触点坐标超出范围。")
                }
            case let .swipe(from, to, dur):
                guard from.x.isFinite, from.y.isFinite, (0...1).contains(from.x), (0...1).contains(from.y),
                      to.x.isFinite, to.y.isFinite, (0...1).contains(to.x), (0...1).contains(to.y),
                      (60...1500).contains(dur) else {
                    throw Issue("备份清单中的滑动参数超出范围。")
                }
            case let .wheel(pt, _, amt):
                guard pt.x.isFinite, pt.y.isFinite, (0...1).contains(pt.x), (0...1).contains(pt.y),
                      (-6...6).contains(amt), amt != 0 else {
                    throw Issue("备份清单中的滚轮参数超出范围。")
                }
            }
        }
        for snap in snapshots {
            guard SnapshotEntry.validName(snap.name) else {
                throw Issue("备份清单包含无效快照名称「\(snap.name)」。")
            }
        }
        guard !files.isEmpty else {
            throw Issue("备份清单未包含任何实例文件。")
        }
        var seenPaths = Set<String>()
        var hasConfigIni = false
        var logicalSum: UInt64 = 0
        for entry in files {
            guard Self.isSafeRelativePath(entry.relativePath) else {
                throw Issue("备份清单包含非法文件路径「\(entry.relativePath)」。")
            }
            guard seenPaths.insert(entry.relativePath).inserted else {
                throw Issue("备份清单包含重复文件路径「\(entry.relativePath)」。")
            }
            guard entry.sha256.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil else {
                throw Issue("文件「\(entry.relativePath)」的 SHA-256 校验值格式无效。")
            }
            if entry.relativePath == "config.ini" {
                hasConfigIni = true
            }
            guard entry.logicalBytes <= UInt64.max - logicalSum else { throw Issue("归档容量溢出。") }
            logicalSum += entry.logicalBytes
        }
        guard hasConfigIni else {
            throw Issue("备份清单缺少核心 config.ini 文件。")
        }
        guard logicalSum == totalLogicalBytes else {
            throw Issue("备份清单的逻辑总字节数与文件明细不一致。")
        }
    }

    public func encodedData() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else {
            throw Issue("设备备份清单为空或体积异常。")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: DeviceBackupManifest
        do {
            manifest = try decoder.decode(DeviceBackupManifest.self, from: data)
        } catch {
            throw Issue("设备备份清单 JSON 格式损坏或版本不兼容。")
        }
        try manifest.validate()
        return manifest
    }
}

public struct DeviceBackupReadiness: Equatable, Sendable {
    public let deviceName: String
    public let avdDirectoryPath: String
    public let isOffline: Bool
    public let isBlank: Bool
    public let configuredStorageGB: Int
    public let encryptedFBE: Bool
    public let filesystemUUID: String?
    public let imageDependency: DeviceImageDependency
    public let snapshots: [DeviceBackupSnapshot]
    public let fileCount: Int
    public let totalLogicalBytes: UInt64
    public let totalAllocatedBytes: UInt64
    public let requiredFreeBytes: UInt64
    public let hostAvailableBytes: UInt64
    public let safetyIssue: String?

    public func preflight(destinationDirectory: URL? = nil) -> [PreflightCheck] {
        var targetFree = hostAvailableBytes
        var targetIssue: String?
        if let destDir = destinationDirectory {
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: destDir.path),
               attrs[.type] as? FileAttributeType == .typeDirectory,
               fm.isWritableFile(atPath: destDir.path) {
                let stdAVD = URL(fileURLWithPath: avdDirectoryPath).standardizedFileURL.path
                let stdDest = destDir.standardizedFileURL.path
                if stdDest == stdAVD || stdDest.hasPrefix(stdAVD + "/") {
                    targetIssue = "保存目录不能位于当前设备的 AVD 目录内部"
                } else {
                    let values = try? destDir.resourceValues(forKeys: [
                        .volumeAvailableCapacityForImportantUsageKey,
                        .volumeAvailableCapacityKey
                    ])
                    if let imp = values?.volumeAvailableCapacityForImportantUsage, imp > 0 {
                        targetFree = UInt64(imp)
                    } else if let cap = values?.volumeAvailableCapacity, cap > 0 {
                        targetFree = UInt64(cap)
                    }
                }
            } else {
                targetIssue = "目标保存目录不存在、不可写或为符号链接"
            }
        }
        let spaceOK = targetIssue == nil && (targetFree == 0 || targetFree >= requiredFreeBytes)
        let spaceDetail = targetIssue ?? "目标卷可用 \(DiskFormatting.bytes(targetFree))，预计至少需 \(DiskFormatting.bytes(requiredFreeBytes))（实际占用 \(DiskFormatting.bytes(totalAllocatedBytes))）"

        return [
            PreflightCheck(
                id: "offline",
                title: "关机与进程锁检查",
                detail: isOffline ? "设备已完全关机，未检测到活动 QEMU 锁" : "设备正在运行或进程锁尚未释放，请先关机后再备份",
                passed: isOffline
            ),
            PreflightCheck(
                id: "integrity",
                title: "磁盘、快照与引用安全",
                detail: safetyIssue ?? "共 \(fileCount) 个归档文件 · 快照 \(snapshots.count) 个 · \(encryptedFBE ? "FBE 文件级加密盘已含密钥" : (isBlank ? "尚未初始化磁盘" : "标准磁盘布局"))",
                passed: safetyIssue == nil && fileCount > 0
            ),
            PreflightCheck(
                id: "dependency",
                title: "系统镜像依赖核验",
                detail: "依赖 \(imageDependency.displayLabel)",
                passed: imageDependency.targetAPI.hasPrefix("android-")
            ),
            PreflightCheck(
                id: "space",
                title: "保存目录与可用空间",
                detail: spaceDetail,
                passed: spaceOK
            )
        ]
    }
}

public struct DeviceBackupVerificationReport: Equatable, Sendable {
    public let archiveURL: URL
    public let archiveBytes: UInt64
    public let manifest: DeviceBackupManifest
    public let verifiedFilesCount: Int
    public let localImageInstalled: Bool
}

private struct ScannedAVDFile {
    let relativePath: String
    let url: URL
    let category: DeviceBackupFileCategory
    let logicalBytes: UInt64
    let allocatedBytes: UInt64
    let modifiedAt: Date?
}

extension Android {
    static let allowedRootDataDirectories: Set<String> = ["snapshots", "data", "modem_simulator", "sdcard"]
    static let allowedRootConfigFiles: Set<String> = [
        "config.ini", "config.ini.island-original", "hardware-qemu.ini", "qemu-version.txt"
    ]

    private func parseImageDependency(descriptorInfo: [String: String], configInfo: [String: String]) -> DeviceImageDependency {
        let targetAPI = descriptorInfo["target"] ?? "Unknown"
        let rawSysDir = configInfo["image.sysdir.1"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRel: String? = rawSysDir.flatMap { s in
            let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return trimmed.isEmpty ? nil : trimmed + "/"
        }
        let imageID: String? = cleanRel.map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")).split(separator: "/").joined(separator: ";")
        }
        let abi = configInfo["abi.type"] ?? configInfo["hw.cpu.arch"] ?? "arm64-v8a"
        return DeviceImageDependency(
            targetAPI: targetAPI,
            systemImageID: imageID,
            systemImageRelPath: cleanRel,
            abi: abi
        )
    }

    private func validateQcow2ForBackup(_ file: URL, avdDir: URL, store: AVDStore) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 20) ?? Data()
        guard header.count == 20, header.prefix(4) == Data([81, 70, 73, 251]) else {
            throw Issue("无法识别 qcow2 磁盘镜像：\(file.lastPathComponent)")
        }
        let offset = header[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let length = header[16..<20].reduce(0) { $0 << 8 | Int($1) }
        if length == 0 { return }
        guard length > 0, length <= 4096 else {
            throw Issue("\(file.lastPathComponent) 的基础镜像路径长度异常。")
        }
        try handle.seek(toOffset: offset)
        guard let rawBacking = try handle.read(upToCount: length), rawBacking.count == length,
              let backingPath = String(data: rawBacking, encoding: .utf8), !backingPath.isEmpty else {
            throw Issue("无法解析 \(file.lastPathComponent) 的基础镜像路径。")
        }
        let name = file.lastPathComponent
        if name == "system.img.qcow2" || name == "vendor.img.qcow2" {
            let expectedBase = file.deletingPathExtension().lastPathComponent
            if backingPath == expectedBase,
               FileManager.default.fileExists(atPath: avdDir.appendingPathComponent(expectedBase).path) {
                return
            }
            let sdkImagesRoot = root.appendingPathComponent("system-images", isDirectory: true).standardizedFileURL.path
            let resolvedBacking = URL(fileURLWithPath: backingPath, relativeTo: avdDir).standardizedFileURL.path
            if resolvedBacking.hasPrefix(sdkImagesRoot + "/"),
               resolvedBacking.hasSuffix("/" + expectedBase) {
                return
            }
            throw Issue("\(name) 引用了非 SDK 目录下的外部镜像（\(backingPath)），已拒绝归档。")
        }
        try store.validateBacking(file)
    }

    private func scanAVDFilesForBackup(avdDir: URL, store: AVDStore) throws -> [ScannedAVDFile] {
        let fm = FileManager.default
        let dirAttrs = try fm.attributesOfItem(atPath: avdDir.path)
        guard dirAttrs[.type] as? FileAttributeType == .typeDirectory else {
            throw Issue("AVD 目录不能是符号链接。")
        }

        let topItems = try fm.contentsOfDirectory(at: avdDir, includingPropertiesForKeys: nil)
        var scanned = [ScannedAVDFile]()

        func fileStats(_ url: URL) throws -> (logical: UInt64, allocated: UInt64, mtime: Date?) {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else {
                throw Issue("检测到符号链接或非常规文件「\(url.lastPathComponent)」，已中止备份。")
            }
            let logical = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let mtime = attrs[.modificationDate] as? Date
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
            let res = try? url.resourceValues(forKeys: keys)
            let alloc = UInt64(max(0, res?.totalFileAllocatedSize ?? res?.fileAllocatedSize ?? Int(logical)))
            return (logical, alloc, mtime)
        }

        func walkSubdirectory(_ subdir: URL, relativePrefix: String, category: DeviceBackupFileCategory) throws {
            let subAttrs = try fm.attributesOfItem(atPath: subdir.path)
            guard subAttrs[.type] as? FileAttributeType == .typeDirectory else {
                throw Issue("子目录「\(relativePrefix)」是符号链接，已中止备份。")
            }
            let children = try fm.contentsOfDirectory(at: subdir, includingPropertiesForKeys: nil)
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = child.lastPathComponent
                if name == ".DS_Store" || name.hasPrefix("._") || name.hasSuffix(".lock") || name.hasSuffix(".tmp") {
                    continue
                }
                let rel = relativePrefix + "/" + name
                let childAttrs = try fm.attributesOfItem(atPath: child.path)
                let type = childAttrs[.type] as? FileAttributeType
                if type == .typeDirectory {
                    try walkSubdirectory(child, relativePrefix: rel, category: category)
                } else if type == .typeRegular {
                    let stats = try fileStats(child)
                    scanned.append(ScannedAVDFile(
                        relativePath: rel,
                        url: child,
                        category: category,
                        logicalBytes: stats.logical,
                        allocatedBytes: stats.allocated,
                        modifiedAt: stats.mtime
                    ))
                } else {
                    throw Issue("检测到不支持的文件类型「\(rel)」（可能为符号链接），已中止备份。")
                }
            }
        }

        for item in topItems.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = item.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") || name.hasSuffix(".lock") || name.hasSuffix(".tmp") {
                continue
            }
            let attrs = try fm.attributesOfItem(atPath: item.path)
            let type = attrs[.type] as? FileAttributeType
            if type == .typeSymbolicLink {
                throw Issue("检测到外链文件「\(name)」，已中止备份。")
            }
            if Self.allowedRootDataDirectories.contains(name) {
                guard type == .typeDirectory else {
                    throw Issue("「\(name)」不是有效目录，已中止备份。")
                }
                let cat: DeviceBackupFileCategory = (name == "snapshots") ? .snapshot : .runtimeData
                try walkSubdirectory(item, relativePrefix: name, category: cat)
            } else if Self.allowedRootConfigFiles.contains(name) {
                let stats = try fileStats(item)
                scanned.append(ScannedAVDFile(
                    relativePath: name,
                    url: item,
                    category: .config,
                    logicalBytes: stats.logical,
                    allocatedBytes: stats.allocated,
                    modifiedAt: stats.mtime
                ))
            } else if name.hasSuffix(".img") || name.hasSuffix(".qcow2") {
                let stats = try fileStats(item)
                if name.hasSuffix(".qcow2") {
                    try validateQcow2ForBackup(item, avdDir: avdDir, store: store)
                }
                scanned.append(ScannedAVDFile(
                    relativePath: name,
                    url: item,
                    category: .disk,
                    logicalBytes: stats.logical,
                    allocatedBytes: stats.allocated,
                    modifiedAt: stats.mtime
                ))
            }
        }

        scanned.sort { $0.relativePath < $1.relativePath }
        return scanned
    }

    public func inspectBackupReadiness(for device: Device) throws -> DeviceBackupReadiness {
        try inspectBackupReadiness(for: device, store: .standard)
    }

    func inspectBackupReadiness(for device: Device, store: AVDStore) throws -> DeviceBackupReadiness {
        let dir = try store.directory(device.name)
        let descriptorURL = store.base.appendingPathComponent(device.name + ".ini")
        let descriptorInfo = (try? store.values(descriptorURL)) ?? [:]
        let configInfo = (try? store.values(dir.appendingPathComponent("config.ini"))) ?? [:]
        let imageDep = parseImageDependency(descriptorInfo: descriptorInfo, configInfo: configInfo)

        let storage = try inspectStorage(for: device, store: store)
        let isOffline = !device.conflict && storage.isOffline

        var safetyIssue: String?
        if device.conflict {
            safetyIssue = "设备连接状态冲突，请先关闭外部模拟器进程"
        } else if imageDep.targetAPI.range(of: #"^android-[a-zA-Z0-9_.-]+$"#, options: .regularExpression) == nil {
            safetyIssue = "不支持此设备的系统镜像标识（\(imageDep.targetAPI)）"
        } else if !FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.ini").path) {
            safetyIssue = "缺少核心 config.ini 配置文件"
        } else {
            for (key, path) in configInfo where key.hasSuffix(".path") && key != "skin.path" && path.hasPrefix("/") {
                safetyIssue = "实例引用了外部磁盘路径 \(key)，无法创建自包含备份"
            }
        }
        if safetyIssue == nil, let storageIssue = storage.safetyIssue {
            safetyIssue = storageIssue
        }

        var scannedFiles = [ScannedAVDFile]()
        if safetyIssue == nil {
            do {
                scannedFiles = try scanAVDFilesForBackup(avdDir: dir, store: store)
            } catch {
                safetyIssue = error.localizedDescription
            }
        }

        let totalLogical = scannedFiles.reduce(UInt64(0)) { $0 + $1.logicalBytes }
        let totalAlloc = scannedFiles.reduce(UInt64(0)) { $0 + $1.allocatedBytes }
        let requiredFree = totalAlloc + 67_108_864 // +64 MiB headroom
        let uuid: String? = {
            if storage.isBlank { return nil }
            let raw = dir.appendingPathComponent("userdata-qemu.img")
            return (try? Ext4Superblock.read(fromRawFile: raw))?.uuid
        }()

        return DeviceBackupReadiness(
            deviceName: device.name,
            avdDirectoryPath: dir.path,
            isOffline: isOffline,
            isBlank: storage.isBlank,
            configuredStorageGB: storage.configuredGB,
            encryptedFBE: storage.encryptedFBE,
            filesystemUUID: uuid,
            imageDependency: imageDep,
            snapshots: storage.snapshots.map(DeviceBackupSnapshot.init(from:)),
            fileCount: scannedFiles.count,
            totalLogicalBytes: totalLogical,
            totalAllocatedBytes: totalAlloc,
            requiredFreeBytes: requiredFree,
            hostAvailableBytes: storage.hostAvailableBytes,
            safetyIssue: safetyIssue
        )
    }

    public func createDeviceBackup(
        for device: Device,
        to destinationURL: URL,
        library: Library,
        progress: ((String) -> Void)? = nil
    ) throws -> DeviceBackupVerificationReport {
        try createDeviceBackup(for: device, to: destinationURL, library: library, store: .standard, progress: progress)
    }

    func createDeviceBackup(
        for device: Device,
        to destinationURL: URL,
        library: Library,
        store: AVDStore,
        progress: ((String) -> Void)? = nil
    ) throws -> DeviceBackupVerificationReport {
        guard destinationURL.isFileURL else {
            throw Issue("请选择有效的本机备份保存路径。")
        }
        let fm = FileManager.default
        let destParent = destinationURL.deletingLastPathComponent()
        let readiness = try inspectBackupReadiness(for: device, store: store)
        for check in readiness.preflight(destinationDirectory: destParent) where !check.passed {
            throw Issue("\(check.title)未通过：\(check.detail)")
        }
        if fm.fileExists(atPath: destinationURL.path) {
            guard let existingAttrs = try? fm.attributesOfItem(atPath: destinationURL.path),
                  existingAttrs[.type] as? FileAttributeType == .typeRegular else {
                throw Issue("目标路径已存在且不是普通文件（可能为目录或符号链接），已取消导出。")
            }
        }

        let avdDir = try store.offline(device)
        let scanned = try scanAVDFilesForBackup(avdDir: avdDir, store: store)

        progress?("正在计算虚拟磁盘与快照的 SHA-256 校验清单…")
        var entries = [DeviceBackupFileEntry]()
        entries.reserveCapacity(scanned.count)
        for (idx, file) in scanned.enumerated() {
            try Task.checkCancellation()
            progress?("正在计算文件校验值（\(idx + 1)/\(scanned.count)）· \(file.relativePath)…")
            let hashed = try ChunkedSHA256.hash(fileAt: file.url)
            guard hashed.logicalBytes == file.logicalBytes else {
                throw Issue("文件「\(file.relativePath)」在校验期间大小发生变化，请确认设备已完全退出。")
            }
            entries.append(DeviceBackupFileEntry(
                relativePath: file.relativePath,
                category: file.category,
                logicalBytes: hashed.logicalBytes,
                allocatedBytes: file.allocatedBytes,
                sha256: hashed.sha256
            ))
        }

        var resolvedProfile = library.profiles[device.name] ?? (try? store.readProfile(device.name)) ?? library.standard
        resolvedProfile.storageGB = readiness.configuredStorageGB
        if resolvedProfile.validation != nil {
            resolvedProfile = library.standard
            resolvedProfile.storageGB = readiness.configuredStorageGB
        }
        let rawKeyMap = library.keyMaps[device.name] ?? [:]
        let cleanKeyMap = rawKeyMap.filter { ConfigurationArchive.validShortcutKeys.contains($0.key) }
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"

        let manifest = DeviceBackupManifest(
            format: DeviceBackupManifest.formatIdentifier,
            schemaVersion: DeviceBackupManifest.currentSchemaVersion,
            digestAlgorithm: ChunkedSHA256.algorithmIdentifier,
            createdAt: Date(),
            appVersion: version,
            deviceName: device.name,
            customTitle: library.players[device.name]?.title,
            groupName: library.group(for: device.name)?.name,
            configuredStorageGB: readiness.configuredStorageGB,
            isBlank: readiness.isBlank,
            encryptedFBE: readiness.encryptedFBE,
            filesystemUUID: readiness.filesystemUUID,
            imageDependency: readiness.imageDependency,
            profile: resolvedProfile,
            keyMap: cleanKeyMap,
            favorites: (library.favorites[device.name] ?? []).sorted(),
            snapshots: readiness.snapshots,
            files: entries,
            totalLogicalBytes: entries.reduce(UInt64(0)) { $0 + $1.logicalBytes },
            totalAllocatedBytes: entries.reduce(UInt64(0)) { $0 + $1.allocatedBytes }
        )
        let manifestData = try manifest.encodedData()

        let metaTempDir = fm.temporaryDirectory.appendingPathComponent("island-backup-meta-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: metaTempDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: metaTempDir) }
        let manifestFile = metaTempDir.appendingPathComponent(DeviceBackupManifest.manifestFileName)
        try manifestData.write(to: manifestFile, options: .withoutOverwriting)

        let stagingArchive = destParent.appendingPathComponent(".island-devbackup-" + UUID().uuidString + ".tmp")
        defer { try? fm.removeItem(at: stagingArchive) }

        progress?("正在打包压缩虚拟磁盘、快照与配置清单…")
        var tarEnv = ProcessInfo.processInfo.environment
        tarEnv["COPYFILE_DISABLE"] = "1"
        let tarArgs = [
            "--no-xattrs", "-czf", stagingArchive.path,
            "-C", metaTempDir.path, DeviceBackupManifest.manifestFileName,
            "-C", avdDir.path
        ] + entries.map(\.relativePath)

        _ = try Self.runBinary(
            URL(fileURLWithPath: "/usr/bin/tar"),
            tarArgs,
            env: tarEnv,
            timeout: 1800
        )

        // TOCTOU check: ensure device remained offline and no file mutated while tar ran.
        _ = try store.offline(device)
        for file in scanned {
            let postAttrs = try fm.attributesOfItem(atPath: file.url.path)
            let postSize = (postAttrs[.size] as? NSNumber)?.uint64Value ?? 0
            let postMtime = postAttrs[.modificationDate] as? Date
            guard postSize == file.logicalBytes, postMtime == file.modifiedAt else {
                throw Issue("备份期间检测到实例文件「\(file.relativePath)」被外部修改，已放弃本次归档。")
            }
        }

        progress?("正在核验归档包清单与全部文件 SHA-256 摘要…")
        let stagedVerification = try verifyDeviceBackup(at: stagingArchive)

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: stagingArchive)
        } else {
            try fm.moveItem(at: stagingArchive, to: destinationURL)
        }

        return DeviceBackupVerificationReport(
            archiveURL: destinationURL,
            archiveBytes: stagedVerification.archiveBytes,
            manifest: stagedVerification.manifest,
            verifiedFilesCount: stagedVerification.verifiedFilesCount,
            localImageInstalled: stagedVerification.localImageInstalled
        )
    }

    public func inspectDeviceBackup(at archiveURL: URL) throws -> DeviceBackupManifest {
        let fm = FileManager.default
        guard archiveURL.isFileURL,
              let attrs = try? fm.attributesOfItem(atPath: archiveURL.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              fm.isReadableFile(atPath: archiveURL.path) else {
            throw Issue("仅支持读取本机普通备份归档文件（不支持目录或符号链接）。")
        }

        let tarURL = URL(fileURLWithPath: "/usr/bin/tar")
        let verboseListing = try Self.runBinary(tarURL, ["-tvf", archiveURL.path], timeout: 1800)
        for rawLine in verboseListing.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let modeFirst = trimmed.first else { continue }
            guard modeFirst == "-" || modeFirst == "d" else {
                throw Issue("归档包内包含符号链接、硬链接或特殊设备条目，已拦截不安全归档。")
            }
        }

        let nameListing = try Self.runBinary(tarURL, ["-tf", archiveURL.path], timeout: 1800)
        var regularMembers = Set<String>()
        var sawManifest = false
        for rawPath in nameListing.split(whereSeparator: \.isNewline) {
            var path = String(rawPath)
            if path.hasPrefix("./") { path.removeFirst(2) }
            if path.isEmpty { continue }
            if path.hasSuffix("/") {
                let dirClean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !dirClean.isEmpty, !DeviceBackupManifest.isSafeRelativePath(dirClean) {
                    throw Issue("归档包包含非法目录路径「\(path)」。")
                }
                continue
            }
            if path == DeviceBackupManifest.manifestFileName {
                guard !sawManifest else { throw Issue("归档包包含重复清单。") }
                sawManifest = true
                continue
            }
            guard DeviceBackupManifest.isSafeRelativePath(path) else {
                throw Issue("归档包包含非法文件路径「\(path)」。")
            }
            guard regularMembers.insert(path).inserted else {
                throw Issue("归档包内存在重复文件条目「\(path)」。")
            }
        }
        guard sawManifest else {
            throw Issue("归档包缺少 \(DeviceBackupManifest.manifestFileName) 备份清单。")
        }

        let manifestJSON = try Self.runBinary(
            tarURL,
            ["-xOf", archiveURL.path, DeviceBackupManifest.manifestFileName],
            timeout: 1800
        )
        let manifest = try DeviceBackupManifest.decode(from: Data(manifestJSON.utf8))
        let expectedPaths = Set(manifest.files.map(\.relativePath))
        guard regularMembers == expectedPaths else {
            let missing = expectedPaths.subtracting(regularMembers).sorted()
            let extra = regularMembers.subtracting(expectedPaths).sorted()
            var reasons = [String]()
            if !missing.isEmpty { reasons.append("缺失 " + missing.prefix(3).joined(separator: "、")) }
            if !extra.isEmpty { reasons.append("多出未登记文件 " + extra.prefix(3).joined(separator: "、")) }
            throw Issue("归档包内容与清单不一致（\(reasons.joined(separator: "；"))）。")
        }
        return manifest
    }

    public func verifyDeviceBackup(
        at archiveURL: URL,
        progress: ((String) -> Void)? = nil
    ) throws -> DeviceBackupVerificationReport {
        let manifest = try inspectDeviceBackup(at: archiveURL)
        let fm = FileManager.default
        let archiveBytes = ((try? fm.attributesOfItem(atPath: archiveURL.path)[.size]) as? NSNumber)?.uint64Value ?? 0

        let extractDir = fm.temporaryDirectory.appendingPathComponent("island-verify-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: extractDir) }

        try extractVerifiedBackup(archiveURL, manifest: manifest, into: extractDir, progress: progress)

        let imageInstalled: Bool = {
            if let id = manifest.imageDependency.systemImageID {
                return hasSystemImage(id)
            }
            return hasImage
        }()

        return DeviceBackupVerificationReport(
            archiveURL: archiveURL,
            archiveBytes: archiveBytes,
            manifest: manifest,
            verifiedFilesCount: manifest.files.count,
            localImageInstalled: imageInstalled
        )
    }

    func extractVerifiedBackup(_ archiveURL: URL, manifest: DeviceBackupManifest, into extractDir: URL,
                               progress: ((String) -> Void)?) throws {
        let fm = FileManager.default
        progress?("正在解包核验全部归档文件…")
        var tarEnv = ProcessInfo.processInfo.environment
        tarEnv["COPYFILE_DISABLE"] = "1"
        _ = try Self.runBinary(
            URL(fileURLWithPath: "/usr/bin/tar"),
            ["--no-xattrs", "-xzf", archiveURL.path, "-C", extractDir.path],
            env: tarEnv,
            timeout: 1800
        )

        for (index, entry) in manifest.files.enumerated() {
            try Task.checkCancellation()
            progress?("正在核对 SHA-256（\(index + 1)/\(manifest.files.count)）· \(entry.relativePath)…")
            let extractedFile = extractDir.appendingPathComponent(entry.relativePath)
            guard let attrs = try? fm.attributesOfItem(atPath: extractedFile.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else {
                throw Issue("校验失败：缺少普通文件「\(entry.relativePath)」。")
            }
            let hashed = try ChunkedSHA256.hash(fileAt: extractedFile)
            guard hashed.logicalBytes == entry.logicalBytes else {
                throw Issue("校验失败：文件「\(entry.relativePath)」字节大小不匹配（预期 \(entry.logicalBytes)，实际 \(hashed.logicalBytes)）。")
            }
            guard hashed.sha256 == entry.sha256 else {
                throw Issue("校验失败：文件「\(entry.relativePath)」SHA-256 摘要不匹配，归档文件可能已损坏。")
            }
        }
    }
}
