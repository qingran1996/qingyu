import Foundation

public struct Ext4Superblock: Equatable {
    public static let magicNumber: UInt16 = 0xEF53
    public static let errorStateBit: UInt16 = 0x0002
    public static let incompat64Bit: UInt32 = 0x0080
    public static let incompatEncrypt: UInt32 = 0x10000
    public static let legacy142IncompatMask: UInt32 = 0x03FF
    public static let legacy142RoCompatMask: UInt32 = 0x007F

    public let blockSize: UInt64
    public let blockCount: UInt64
    public let state: UInt16
    public let incompat: UInt32
    public let roCompat: UInt32
    public let uuid: String

    public var filesystemBytes: UInt64 { blockSize * blockCount }
    public var hasEncryptionFBE: Bool { (incompat & Self.incompatEncrypt) != 0 }
    public var hasCleanState: Bool { (state & Self.errorStateBit) == 0 }
    public var requiresModernE2fsprogs: Bool {
        (incompat & ~Self.legacy142IncompatMask) != 0 || (roCompat & ~Self.legacy142RoCompatMask) != 0
    }

    public static func parse(from imageHeader: Data) -> Self? {
        let slice: Data
        if imageHeader.count >= 2048 {
            slice = Data(imageHeader.dropFirst(1024).prefix(1024))
        } else if imageHeader.count >= 1024 {
            slice = Data(imageHeader.prefix(1024))
        } else {
            return nil
        }
        func u16(_ offset: Int) -> UInt16 {
            UInt16(slice[offset]) | (UInt16(slice[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(slice[offset])
                | (UInt32(slice[offset + 1]) << 8)
                | (UInt32(slice[offset + 2]) << 16)
                | (UInt32(slice[offset + 3]) << 24)
        }
        let magic = u16(0x38)
        guard magic == Self.magicNumber else { return nil }
        let logBlock = u32(0x18)
        guard logBlock <= 6 else { return nil }
        let blockSize = UInt64(1024) << UInt64(logBlock)
        let incompat = u32(0x60)
        let roCompat = u32(0x64)
        let lo = UInt64(u32(0x04))
        let hi = (incompat & Self.incompat64Bit) != 0 ? (UInt64(u32(0x150)) << 32) : 0
        let blocks = lo | hi
        guard blocks > 0 else { return nil }
        let state = u16(0x3A)
        let rawUUID = Array(slice[0x68..<0x78])
        let hex = rawUUID.map { String(format: "%02x", $0) }.joined()
        let formattedUUID = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.suffix(12))"
        return Self(blockSize: blockSize, blockCount: blocks, state: state,
                    incompat: incompat, roCompat: roCompat, uuid: formattedUUID)
    }

    public static func read(fromRawFile url: URL) throws -> Self? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 1024)
        guard let bytes = try handle.read(upToCount: 1024), bytes.count == 1024 else { return nil }
        return parse(from: bytes)
    }
}

public struct SnapshotEntry: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let bytes: UInt64
    public let modifiedAt: Date?
    public let hasFolder: Bool
    public let hasQcowTag: Bool
    public var isQuickboot: Bool { name == "default_boot" }

    public static func validName(_ raw: String) -> Bool {
        raw.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,31}\z"#, options: .regularExpression) != nil
    }
}

public struct ExpansionBackup: Codable, Equatable {
    public let deviceName: String
    public let createdAt: Date
    public let previousGB: Int
    public let targetGB: Int
    public let encryptedFBE: Bool
    public let reservedTailBytes: UInt64
    public let targetBlocks: UInt64
    public let filesystemUUID: String
    public var verifiedInGuest: Bool
    public var verifiedGuestGB: Double?
    public var verifiedPackages: Int?
}

public struct ExpansionBackupInfo: Equatable {
    public let manifest: ExpansionBackup
    public let allocatedBytes: UInt64
}

public enum ExpansionEngineMode: Equatable {
    case blankConfigOnly
    case hostDirect(String)
    case guestMaintenance
    case unavailable(String)

    public var label: String {
        switch self {
        case .blankConfigOnly: return "未初始化设备 · 直接写入容量配置"
        case .hostDirect(let source): return "本机离线直扩（\(source)）"
        case .guestMaintenance: return "Android 15 离线维护引擎"
        case .unavailable(let reason): return reason
        }
    }

    public var available: Bool {
        if case .unavailable = self { return false }
        return true
    }
}

public struct PreflightCheck: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let passed: Bool
}

public struct StorageReport: Equatable {
    public let deviceName: String
    public let configuredGB: Int
    public let isBlank: Bool
    public let isOffline: Bool
    public let virtualBytes: UInt64
    public let userdataBytes: UInt64
    public let overlayBytes: UInt64
    public let snapshotBytes: UInt64
    public let reclaimableBytes: UInt64
    public let hostAvailableBytes: UInt64
    public let requiredBackupBytes: UInt64
    public let snapshots: [SnapshotEntry]
    public let backup: ExpansionBackupInfo?
    public let encryptedFBE: Bool
    public let reservedTailBytes: UInt64
    public let hasEncryptionKeyDisk: Bool
    public let layoutValid: Bool
    public let layoutSummary: String
    public let safetyIssue: String?
    public let engineMode: ExpansionEngineMode

    public var totalHostBytes: UInt64 { userdataBytes + overlayBytes + snapshotBytes }
    public var availableTargets: [Int] { Profile.sizes.filter { $0 > configuredGB } }

    public func preflight(targetGB: Int) -> [PreflightCheck] {
        let sizeValid = Profile.sizes.contains(targetGB) && (isBlank || targetGB > configuredGB)
        let needed = isBlank ? UInt64(268_435_456) : requiredBackupBytes
        let spaceOK = hostAvailableBytes == 0 || hostAvailableBytes >= needed
        return [
            PreflightCheck(
                id: "offline",
                title: "关机与进程锁检查",
                detail: isOffline ? "实例已关机，未检测到活动 QEMU 锁" : "实例运行中或进程锁尚未释放，请先关机",
                passed: isOffline
            ),
            PreflightCheck(
                id: "safety",
                title: "目标容量与磁盘引用安全",
                detail: safetyIssue ?? (sizeValid ? "计划从 \(configuredGB) GB 扩展至 \(targetGB) GB" : "请选择大于 \(configuredGB) GB 的有效档位"),
                passed: safetyIssue == nil && sizeValid
            ),
            PreflightCheck(
                id: "layout",
                title: "加密与 ext4 分区布局",
                detail: layoutSummary,
                passed: isBlank || layoutValid
            ),
            PreflightCheck(
                id: "space",
                title: "Mac 可用磁盘空间",
                detail: "可用 \(DiskFormatting.bytes(hostAvailableBytes))，备份及周转至少需 \(DiskFormatting.bytes(needed))",
                passed: spaceOK
            ),
            PreflightCheck(
                id: "engine",
                title: "离线扩容工具链",
                detail: engineMode.label,
                passed: engineMode.available
            )
        ]
    }

    public func validateExpansion(to targetGB: Int) throws {
        for item in preflight(targetGB: targetGB) where !item.passed {
            throw Issue("\(item.title)未通过：\(item.detail)")
        }
    }
}

public enum DiskFormatting {
    public static func bytes(_ count: UInt64) -> String {
        let gib = Double(count) / 1_073_741_824
        if gib >= 1.0 { return String(format: "%.2f GB", gib) }
        let mib = Double(count) / 1_048_576
        if mib >= 1.0 { return String(format: "%.1f MB", mib) }
        if count == 0 { return "0 MB" }
        return String(format: "%.0f KB", Double(count) / 1024)
    }
}

private struct QcowInfo: Decodable {
    struct Snap: Decodable {
        let name: String
        let dateSec: TimeInterval?
        enum CodingKeys: String, CodingKey {
            case name
            case dateSec = "date-sec"
        }
    }
    let virtualSize: UInt64
    let actualSize: UInt64?
    let corrupt: Bool?
    let snapshots: [Snap]?
    enum CodingKeys: String, CodingKey {
        case virtualSize = "virtual-size"
        case actualSize = "actual-size"
        case corrupt, snapshots
    }
}

private struct E2fsTools {
    let e2fsck: URL
    let resize2fs: URL
    let supportsModernFeatures: Bool
    let label: String
}

extension Android {
    private var qemuImgURL: URL { root.appendingPathComponent("emulator/qemu-img") }

    static func defaultModernToolDirectories() -> [URL] {
        [
            URL(fileURLWithPath: "/opt/homebrew/opt/e2fsprogs/sbin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/opt/e2fsprogs/sbin", isDirectory: true)
        ]
    }

    private func resolveHostE2fsTools(extraDirectories: [URL]? = nil) -> [E2fsTools] {
        let fm = FileManager.default
        var found = [E2fsTools]()
        let dirs = extraDirectories ?? Self.defaultModernToolDirectories()
        for dir in dirs {
            let fsck = dir.appendingPathComponent("e2fsck")
            let resize = dir.appendingPathComponent("resize2fs")
            if fm.isExecutableFile(atPath: fsck.path), fm.isExecutableFile(atPath: resize.path) {
                let modern = Self.isModernE2fsck(fsck)
                found.append(E2fsTools(e2fsck: fsck, resize2fs: resize,
                                       supportsModernFeatures: modern,
                                       label: modern ? "e2fsprogs ≥ 1.43" : dir.path))
            }
        }
        let sdkFsck = root.appendingPathComponent("emulator/bin64/e2fsck")
        let sdkResize = root.appendingPathComponent("emulator/bin64/resize2fs")
        if fm.isExecutableFile(atPath: sdkFsck.path), fm.isExecutableFile(atPath: sdkResize.path) {
            let modern = Self.isModernE2fsck(sdkFsck)
            found.append(E2fsTools(e2fsck: sdkFsck, resize2fs: sdkResize,
                                   supportsModernFeatures: modern,
                                   label: modern ? "SDK e2fsprogs" : "SDK e2fsprogs 1.42"))
        }
        return found
    }

    private static func isModernE2fsck(_ binary: URL) -> Bool {
        guard let output = try? runBinary(binary, ["-V"], allowedExitCodes: [0, 1, 8, 16], timeout: 4) else {
            return false
        }
        // e.g. "e2fsck 1.47.1 (...)" vs "e2fsck 1.42.13 (...)"
        guard let match = output.range(of: #"e2fsck\s+\d+\.\d+"#, options: .regularExpression) else {
            return false
        }
        let versionPart = output[match].dropFirst("e2fsck".count)
        let parts = versionPart.split(whereSeparator: { !$0.isNumber })
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return false }
        return major > 1 || (major == 1 && minor >= 43)
    }

    @discardableResult
    static func runBinary(_ executable: URL, _ args: [String], cwd: URL? = nil,
                          env: [String: String]? = nil, allowedExitCodes: Set<Int32> = [0],
                          timeout: Double = 120) throws -> String {
        let p = Process()
        p.executableURL = executable
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        if let env { p.environment = env }
        p.standardInput = FileHandle.nullDevice

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("island-cmd-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let outURL = temp.appendingPathComponent("out")
        let errURL = temp.appendingPathComponent("err")
        try Data().write(to: outURL)
        try Data().write(to: errURL)
        let out = try FileHandle(forUpdating: outURL)
        let err = try FileHandle(forUpdating: errURL)
        defer { try? out.close(); try? err.close() }
        p.standardOutput = out
        p.standardError = err

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if p.isRunning { p.terminate() }
            throw Issue("\(executable.lastPathComponent) 执行超时。")
        }
        try out.seek(toOffset: 0)
        try err.seek(toOffset: 0)
        let outText = String(decoding: try out.readToEnd() ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let errText = String(decoding: try err.readToEnd() ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [outText, errText].filter { !$0.isEmpty }.joined(separator: "\n")
        guard allowedExitCodes.contains(p.terminationStatus) else {
            let detail = combined.isEmpty ? "\(executable.lastPathComponent) 退出码 \(p.terminationStatus)" : combined
            throw Issue(String(detail.suffix(1200)))
        }
        return combined
    }

    private static func allocatedBytes(at url: URL) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        func singleFileSize(_ file: URL) -> UInt64 {
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            let values = try? file.resourceValues(forKeys: keys)
            if let allocated = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize {
                return UInt64(max(0, allocated))
            }
            return UInt64(max(0, values?.fileSize ?? 0))
        }
        if !isDir.boolValue { return singleFileSize(url) }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        var sum: UInt64 = 0
        for case let child as URL in enumerator {
            if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                sum += singleFileSize(child)
            }
        }
        return sum
    }

    private static func hostFreeSpace(near url: URL) -> UInt64 {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return UInt64(important)
        }
        if let standard = values?.volumeAvailableCapacity, standard > 0 {
            return UInt64(standard)
        }
        return 0
    }

    private func backupDirectory(for name: String, store: AVDStore) -> URL {
        store.base.appendingPathComponent(".island-backups", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    public func readExpansionBackup(for name: String) -> ExpansionBackupInfo? {
        readExpansionBackup(for: name, store: .standard)
    }

    func readExpansionBackup(for name: String, store: AVDStore) -> ExpansionBackupInfo? {
        let dir = backupDirectory(for: name, store: store)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(ExpansionBackup.self, from: data) else {
            return nil
        }
        return ExpansionBackupInfo(manifest: manifest, allocatedBytes: Self.allocatedBytes(at: dir))
    }

    @discardableResult
    public func verifyExpandedGuest(_ device: Device, guest: GuestSample) -> ExpansionBackup? {
        verifyExpandedGuest(device, guest: guest, store: .standard)
    }

    @discardableResult
    func verifyExpandedGuest(_ device: Device, guest: GuestSample,
                             store: AVDStore) -> ExpansionBackup? {
        guard device.ready, let info = readExpansionBackup(for: device.name, store: store),
              !info.manifest.verifiedInGuest else { return nil }
        let expectedMin = Double(info.manifest.targetGB) * 0.88
        guard guest.storage.isFinite, guest.storage >= expectedMin else { return nil }
        let pkgCount = (try? packages(on: device).count)
        var updated = info.manifest
        updated.verifiedInGuest = true
        updated.verifiedGuestGB = guest.storage
        updated.verifiedPackages = pkgCount
        let manifestURL = backupDirectory(for: device.name, store: store).appendingPathComponent("manifest.json")
        if let encoded = try? JSONEncoder().encode(updated) {
            try? encoded.write(to: manifestURL, options: .atomic)
        }
        return updated
    }

    public func removeExpansionBackup(for deviceName: String) throws -> UInt64 {
        try removeExpansionBackup(for: deviceName, store: .standard)
    }

    func removeExpansionBackup(for deviceName: String, store: AVDStore) throws -> UInt64 {
        let dir = backupDirectory(for: deviceName, store: store)
        guard FileManager.default.fileExists(atPath: dir.path) else { return 0 }
        let freed = Self.allocatedBytes(at: dir)
        try FileManager.default.removeItem(at: dir)
        return freed
    }

    private func inspectQcow(_ file: URL, shareRead: Bool) -> QcowInfo? {
        guard FileManager.default.isExecutableFile(atPath: qemuImgURL.path),
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        let args = (shareRead ? ["info", "-U", "--output=json", file.path] : ["info", "--output=json", file.path])
        guard let json = try? Self.runBinary(qemuImgURL, args, timeout: 10),
              let start = json.firstIndex(of: "{"),
              let decoded = try? JSONDecoder().decode(QcowInfo.self, from: Data(json[start...].utf8)) else {
            return nil
        }
        return decoded
    }

    private func readActiveSuperblock(avdDir: URL, shareRead: Bool) -> Ext4Superblock? {
        let qcow = avdDir.appendingPathComponent("userdata-qemu.img.qcow2")
        let raw = avdDir.appendingPathComponent("userdata-qemu.img")
        let fm = FileManager.default
        if fm.fileExists(atPath: qcow.path), fm.isExecutableFile(atPath: qemuImgURL.path) {
            let head = fm.temporaryDirectory.appendingPathComponent("island-sb-" + UUID().uuidString)
            defer { try? fm.removeItem(at: head) }
            let args = (shareRead ? ["dd", "-U"] : ["dd"])
                + ["bs=512", "count=8", "if=\(qcow.path)", "of=\(head.path)"]
            if (try? Self.runBinary(qemuImgURL, args, cwd: avdDir, timeout: 10)) != nil,
               let bytes = try? Data(contentsOf: head) {
                return Ext4Superblock.parse(from: bytes)
            }
        }
        if fm.fileExists(atPath: raw.path) {
            return try? Ext4Superblock.read(fromRawFile: raw)
        }
        return nil
    }

    public func inspectStorage(for device: Device) throws -> StorageReport {
        try inspectStorage(for: device, store: .standard, extraToolDirs: nil)
    }

    func inspectStorage(for device: Device, store: AVDStore,
                        extraToolDirs: [URL]? = nil) throws -> StorageReport {
        let fm = FileManager.default
        let dir = try store.directory(device.name)
        let profile = (try? store.readProfile(device.name)) ?? Profile()
        let configuredGB = profile.capacity
        let isOffline = device.serial == nil && !store.inUse(dir)
        let blank = (try? store.isBlank(device)) == true

        let rawData = dir.appendingPathComponent("userdata-qemu.img")
        let qcowData = dir.appendingPathComponent("userdata-qemu.img.qcow2")
        let userdataBytes = Self.allocatedBytes(at: rawData) + Self.allocatedBytes(at: qcowData)

        let overlayNames = [
            "system.img.qcow2", "vendor.img.qcow2", "cache.img", "cache.img.qcow2",
            "sdcard.img", "sdcard.img.qcow2", "encryptionkey.img", "encryptionkey.img.qcow2"
        ]
        let overlayBytes = overlayNames.reduce(UInt64(0)) {
            $0 + Self.allocatedBytes(at: dir.appendingPathComponent($1))
        }

        let snapshotsDir = dir.appendingPathComponent("snapshots", isDirectory: true)
        let qcowInfo = inspectQcow(qcowData, shareRead: !isOffline)
        var snapMap = [String: (bytes: UInt64, date: Date?, folder: Bool, qcow: Bool)]()
        if let folders = try? fm.contentsOfDirectory(at: snapshotsDir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) {
            for item in folders where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let tag = item.lastPathComponent
                let modified = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                snapMap[tag] = (Self.allocatedBytes(at: item), modified, true, false)
            }
        }
        for snap in qcowInfo?.snapshots ?? [] {
            let tag = snap.name
            let existing = snapMap[tag]
            let snapDate = existing?.date ?? snap.dateSec.map { Date(timeIntervalSince1970: $0) }
            snapMap[tag] = (existing?.bytes ?? 0, snapDate, existing?.folder ?? false, true)
        }
        let snapshots = snapMap.map { key, value in
            SnapshotEntry(name: key, bytes: value.bytes, modifiedAt: value.date,
                          hasFolder: value.folder, hasQcowTag: value.qcow)
        }.sorted { a, b in
            if a.isQuickboot != b.isQuickboot { return a.isQuickboot }
            return (a.modifiedAt ?? .distantPast) > (b.modifiedAt ?? .distantPast)
        }
        let snapshotBytes = Self.allocatedBytes(at: snapshotsDir)
        let cacheReclaim = Self.allocatedBytes(at: dir.appendingPathComponent("cache.img.qcow2"))
            + (snapshots.first(where: \.isQuickboot)?.bytes ?? 0)

        var safetyIssue: String?
        let config = (try? store.values(dir.appendingPathComponent("config.ini"))) ?? [:]
        for (key, path) in config where key.hasSuffix(".path") && key != "skin.path" && path.hasPrefix("/") {
            safetyIssue = "实例引用了外部磁盘路径 \(key)，不支持原地扩容"
        }
        for candidate in [rawData, qcowData, dir.appendingPathComponent("encryptionkey.img"),
                          dir.appendingPathComponent("encryptionkey.img.qcow2")]
        where fm.fileExists(atPath: candidate.path) {
            if (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                safetyIssue = "\(candidate.lastPathComponent) 为符号链接，已阻止修改"
            }
        }
        if safetyIssue == nil, fm.fileExists(atPath: qcowData.path) {
            do { try store.validateBacking(qcowData) }
            catch { safetyIssue = error.localizedDescription }
        }
        if safetyIssue == nil, qcowInfo?.corrupt == true {
            safetyIssue = "userdata-qemu.img.qcow2 标记为损坏，请先检查备份"
        }

        let rawLogicalBytes = (try? fm.attributesOfItem(atPath: rawData.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let virtualBytes = qcowInfo?.virtualSize ?? rawLogicalBytes
        let hasEncKey = fm.fileExists(atPath: dir.appendingPathComponent("encryptionkey.img").path)
            || fm.fileExists(atPath: dir.appendingPathComponent("encryptionkey.img.qcow2").path)

        let sb = blank ? nil : readActiveSuperblock(avdDir: dir, shareRead: !isOffline)
        let encryptedFBE = sb?.hasEncryptionFBE ?? false
        var reservedTail: UInt64 = 0
        var layoutValid = false
        var layoutSummary = "尚未初始化（首次启动前可直接更改容量）"

        if !blank {
            if !fm.fileExists(atPath: rawData.path) {
                layoutSummary = "未找到标准 userdata-qemu.img 数据镜像"
            } else if let sb {
                if virtualBytes >= sb.filesystemBytes, (virtualBytes - sb.filesystemBytes) <= 536_870_912 {
                    reservedTail = virtualBytes - sb.filesystemBytes
                    if encryptedFBE && !hasEncKey {
                        layoutSummary = "检测到 FBE 加密 ext4，但缺少 encryptionkey.img 元数据盘"
                    } else if !sb.hasCleanState {
                        layoutSummary = "ext4 超级块存在错误标记，请先冷启动自检或从备份恢复"
                    } else {
                        layoutValid = true
                        let encText = encryptedFBE ? "FBE 加密 ext4" : "标准 ext4"
                        let tailText = reservedTail > 0 ? " · 尾部保留 \(reservedTail / 1_048_576) MiB" : ""
                        layoutSummary = "\(encText) · 块大小 \(sb.blockSize) B\(tailText)"
                    }
                } else {
                    layoutSummary = "ext4 文件系统尺寸与虚拟磁盘容量不匹配，已拒绝扩容"
                }
            } else {
                layoutSummary = isOffline
                    ? "无法识别 ext4 超级块（非标准分区表或全盘裸加密布局）"
                    : "设备运行中，关机后可校验 ext4 超级块与加密布局"
            }
        }

        let hostTools = resolveHostE2fsTools(extraDirectories: extraToolDirs)
        let engineMode: ExpansionEngineMode = {
            if blank { return .blankConfigOnly }
            guard fm.isExecutableFile(atPath: qemuImgURL.path) else {
                return .unavailable("缺少 SDK emulator/qemu-img 工具")
            }
            if let sb {
                if let direct = hostTools.first(where: { !sb.requiresModernE2fsprogs || $0.supportsModernFeatures }) {
                    return .hostDirect(direct.label)
                }
                if missing.isEmpty && hasImage {
                    return .guestMaintenance
                }
                return .unavailable("此加密分区需 e2fsprogs ≥ 1.43 或完整 Android 15 SDK 维护镜像")
            }
            return isOffline ? .unavailable("未能识别文件系统格式") : .unavailable("请先关闭设备后再检测工具链")
        }()

        let encAlloc = Self.allocatedBytes(at: dir.appendingPathComponent("encryptionkey.img"))
            + Self.allocatedBytes(at: dir.appendingPathComponent("encryptionkey.img.qcow2"))
        // Since base userdata-qemu.img is moved O(1) into backup on the same volume and flattened raw is newly written,
        // host disk needs room for the flattened active userdata bytes + encryptionkey copy + 512 MiB safety buffer.
        let requiredBackupBytes = userdataBytes + encAlloc + 536_870_912
        let hostFree = Self.hostFreeSpace(near: store.base)
        let backup = readExpansionBackup(for: device.name, store: store)

        return StorageReport(
            deviceName: device.name,
            configuredGB: configuredGB,
            isBlank: blank,
            isOffline: isOffline,
            virtualBytes: virtualBytes,
            userdataBytes: userdataBytes,
            overlayBytes: overlayBytes,
            snapshotBytes: snapshotBytes,
            reclaimableBytes: cacheReclaim,
            hostAvailableBytes: hostFree,
            requiredBackupBytes: requiredBackupBytes,
            snapshots: snapshots,
            backup: backup,
            encryptedFBE: encryptedFBE,
            reservedTailBytes: reservedTail,
            hasEncryptionKeyDisk: hasEncKey,
            layoutValid: layoutValid,
            layoutSummary: layoutSummary,
            safetyIssue: safetyIssue,
            engineMode: engineMode
        )
    }

    public func expandStorage(to targetGB: Int, for device: Device,
                              progress: ((String) -> Void)? = nil) throws -> ExpansionBackup {
        try expandStorage(to: targetGB, for: device, store: .standard, extraToolDirs: nil, progress: progress)
    }

    func expandStorage(to targetGB: Int, for device: Device, store: AVDStore,
                       extraToolDirs: [URL]? = nil,
                       progress: ((String) -> Void)? = nil) throws -> ExpansionBackup {
        let report = try inspectStorage(for: device, store: store, extraToolDirs: extraToolDirs)
        try report.validateExpansion(to: targetGB)
        let dir = try store.offline(device)
        if report.isBlank {
            try store.initializeStorage(targetGB, for: device)
            return ExpansionBackup(
                deviceName: device.name, createdAt: Date(), previousGB: report.configuredGB,
                targetGB: targetGB, encryptedFBE: false, reservedTailBytes: 0,
                targetBlocks: 0, filesystemUUID: "", verifiedInGuest: true
            )
        }

        let fm = FileManager.default
        let backupsRoot = store.base.appendingPathComponent(".island-backups", isDirectory: true)
        try fm.createDirectory(at: backupsRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let finalBackupDir = backupsRoot.appendingPathComponent(device.name, isDirectory: true)
        let stageBackupDir = backupsRoot.appendingPathComponent(".\(device.name)-stage-\(UUID().uuidString)", isDirectory: true)
        let filesDir = stageBackupDir.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        progress?("正在自动备份原始磁盘与元数据…")
        let copiedNames = ["config.ini", "config.ini.island-original", "hardware-qemu.ini",
                           "encryptionkey.img", "encryptionkey.img.qcow2"]
        let movedNames = ["userdata-qemu.img", "userdata-qemu.img.qcow2", "snapshots",
                          "system.img.qcow2", "vendor.img.qcow2", "cache.img.qcow2"]

        do {
            for name in copiedNames {
                let src = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) {
                    try fm.copyItem(at: src, to: filesDir.appendingPathComponent(name))
                }
            }
            for name in movedNames {
                let src = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) {
                    try fm.moveItem(at: src, to: filesDir.appendingPathComponent(name))
                }
            }
        } catch {
            // Restore any already-moved items before cleaning staging directory.
            for name in movedNames {
                let backed = filesDir.appendingPathComponent(name)
                let dst = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: backed.path), !fm.fileExists(atPath: dst.path) {
                    try? fm.moveItem(at: backed, to: dst)
                }
            }
            try? fm.removeItem(at: stageBackupDir)
            throw Issue("扩容前备份未完成，未修改原磁盘：\(error.localizedDescription)")
        }

        let prevBackupTemp = backupsRoot.appendingPathComponent(".\(device.name)-prev-\(UUID().uuidString)", isDirectory: true)
        if fm.fileExists(atPath: finalBackupDir.path) {
            try? fm.moveItem(at: finalBackupDir, to: prevBackupTemp)
        }
        do {
            try fm.moveItem(at: stageBackupDir, to: finalBackupDir)
            try? fm.removeItem(at: prevBackupTemp)
        } catch {
            // Rollback immediately if backup directory promotion fails.
            try? Self.restoreBackupFiles(from: filesDir, to: dir)
            if fm.fileExists(atPath: prevBackupTemp.path) {
                try? fm.moveItem(at: prevBackupTemp, to: finalBackupDir)
            }
            try? fm.removeItem(at: stageBackupDir)
            throw error
        }

        let activeFilesDir = finalBackupDir.appendingPathComponent("files", isDirectory: true)
        do {
            progress?("正在合并虚拟磁盘叠层并扩展至 \(targetGB) GB…")
            let backedQcow = activeFilesDir.appendingPathComponent("userdata-qemu.img.qcow2")
            let backedRaw = activeFilesDir.appendingPathComponent("userdata-qemu.img")
            let targetRaw = dir.appendingPathComponent("userdata-qemu.img")

            if fm.fileExists(atPath: backedQcow.path) {
                _ = try Self.runBinary(
                    qemuImgURL,
                    ["convert", "-f", "qcow2", "-O", "raw", backedQcow.lastPathComponent, targetRaw.path],
                    cwd: activeFilesDir,
                    timeout: 300
                )
            } else {
                try fm.copyItem(at: backedRaw, to: targetRaw)
            }

            let backedEncQcow = activeFilesDir.appendingPathComponent("encryptionkey.img.qcow2")
            if fm.fileExists(atPath: backedEncQcow.path) {
                let targetEnc = dir.appendingPathComponent("encryptionkey.img")
                let mergedEnc = dir.appendingPathComponent("encryptionkey.img.merged")
                _ = try Self.runBinary(
                    qemuImgURL,
                    ["convert", "-f", "qcow2", "-O", "raw", backedEncQcow.lastPathComponent, mergedEnc.path],
                    cwd: activeFilesDir,
                    timeout: 60
                )
                if fm.fileExists(atPath: targetEnc.path) { try fm.removeItem(at: targetEnc) }
                try fm.moveItem(at: mergedEnc, to: targetEnc)
                try? fm.removeItem(at: dir.appendingPathComponent("encryptionkey.img.qcow2"))
            }
            try? fm.removeItem(at: dir.appendingPathComponent("hardware-qemu.ini"))

            let currentLogical = (try fm.attributesOfItem(atPath: targetRaw.path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard let beforeSB = try Ext4Superblock.read(fromRawFile: targetRaw),
                  currentLogical >= beforeSB.filesystemBytes,
                  (currentLogical - beforeSB.filesystemBytes) <= 536_870_912 else {
                throw Issue("合并后的 ext4 超级块校验失败。")
            }
            let reservedTail = currentLogical - beforeSB.filesystemBytes
            let targetDiskBytes = UInt64(targetGB) * 1_073_741_824
            guard targetDiskBytes > currentLogical, targetDiskBytes > reservedTail else {
                throw Issue("目标容量必须大于当前磁盘容量。")
            }
            let targetBlocks = (targetDiskBytes - reservedTail) / beforeSB.blockSize

            _ = try Self.runBinary(qemuImgURL, ["resize", "-f", "raw", targetRaw.path, "\(targetGB)G"], timeout: 60)
            let resizedLogical = (try fm.attributesOfItem(atPath: targetRaw.path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard resizedLogical == targetDiskBytes else {
                throw Issue("虚拟磁盘文件扩展后尺寸不符。")
            }

            let hostTools = resolveHostE2fsTools(extraDirectories: extraToolDirs)
            if let direct = hostTools.first(where: { !beforeSB.requiresModernE2fsprogs || $0.supportsModernFeatures }) {
                progress?("正在离线检查并扩展 ext4 文件系统（\(direct.label)）…")
                _ = try Self.runBinary(direct.e2fsck, ["-pf", targetRaw.path], allowedExitCodes: [0, 1, 2], timeout: 240)
                _ = try Self.runBinary(direct.resize2fs, ["-f", targetRaw.path, String(targetBlocks)], allowedExitCodes: [0], timeout: 240)
                _ = try Self.runBinary(direct.e2fsck, ["-pf", targetRaw.path], allowedExitCodes: [0, 1, 2], timeout: 240)
            } else {
                progress?("正在启动无界面 Android 15 离线维护环境扩展加密分区…")
                try resizeViaGuestMaintenance(
                    device: device,
                    targetRaw: targetRaw,
                    expectedDiskBytes: targetDiskBytes,
                    expectedUUID: beforeSB.uuid,
                    targetBlocks: targetBlocks
                )
            }

            progress?("正在核验扩容后的超级块与配置…")
            guard let afterSB = try Ext4Superblock.read(fromRawFile: targetRaw) else {
                throw Issue("扩容后无法读取 ext4 超级块。")
            }
            guard afterSB.uuid == beforeSB.uuid else {
                throw Issue("扩容后文件系统 UUID 不一致。")
            }
            guard afterSB.blockCount == targetBlocks else {
                throw Issue("扩容后 ext4 块数（\(afterSB.blockCount)）未达到目标（\(targetBlocks)）。")
            }
            guard afterSB.hasCleanState else {
                throw Issue("扩容后 ext4 文件系统状态包含错误标记。")
            }

            try store.setValues(["disk.dataPartition.size": "\(targetGB)G"], for: device)

            let manifest = ExpansionBackup(
                deviceName: device.name,
                createdAt: Date(),
                previousGB: report.configuredGB,
                targetGB: targetGB,
                encryptedFBE: beforeSB.hasEncryptionFBE,
                reservedTailBytes: reservedTail,
                targetBlocks: targetBlocks,
                filesystemUUID: beforeSB.uuid,
                verifiedInGuest: false
            )
            try JSONEncoder().encode(manifest).write(
                to: finalBackupDir.appendingPathComponent("manifest.json"),
                options: .atomic
            )
            return manifest
        } catch {
            try? Self.restoreBackupFiles(from: activeFilesDir, to: dir)
            try? fm.removeItem(at: finalBackupDir)
            throw Issue("扩容失败，已自动回滚至原始 \(report.configuredGB) GB 状态。\n原因：\(error.localizedDescription)")
        }
    }

    public func rollbackExpansion(for device: Device) throws -> Int {
        try rollbackExpansion(for: device, store: .standard)
    }

    func rollbackExpansion(for device: Device, store: AVDStore) throws -> Int {
        let dir = try store.offline(device)
        guard let info = readExpansionBackup(for: device.name, store: store) else {
            throw Issue("未找到可用的扩容备份。")
        }
        let backupDir = backupDirectory(for: device.name, store: store)
        let filesDir = backupDir.appendingPathComponent("files", isDirectory: true)
        guard FileManager.default.fileExists(atPath: filesDir.path) else {
            throw Issue("扩容备份目录不完整，已中止回滚。")
        }
        try Self.restoreBackupFiles(from: filesDir, to: dir)
        try? FileManager.default.removeItem(at: backupDir)
        return info.manifest.previousGB
    }

    private static func restoreBackupFiles(from filesDir: URL, to avdDir: URL) throws {
        let fm = FileManager.default
        let managed = [
            "userdata-qemu.img", "userdata-qemu.img.qcow2", "snapshots",
            "system.img.qcow2", "vendor.img.qcow2", "cache.img.qcow2",
            "encryptionkey.img", "encryptionkey.img.qcow2",
            "config.ini", "config.ini.island-original", "hardware-qemu.ini"
        ]
        for name in managed {
            let current = avdDir.appendingPathComponent(name)
            if fm.fileExists(atPath: current.path) {
                try fm.removeItem(at: current)
            }
        }
        for name in managed {
            let backed = filesDir.appendingPathComponent(name)
            if fm.fileExists(atPath: backed.path) {
                try fm.moveItem(at: backed, to: avdDir.appendingPathComponent(name))
            }
        }
    }

    private func resizeViaGuestMaintenance(device: Device, targetRaw: URL,
                                           expectedDiskBytes: UInt64, expectedUUID: String,
                                           targetBlocks: UInt64) throws {
        guard let sysImageID = preferredImage else {
            throw Issue("未找到 Android 15 系统镜像。")
        }
        let fm = FileManager.default
        let sysDir = root.appendingPathComponent(sysImageID.replacingOccurrences(of: ";", with: "/"), isDirectory: true)
        let maintDir = fm.temporaryDirectory.appendingPathComponent("island-maint-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: maintDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: maintDir) }

        let scratchData = maintDir.appendingPathComponent("scratch-data.img")
        let scratchKey = maintDir.appendingPathComponent("scratch-key.img")
        let scratchSD = maintDir.appendingPathComponent("scratch-sd.img")
        let scratchPad = maintDir.appendingPathComponent("scratch-pad.img")

        _ = try Self.runBinary(qemuImgURL, ["create", "-f", "raw", scratchData.path, "384M"], timeout: 15)
        _ = try Self.runBinary(qemuImgURL, ["create", "-f", "raw", scratchSD.path, "16M"], timeout: 15)
        _ = try Self.runBinary(qemuImgURL, ["create", "-f", "raw", scratchPad.path, "16M"], timeout: 15)
        let templateKey = sysDir.appendingPathComponent("encryptionkey.img")
        if fm.fileExists(atPath: templateKey.path) {
            try fm.copyItem(at: templateKey, to: scratchKey)
        } else {
            _ = try Self.runBinary(qemuImgURL, ["create", "-f", "raw", scratchKey.path, "20M"], timeout: 15)
        }

        let logFile = maintDir.appendingPathComponent("maint.log")
        try Data().write(to: logFile)
        let logHandle = try FileHandle(forWritingTo: logFile)
        defer { try? logHandle.close() }

        var chosenPort = 0
        let emuBinary = root.appendingPathComponent("emulator/emulator")
        var env = ProcessInfo.processInfo.environment
        env["ANDROID_HOME"] = root.path
        env["ANDROID_SDK_ROOT"] = root.path
        let proc = try Ports.start { port in
            chosenPort = port
            var args = [
                "-avd", device.name,
                "-port", String(port),
                "-no-window", "-no-audio", "-no-boot-anim", "-no-snapshot",
                "-cores", "2", "-memory", "2048", "-gpu", "swiftshader",
                "-data", scratchData.path,
                "-sdcard", scratchSD.path
            ]
            if fm.fileExists(atPath: scratchKey.path) {
                args += ["-encryption-key", scratchKey.path]
            }
            // Attach a dummy drive first so vold's /devices/*/block/vdf rule never touches maint_target.
            args += [
                "-qemu", "-m", "2048",
                "-drive", "if=none,id=island_pad,file=\(scratchPad.path),format=raw",
                "-device", "virtio-blk-pci,drive=island_pad",
                "-drive", "if=none,id=island_target,file=\(targetRaw.path),format=raw,cache=writeback",
                "-device", "virtio-blk-pci,drive=island_target"
            ]
            let p = Process()
            p.executableURL = emuBinary
            p.arguments = args
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = logHandle
            p.standardError = logHandle
            return p
        }
        let serial = "emulator-\(chosenPort)"
        defer {
            _ = try? adb(["-s", serial, "emu", "kill"], timeout: 5)
            for _ in 0..<40 {
                if !proc.isRunning { break }
                Thread.sleep(forTimeInterval: 0.25)
            }
            if proc.isRunning { proc.terminate(); proc.waitUntilExit() }
        }

        var booted = false
        for _ in 0..<75 {
            guard proc.isRunning else {
                throw Issue("离线维护虚拟机提前退出。")
            }
            Thread.sleep(forTimeInterval: 1.0)
            if let status = try? adb(["-s", serial, "shell", "getprop", "sys.boot_completed"], timeout: 4),
               status.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                booted = true
                break
            }
        }
        guard booted else {
            throw Issue("等待离线维护环境连接 ADB 超时。请在可访问本机 ADB 的环境中执行加密分区扩容，或安装 Homebrew e2fsprogs。")
        }

        let cleanUUID = expectedUUID.lowercased()
        let maintScript = """
        su 0 sh -c '
        set -e
        FOUND=""
        for d in /dev/block/vd*; do
          case "$d" in /dev/block/vda|/dev/block/vdb|/dev/block/vdc|/dev/block/vdd|/dev/block/vde|/dev/block/vdf) continue ;; esac
          grep -q "^$d " /proc/mounts && continue
          SZ=$(blockdev --getsize64 "$d" 2>/dev/null || echo 0)
          [ "$SZ" = "\(expectedDiskBytes)" ] || continue
          ID=$(blkid -s UUID -o value "$d" 2>/dev/null | tr "A-Z" "a-z" || true)
          if [ "$ID" = "\(cleanUUID)" ]; then FOUND="$d"; break; fi
        done
        [ -n "$FOUND" ] || { echo "TARGET_NOT_FOUND"; exit 11; }
        /system/bin/e2fsck -pf "$FOUND" || [ $? -le 2 ]
        /system/bin/resize2fs -f "$FOUND" \(targetBlocks)
        /system/bin/e2fsck -pf "$FOUND" || [ $? -le 2 ]
        sync
        echo "RESIZE_OK:$FOUND"
        '
        """
        let output = try adb(["-s", serial, "shell", maintScript], timeout: 240)
        guard output.contains("RESIZE_OK:") else {
            throw Issue("维护环境未确认文件系统扩展结果：\(output)")
        }
        _ = try? adb(["-s", serial, "shell", "su 0 sync"], timeout: 6)
        _ = try? adb(["-s", serial, "emu", "kill"], timeout: 6)
        for _ in 0..<60 {
            if !proc.isRunning { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    // MARK: - Snapshots & Disk Space Reclamation

    public func saveSnapshot(_ name: String, on device: Device) throws {
        guard device.ready else { throw Issue("请等待设备启动完成后再保存快照。") }
        guard SnapshotEntry.validName(name) else {
            throw Issue("快照名称需以字母或数字开头，仅含字母、数字、下划线或短横线，最长 32 个字符。")
        }
        _ = try verified(device)
        let reply = try adb(["-s", device.serial ?? "", "emu", "avd", "snapshot", "save", name], timeout: 90)
        if reply.contains("KO:") || !reply.contains("OK") {
            throw Issue("保存快照失败：\(reply)")
        }
    }

    public func loadSnapshot(_ name: String, on device: Device) throws {
        guard device.ready else { throw Issue("设备未就绪，关机状态下可使用「从此快照启动」。") }
        guard SnapshotEntry.validName(name) else { throw Issue("快照名称无效。") }
        _ = try verified(device)
        let reply = try adb(["-s", device.serial ?? "", "emu", "avd", "snapshot", "load", name], timeout: 90)
        if reply.contains("KO:") || !reply.contains("OK") {
            throw Issue("恢复快照失败：\(reply)")
        }
    }

    public func deleteSnapshot(_ name: String, on device: Device) throws {
        try deleteSnapshot(name, on: device, store: .standard)
    }

    func deleteSnapshot(_ name: String, on device: Device, store: AVDStore) throws {
        guard SnapshotEntry.validName(name) else { throw Issue("快照名称无效。") }
        if device.ready {
            _ = try verified(device)
            let reply = try adb(["-s", device.serial ?? "", "emu", "avd", "snapshot", "delete", name], timeout: 60)
            if reply.contains("KO:") {
                throw Issue("删除快照失败：\(reply)")
            }
            return
        }
        let dir = try store.offline(device)
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: qemuImgURL.path),
           let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "qcow2" {
                if let info = inspectQcow(item, shareRead: false),
                   info.snapshots?.contains(where: { $0.name == name }) == true {
                    _ = try? Self.runBinary(qemuImgURL, ["snapshot", "-d", name, item.path], timeout: 45)
                }
            }
        }
        let folder = dir.appendingPathComponent("snapshots", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: folder.path) {
            try fm.removeItem(at: folder)
        }
    }

    public func reclaimDiskSpace(for device: Device, clearQuickboot: Bool = false) throws -> UInt64 {
        try reclaimDiskSpace(for: device, clearQuickboot: clearQuickboot, store: .standard)
    }

    func reclaimDiskSpace(for device: Device, clearQuickboot: Bool = false,
                          store: AVDStore) throws -> UInt64 {
        if device.ready {
            let target = try verified(device)
            _ = try adb(target + ["shell", "su 0 sm fstrim 2>/dev/null || sm fstrim"], timeout: 30)
            return 0
        }
        let dir = try store.offline(device)
        let fm = FileManager.default
        let before = Self.allocatedBytes(at: dir)

        if clearQuickboot {
            try? deleteSnapshot("default_boot", on: device, store: store)
        }

        for disposable in ["cache.img.qcow2", "multiinstance.lock"] {
            let file = dir.appendingPathComponent(disposable)
            if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) }
        }
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "tmp" {
                try? fm.removeItem(at: item)
            }
        }

        let snapshotsDir = dir.appendingPathComponent("snapshots", isDirectory: true)
        let hasSnapshotFolders = ((try? fm.contentsOfDirectory(atPath: snapshotsDir.path)) ?? [])
            .contains { !$0.hasPrefix(".") }
        // Compact userdata-qemu.img.qcow2 into sparse base raw image when no snapshots remain on it.
        let qcowData = dir.appendingPathComponent("userdata-qemu.img.qcow2")
        let rawData = dir.appendingPathComponent("userdata-qemu.img")
        if !hasSnapshotFolders,
           fm.isExecutableFile(atPath: qemuImgURL.path),
           fm.fileExists(atPath: qcowData.path),
           fm.fileExists(atPath: rawData.path),
           (try? store.validateBacking(qcowData)) != nil,
           let info = inspectQcow(qcowData, shareRead: false),
           info.corrupt != true,
           (info.snapshots ?? []).isEmpty {
            let compacted = dir.appendingPathComponent(".userdata-compact-\(UUID().uuidString).img")
            do {
                _ = try Self.runBinary(
                    qemuImgURL,
                    ["convert", "-f", "qcow2", "-O", "raw", qcowData.lastPathComponent, compacted.path],
                    cwd: dir,
                    timeout: 300
                )
                let oldRawBackup = dir.appendingPathComponent(".userdata-old-\(UUID().uuidString).img")
                try fm.moveItem(at: rawData, to: oldRawBackup)
                do {
                    try fm.moveItem(at: compacted, to: rawData)
                    try? fm.removeItem(at: qcowData)
                    try? fm.removeItem(at: oldRawBackup)
                } catch {
                    try? fm.moveItem(at: oldRawBackup, to: rawData)
                    try? fm.removeItem(at: compacted)
                }
            } catch {
                try? fm.removeItem(at: compacted)
            }
        }

        let after = Self.allocatedBytes(at: dir)
        return before > after ? (before - after) : 0
    }
}
