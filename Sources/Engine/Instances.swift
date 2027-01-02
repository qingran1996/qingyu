import Foundation

struct AVDStore: Sendable {
    let base: URL
    private var fm: FileManager { .default }

    static var standard: AVDStore {
        let env = ProcessInfo.processInfo.environment
        let home = env["ANDROID_USER_HOME"] ?? env["ANDROID_EMULATOR_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.android"
        return AVDStore(base: URL(fileURLWithPath: env["ANDROID_AVD_HOME"] ?? home + "/avd"))
    }

    func values(_ file: URL) throws -> [String: String] {
        var result = [String: String]()
        for line in try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { result[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces) }
        }
        return result
    }
    func directory(_ name: String) throws -> URL {
        guard !name.contains("/"), !name.isEmpty,
              let path = try values(base.appendingPathComponent(name + ".ini"))["path"], path.hasPrefix("/")
        else { throw Issue("找不到此设备的 AVD 目录。") }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func offline(_ source: Device) throws -> URL {
        let dir = try directory(source.name)
        guard source.serial == nil, !inUse(dir) else { throw Issue("请先关闭 \(source.name)，等模拟器退出后重试。") }
        return dir
    }
    func inUse(_ dir: URL) -> Bool {
        let lock = dir.appendingPathComponent("hardware-qemu.ini.lock")
        if fm.fileExists(atPath: lock.path) {
            guard let raw = try? String(contentsOf: lock, encoding: .utf8),
                  let pid = Int32(raw.prefix(while: \.isNumber)), pid > 1 else { return true }
            if kill(pid, 0) == 0 || errno != ESRCH { return true }
        }
        // A failed renderer can release the PID file while QEMU still has
        // the instance open. Check the live owner, not the empty file alone.
        let multi = dir.appendingPathComponent("multiinstance.lock")
        guard fm.fileExists(atPath: multi.path) else { return false }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        probe.arguments = ["-t", multi.path]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        do { try probe.run(); probe.waitUntilExit() } catch { return true }
        return probe.terminationStatus != 1
    }
    func checkNew(_ name: String) throws {
        guard Android.valid(name), !fm.fileExists(atPath: base.appendingPathComponent(name + ".ini").path),
              !fm.fileExists(atPath: base.appendingPathComponent(name + ".avd").path) else {
            throw Issue("该名称无效或设备已存在，未覆盖任何文件。")
        }
    }

    // Emulator 37 ignores -dpi-device. Only update density on a stopped AVD.
    func setDensity(_ dpi: Int, for device: Device) throws {
        try setValues(["hw.lcd.density": String(dpi)], for: device)
    }

    private static let slimHardwareOverrides: [String: String] = [
        "hw.camera.back": "none", "hw.camera.front": "none",
        "hw.gsmModem": "no", "hw.gps": "no",
        "hw.accelerometer": "no", "hw.accelerometer_uncalibrated": "no",
        "hw.gyroscope": "no", "hw.audioInput": "no",
        "hw.dPad": "no", "hw.rotaryInput": "no", "hw.trackBall": "no",
        "showDeviceFrame": "no",
        "hw.sensors.gyroscope_uncalibrated": "no", "hw.sensors.heading": "no",
        "hw.sensors.heart_rate": "no", "hw.sensors.humidity": "no",
        "hw.sensors.light": "no", "hw.sensors.magnetic_field": "no",
        "hw.sensors.magnetic_field_uncalibrated": "no", "hw.sensors.orientation": "no",
        "hw.sensors.pressure": "no", "hw.sensors.proximity": "no",
        "hw.sensors.rgbclight": "no", "hw.sensors.temperature": "no",
        "hw.sensors.wrist_tilt": "no"
    ]

    private static let standardHardwareOverrides: [String: String] = [
        "hw.camera.back": "emulated", "hw.gsmModem": "yes", "hw.gps": "yes",
        "hw.accelerometer": "yes", "hw.accelerometer_uncalibrated": "yes",
        "hw.gyroscope": "yes", "hw.audioInput": "yes",
        "hw.sensors.gyroscope_uncalibrated": "yes", "hw.sensors.humidity": "yes",
        "hw.sensors.light": "yes", "hw.sensors.magnetic_field": "yes",
        "hw.sensors.magnetic_field_uncalibrated": "yes", "hw.sensors.orientation": "yes",
        "hw.sensors.pressure": "yes", "hw.sensors.proximity": "yes",
        "hw.sensors.temperature": "yes"
    ]

    // Returns true when virtual hardware layout changed and requires bypassing stale snapshots.
    @discardableResult
    func configureHardware(_ profile: Profile, for device: Device) throws -> Bool {
        var updates = profile.slim ? Self.slimHardwareOverrides : Self.standardHardwareOverrides
        // Android needs the accelerometer for the emulator's rotation buttons.
        if profile.slim && profile.orientation == .automatic {
            updates["hw.accelerometer"] = "yes"
        }
        if profile.slim, (try? isBlank(device)) == true {
            updates["hw.sdCard"] = "no"
        }
        let dir = try offline(device)
        let current = (try? values(dir.appendingPathComponent("config.ini"))) ?? [:]
        let hardwareChanged = updates.contains { key, value in
            key != "showDeviceFrame" && current[key] != nil && current[key] != value
        }
        updates["hw.lcd.density"] = String(profile.dpi)
        try setValues(updates, for: device)
        return hardwareChanged
    }

    func isBlank(_ device: Device) throws -> Bool {
        guard device.serial == nil else { return false }
        let dir = try directory(device.name)
        let files = try fm.contentsOfDirectory(atPath: dir.path)
        let path = try values(dir.appendingPathComponent("config.ini"))["disk.dataPartition.path"] ?? ""
        return (path.isEmpty || path == "<temp>") && !files.contains(where: {
            $0.hasPrefix("userdata") || $0 == "snapshots" || $0 == "hardware-qemu.ini"
        })
    }

    func initializeStorage(_ gb: Int, for device: Device) throws {
        _ = try offline(device)
        guard Profile.sizes.contains(gb), try isBlank(device)
        else { throw Issue("仅支持为尚未初始化的标准设备设置容量。已保留原始磁盘。") }
        try setValues(["disk.dataPartition.size": "\(gb)G"], for: device)
    }

    func setValues(_ updates: [String: String], for device: Device) throws {
        guard !updates.isEmpty else { return }
        let dir = try offline(device)
        let file = dir.appendingPathComponent("config.ini")
        let backup = dir.appendingPathComponent("config.ini.island-original")
        let original = try String(contentsOf: file, encoding: .utf8)
        var applied = Set<String>()
        var lines = original.components(separatedBy: "\n").map { line -> String in
            guard let key = line.components(separatedBy: "=").first?.trimmingCharacters(in: .whitespaces),
                  let value = updates[key] else { return line }
            applied.insert(key)
            return "\(key)=\(value)"
        }
        for key in updates.keys.sorted() where !applied.contains(key) {
            if let value = updates[key] { lines.append("\(key)=\(value)") }
        }
        if original.hasSuffix("\n"), lines.last?.isEmpty == false { lines.append("") }
        let updated = lines.joined(separator: "\n")
        guard updated != original else { return }
        if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: file, to: backup) }
        try updated.write(to: file, atomically: true, encoding: .utf8)
    }

    func readProfile(_ name: String) throws -> Profile {
        let info = try values(directory(name).appendingPathComponent("config.ini"))
        var p = Profile()
        if let raw = info["disk.dataPartition.size"]?.uppercased(),
           let size = Int(raw.prefix(while: \.isNumber)), size > 0 {
            let unit = raw.drop(while: \.isNumber)
            switch unit {
            case "G", "GB": p.storageGB = size
            case "M", "MB": p.storageGB = max(1, size / 1024)
            case "": p.storageGB = max(1, size / 1073741824)
            default: break
            }
        }
        p.cores = Int(info["hw.cpu.ncore"] ?? "") ?? 4
        let ram = (info["hw.ramSize"] ?? "4096").uppercased()
        p.memory = (Int(ram.prefix(while: \.isNumber)) ?? 4096) * (ram.contains("G") ? 1024 : 1)
        let w = Int(info["hw.lcd.width"] ?? "") ?? 1080
        let h = Int(info["hw.lcd.height"] ?? "") ?? 1920
        p.longEdge = max(w,h); p.shortEdge = min(w,h)
        p.orientation = w > h || info["hw.initialOrientation"] == "landscape" ? .landscape : .portrait
        p.dpi = Int(info["hw.lcd.density"] ?? "") ?? 420
        p.renderer = Renderer(rawValue: info["hw.gpu.mode"] ?? "") ?? .auto
        return p
    }

    // Publish the .ini last. Never expose a partially copied AVD or share
    // writable disk backing files with the original.
    @discardableResult
    func duplicate(_ source: Device, as name: String,
                   clone: @escaping DeviceCopier.Clone = DeviceCopier.cloneFile) throws -> DeviceCopyResult {
        guard !source.conflict, Android.valid(source.name) else { throw Issue("设备身份不明确。") }
        var copier = DeviceCopier(clone: clone)
        try checkNew(name)
        let src = try offline(source)
        try copier.track(src)
        try copier.track(base.appendingPathComponent(source.name + ".ini"))
        let target = base.appendingPathComponent(name + ".avd", isDirectory: true)
        let staging = base.appendingPathComponent(".island-" + UUID().uuidString, isDirectory: true)
        let descriptor = base.appendingPathComponent(name + ".ini")
        guard let api = try values(base.appendingPathComponent(source.name + ".ini"))["target"],
              api.range(of: #"^android-[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil else { throw Issue("不支持此设备的系统镜像。") }
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let configFile = src.appendingPathComponent("config.ini")
        try copier.track(configFile)
        guard try fm.attributesOfItem(atPath: configFile.path)[.type] as? FileAttributeType == .typeRegular else {
            throw Issue("不支持外链配置。")
        }
        let config = try values(configFile)
        for (key,path) in config where key.hasSuffix(".path") && key != "skin.path" &&
            (path.hasPrefix("/") || path.split(separator: "/").contains("..")) {
            throw Issue("此实例使用外部磁盘路径 \(key)，无法安全复制。")
        }
        let files = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: [.isSymbolicLinkKey])
        for file in files {
            let key = file.lastPathComponent
            guard key.hasSuffix(".img") || key.hasSuffix(".qcow2") || ["data", "modem_simulator", "sdcard", "qemu-version.txt"].contains(key) else { continue }
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Issue("不支持外链磁盘。") }
            if key.hasSuffix(".qcow2") { try validateBacking(file) }
            try copier.copy(file, to: staging.appendingPathComponent(key))
        }
        var lines = try String(contentsOf: configFile, encoding: .utf8)
            .components(separatedBy: .newlines).filter { line in
                !["avd.id","avd.name","avd.ini.displayname","AvdId"].contains(line.components(separatedBy: "=")[0].trimmingCharacters(in: .whitespaces))
            }
        lines += ["avd.id=<build>", "avd.name=<build>", "avd.ini.displayname=\(name)", ""]
        try lines.joined(separator: "\n").write(to: staging.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)
        guard try offline(source) == src else { throw Issue("源设备位置已改变，已取消复制。") }
        try copier.verifySource()
        try Task.checkCancellation()
        try checkNew(name)
        try fm.moveItem(at: staging, to: target)
        let entry = "avd.ini.encoding=UTF-8\npath=\(target.path)\npath.rel=avd/\(name).avd\ntarget=\(api)\n"
        do { try Data(entry.utf8).write(to: descriptor, options: .withoutOverwriting) }
        catch { try? fm.removeItem(at: target); throw error }
        return copier.result
    }

    func validateBacking(_ file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 20) ?? Data()
        guard header.count == 20, header.prefix(4) == Data([81,70,73,251]) else { throw Issue("无法识别磁盘镜像。") }
        let offset = header[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let length = header[16..<20].reduce(0) { $0 << 8 | Int($1) }
        if length == 0 { return }
        let expected = file.deletingPathExtension().lastPathComponent
        try handle.seek(toOffset: offset)
        guard length == expected.utf8.count, expected.hasSuffix(".img"),
              try handle.read(upToCount: length) == Data(expected.utf8),
              fm.fileExists(atPath: file.deletingPathExtension().path) else {
            throw Issue("磁盘引用了外部基础镜像，已取消复制。")
        }
    }
}

extension Android {
    public func canInitializeStorage(_ d: Device) -> Bool { (try? AVDStore.standard.isBlank(d)) == true }
    public func initializeStorage(_ gb: Int, for d: Device) throws { try AVDStore.standard.initializeStorage(gb, for: d) }
    public func originalProfile(_ device: Device) -> Profile? { try? AVDStore.standard.readProfile(device.name) }
    @discardableResult
    public func duplicate(_ device: Device, as name: String) throws -> DeviceCopyResult {
        try AVDStore.standard.duplicate(device, as: name)
    }
    public func rename(_ device: Device, to name: String) throws {
        guard let manager else { throw Issue("请先安装 Android 命令行工具。") }
        try AVDStore.standard.checkNew(name)
        _ = try AVDStore.standard.offline(device)
        _ = try run(manager, ["move", "avd", "-n", device.name, "-r", name], timeout: 120)
        _ = try AVDStore.standard.directory(name)
        let backups = AVDStore.standard.base.appendingPathComponent(".island-backups", isDirectory: true)
        let oldBackup = backups.appendingPathComponent(device.name, isDirectory: true)
        let newBackup = backups.appendingPathComponent(name, isDirectory: true)
        if FileManager.default.fileExists(atPath: oldBackup.path),
           !FileManager.default.fileExists(atPath: newBackup.path) {
            try? FileManager.default.moveItem(at: oldBackup, to: newBackup)
        }
    }
}
