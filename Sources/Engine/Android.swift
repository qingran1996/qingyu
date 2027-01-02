import Foundation

public struct Issue: LocalizedError {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

public struct Device: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public var serial: String?
    public var ready = false
    public var conflict = false
    var transport: String?
    var target: [String] {
        if let transport { return ["-t", transport] }
        return ["-s", serial ?? ""]
    }
}

public struct Android: Sendable {
    public let root: URL
    public var players: [String: PlayerIdentity] = [:]
    public var autoAnglePackages: Set<String>
    public static let aospImage = "system-images;android-35;default;arm64-v8a"
    public static let googleImage = "system-images;android-35;google_apis;arm64-v8a"
    public static let image = aospImage
    public init(root: URL, autoAnglePackages: Set<String> = []) {
        self.root = root
        self.autoAnglePackages = autoAnglePackages
    }
    public static var standard: URL {
        let env = ProcessInfo.processInfo.environment
        if let path = env["ANDROID_HOME"] ?? env["ANDROID_SDK_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk")
    }
    public var missing: [String] {
        var items = [String]()
        if !executable("emulator/emulator") { items.append("Android Emulator") }
        if !executable("platform-tools/adb") { items.append("ADB") }
        return items
    }
    private func executable(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(path).path)
    }
    public var manager: String? {
        let folder = root.appendingPathComponent("cmdline-tools")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return (["latest"] + names.sorted { $0.localizedStandardCompare($1) == .orderedDescending })
            .map { "cmdline-tools/\($0)/bin/avdmanager" }.first(where: executable)
    }
    public func hasSystemImage(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(id.replacingOccurrences(of: ";", with: "/") + "/system.img").path)
    }
    public var hasAOSPImage: Bool { hasSystemImage(Self.aospImage) }
    public var hasGoogleImage: Bool { hasSystemImage(Self.googleImage) }
    public var preferredImage: String? {
        if hasAOSPImage { return Self.aospImage }
        if hasGoogleImage { return Self.googleImage }
        return nil
    }
    public var hasImage: Bool { preferredImage != nil }
    public static var java: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/Applications/Android Studio.app/Contents/jbr/Contents/Home",
                     home + "/.local/share/mise/installs/java/corretto-17",
                     ProcessInfo.processInfo.environment["JAVA_HOME"] ?? ""]
        return paths.first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0 + "/bin/java") }
    }
    private func process(_ tool: String, _ args: [String]) -> Process {
        let p = Process()
        p.executableURL = root.appendingPathComponent(tool)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["ANDROID_HOME"] = root.path
        env["ANDROID_SDK_ROOT"] = root.path
        if let java = Self.java { env["JAVA_HOME"] = java }
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        return p
    }

    // Called off the UI thread. Keep stderr separate from machine-readable adb output.
    func run(_ tool: String, _ args: [String], timeout: Double = 15) throws -> String {
        let p = process(tool, args)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        func output(_ name: String) throws -> FileHandle {
            let file = dir.appendingPathComponent(name)
            try Data().write(to: file)
            return try FileHandle(forUpdating: file)
        }
        let out = try output("out"), err = try output("err")
        p.standardOutput = out
        p.standardError = err
        if tool.hasSuffix("/avdmanager") {
            let input = try output("in")
            try input.write(contentsOf: Data("no\n".utf8))
            try input.seek(toOffset: 0)
            p.standardInput = input
        }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if p.isRunning { p.terminate() }
            throw Issue("\(tool) 执行超时，请刷新设备状态。")
        }
        func read(_ handle: FileHandle) throws -> String {
            try handle.seek(toOffset: 0)
            return String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let result = try read(out)
        if p.terminationStatus != 0 {
            let detail = try read(err)
            throw Issue(String(([detail, result].filter { !$0.isEmpty }.joined(separator: "\n").nilIfEmpty ?? "\(tool) 执行失败").suffix(1400)))
        }
        return result
    }

    func adb(_ args: [String], timeout: Double = 10) throws -> String {
        try run("platform-tools/adb", args, timeout: timeout)
    }
    func avdName(_ serial: String) throws -> String? {
        try adb(["-s", serial, "emu", "avd", "name"], timeout: 4).split(whereSeparator: \.isNewline).first.map(String.init)
    }
    private func matchesGuest(_ d: Device) throws -> Bool {
        let guest = try adb(d.target + ["shell", "getprop", "ro.boot.qemu.avd_name"])
        return guest == d.name
    }

    func verified(_ d: Device) throws -> [String] {
        guard let serial = d.serial, !d.conflict, try avdName(serial) == d.name,
              try matchesGuest(d) else {
            throw Issue("控制台与 Android 设备不匹配，已阻止操作。请关闭对应模拟器窗口后从青屿重新启动。")
        }
        return d.target
    }

    public func devices(checking endpoints: [EmulatorEndpoint] = []) throws -> [Device] {
        var devices = try run("emulator/emulator", ["-list-avds"]).split(whereSeparator: \.isNewline)
            .map { Device(name: String($0)) }
        if devices.isEmpty { return [] }
        let connected = try adb(["devices", "-l"])
        for line in connected.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields[1] == "device", fields[0].hasPrefix("emulator-") else { continue }
            let serial = String(fields[0])
            guard let name = try? avdName(serial),
                  let i = devices.firstIndex(where: { $0.name == name }) else { continue }
            devices[i].serial = serial
            if let field = fields.first(where: { $0.hasPrefix("transport_id:") }),
               let id = UInt64(field.dropFirst("transport_id:".count)) {
                devices[i].transport = String(id)
            }
            let probe = "getprop sys.boot_completed; getprop ro.boot.qemu.avd_name"
            if let status = try? adb(devices[i].target + ["shell", probe]).split(whereSeparator: \.isNewline),
               status.first == "1" {
                devices[i].ready = status.count == 2 && status[1] == name
                devices[i].conflict = !devices[i].ready
            }
        }
        for endpoint in endpoints {
            guard let index = devices.firstIndex(where: { $0.name == endpoint.name }),
                  devices[index].ready else { continue }
            if devices[index].serial != endpoint.serial || !endpoint.ownsPorts() {
                devices[index].ready = false
                devices[index].conflict = true
            }
        }
        return devices
    }
    public static func valid(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,47}\z"#, options: .regularExpression) != nil
    }
    public func create(_ name: String, storageGB: Int = 32) throws {
        try create(name, storageGB: storageGB, store: .standard)
    }
    func create(_ name: String, storageGB: Int, store: AVDStore) throws {
        guard Profile.sizes.contains(storageGB) else { throw Issue("请选择有效的存储容量。") }
        try store.checkNew(name)
        guard Self.valid(name), let manager, let selectedImage = preferredImage else {
            throw Issue("请检查名称、命令行工具和 Android 15 ARM64 镜像。")
        }
        _ = try run(manager, ["create", "avd", "-n", name, "-k", selectedImage, "-d", "pixel_6"], timeout: 90)
        try store.initializeStorage(storageGB, for: Device(name: name))
        _ = try? store.configureHardware(Profile(), for: Device(name: name))
    }
    public func boot(_ device: Device, cold: Bool, profile: Profile? = nil, snapshot: String? = nil, logDirectory: URL? = nil) throws -> Process {
        try launch(device, cold: cold, profile: profile, snapshot: snapshot, logDirectory: logDirectory,
                   protect: false, recovery: false).process
    }

    public func managedBoot(_ device: Device, cold: Bool, profile: Profile, snapshot: String? = nil) throws -> ManagedBoot {
        try launch(device, cold: cold, profile: profile, snapshot: snapshot, logDirectory: nil,
                   protect: true, recovery: false)
    }

    public func recoverSnapshotBoot(_ device: Device, profile: Profile) throws -> Process {
        guard let current = try devices().first(where: { $0.name == device.name }),
              current.serial == nil, !current.conflict else { throw Issue("设备已连接或身份不明确，已取消冷启动。") }
        _ = try AVDStore.standard.offline(current)
        try Task.checkCancellation()
        return try launch(current, cold: true, profile: profile, snapshot: nil, logDirectory: nil,
                          protect: false, recovery: true).process
    }

    private func launch(_ device: Device, cold: Bool, profile: Profile?, snapshot: String?,
                        logDirectory: URL?, protect: Bool, recovery: Bool) throws -> ManagedBoot {
        guard device.serial == nil else { throw Issue("设备已启动") }
        if let snapshot, !SnapshotEntry.validName(snapshot) {
            throw Issue("快照名称无效。")
        }
        let flags = try profile?.arguments() ?? []
        if let dir = try? AVDStore.standard.directory(device.name), AVDStore.standard.inUse(dir) {
            throw Issue("设备进程尚未退出，请稍后再试。")
        }
        var fresh = cold
        if let profile {
            let changed = (try? AVDStore.standard.configureHardware(profile, for: device)) ?? false
            if changed { fresh = true }
        }
        if fresh, snapshot != nil {
            throw Issue("当前存在待生效的硬件变更，需先执行冷启动，暂不能加载旧快照。")
        }
        let logs = try logDirectory ?? InstanceLogs.standard.directory(device.name)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let url = logs.appendingPathComponent(UUID().uuidString + ".log")
        try Data().write(to: url)
        let log = try FileHandle(forWritingTo: url)
        let launcher = try PlayerBundle.launcher(for: root, name: device.name, identity: players[device.name])
        let snapArgs: [String]
        if recovery { snapArgs = ["-no-snapshot"] }
        else if fresh { snapArgs = ["-no-snapshot-load"] }
        else if let snapshot { snapArgs = ["-snapshot", snapshot, "-no-snapshot-save"] }
        else { snapArgs = [] }
        var attempt: SnapshotAttempt?
        if protect && !fresh {
            let dir = try AVDStore.standard.offline(device)
            let name = snapshot ?? "default_boot"
            if snapshot != nil || FileManager.default.fileExists(atPath: dir.appendingPathComponent("snapshots/default_boot").path) {
                attempt = try SnapshotAttempt.protect(directory: dir, name: name, log: url)
            }
        }
        var launched = false
        defer { if !launched { attempt?.discardTemporaryCopy() } }
        let process = try Ports.start { port in
            let control = profile?.clipboardEnabled == true
                ? ["-grpc-use-token", "-grpc", String(ClipboardEndpoint.port(for: port))] : []
            let args = ["-avd", device.name, "-port", String(port)] + control + snapArgs + flags
            let p = process("emulator/emulator", args)
            if let launcher {
                p.executableURL = launcher
                if ToolbarVisibility.plugin(sdk: root) != nil, let dir = try? AVDStore.standard.directory(device.name) {
                    // A read-only preference directory must not prevent a normal boot.
                    try? ToolbarVisibility(avd: dir).configure(p, name: device.name, port: port)
                }
            }
            p.standardOutput = log
            p.standardError = log
            try InstanceLogs.attach(log, to: p)
            return p
        }
        launched = true
        return ManagedBoot(process: process, snapshot: attempt)
    }
    public enum Action { case stop, install(URL), launch(String), back, home, recents }
    public func packages(on device: Device) throws -> [String] {
        guard device.ready else {
            throw Issue("设备未就绪，请刷新后重试。")
        }
        let output = try adb(verified(device) + ["shell", "pm", "list", "packages", "-3"])
        return output.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("package:") }
            .map { String($0.dropFirst(8)) }.sorted()
    }
    // Non-essential GMS and consumer preloads that bloat idle RAM; excludes WebView, IME, Launcher, and ANGLE.
    public static let bloatPackages: [String] = [
        "com.google.android.gms", "com.google.android.gsf", "com.android.vending",
        "com.google.android.apps.wellbeing", "com.google.android.googlequicksearchbox",
        "com.google.android.apps.messaging", "com.google.android.as", "com.google.android.as.oss",
        "com.google.android.settings.intelligence", "com.google.android.calendar",
        "com.google.android.apps.safetyhub", "com.google.android.tts",
        "com.google.android.deskclock", "com.google.android.dialer", "com.google.android.contacts",
        "com.google.android.videos", "com.google.android.youtube", "com.google.android.apps.maps",
        "com.google.android.apps.photos", "com.google.android.apps.docs", "com.google.android.gm",
        "com.android.chrome", "com.google.android.apps.wallpaper", "com.google.android.feedback",
        "com.google.android.printservice.recommendation", "com.android.printspooler",
        "com.google.android.marvin.talkback", "com.google.android.apps.restore",
        "com.google.android.setupwizard", "com.google.android.partnersetup",
        "com.google.android.projection.gearhead", "com.google.mainline.adservices",
        "com.google.android.adservices.api", "com.google.android.ondevicepersonalization.services"
    ]

    public func applySystemSlimming(_ slim: Bool, to d: Device) throws -> Int {
        let target = try verified(d)
        let listed = try adb(target + ["shell", "pm", "list", "packages", slim ? "-e" : "-d"], timeout: 10)
        let present = Set(listed.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("package:") }.map { String($0.dropFirst(8)) })
        let candidates = Self.bloatPackages.filter { present.contains($0) }
        let scale = slim ? "0" : "1.0"
        let anim = "settings put global window_animation_scale \(scale); settings put global transition_animation_scale \(scale); settings put global animator_duration_scale \(scale)"
        if candidates.isEmpty {
            if slim {
                _ = try? adb(target + ["shell", "su 0 sh -c '\(anim); echo 200 > /proc/sys/vm/vfs_cache_pressure' 2>/dev/null || (\(anim))"], timeout: 10)
            } else {
                _ = try? adb(target + ["shell", anim], timeout: 10)
            }
            return 0
        }
        if slim {
            let rootOps = candidates.map { "pm disable --user 0 \($0) 2>/dev/null || pm disable-user --user 0 \($0) 2>/dev/null || true; am force-stop \($0) 2>/dev/null || true" }.joined(separator: "; ")
            let userOps = candidates.map { "pm disable-user --user 0 \($0) 2>/dev/null || true; am force-stop \($0) 2>/dev/null || true" }.joined(separator: "; ")
            let script = "su 0 sh -c '\(rootOps); \(anim); sync; echo 3 > /proc/sys/vm/drop_caches; echo 200 > /proc/sys/vm/vfs_cache_pressure' 2>/dev/null || (\(userOps); \(anim))"
            let reply = (try? adb(target + ["shell", script], timeout: 30)) ?? ""
            return reply.components(separatedBy: "new state: disabled").count - 1
        } else {
            let rootOps = candidates.map { "pm enable --user 0 \($0) 2>/dev/null || true" }.joined(separator: "; ")
            let script = "su 0 sh -c '\(rootOps); \(anim)' 2>/dev/null || (\(rootOps); \(anim))"
            let reply = (try? adb(target + ["shell", script], timeout: 25)) ?? ""
            return reply.components(separatedBy: "new state: enabled").count - 1
        }
    }

    // Flushes PackageManager restrictions via Android ShutdownThread before cold-booting clean.
    public func solidifyAndRestart(_ d: Device, profile: Profile?) throws -> Process {
        if let error = profile?.validation { throw Issue(error) }
        let dir = try AVDStore.standard.directory(d.name)
        let target = try verified(d)
        _ = try? adb(target + ["shell", "su 0 svc power shutdown 2>/dev/null || svc power shutdown"], timeout: 8)
        for step in 0..<90 {
            Thread.sleep(forTimeInterval: 0.5)
            if step == 24, AVDStore.standard.inUse(dir) {
                _ = try? adb(["-s", d.serial ?? "", "emu", "kill"], timeout: 5)
            }
            if !AVDStore.standard.inUse(dir), (try? avdName(d.serial ?? "")) == nil {
                return try boot(Device(name: d.name), cold: true, profile: profile)
            }
        }
        throw Issue("等待 \(d.name) 关机超时，请确认设备退出后再启动。")
    }

    public func restart(_ d: Device, profile: Profile?) throws -> Process {
        if let error = profile?.validation { throw Issue(error) }
        let dir = try AVDStore.standard.directory(d.name)
        try perform(.stop, on: d)
        for _ in 0..<90 {
            Thread.sleep(forTimeInterval: 0.5)
            if !AVDStore.standard.inUse(dir), (try? avdName(d.serial ?? "")) == nil {
                return try boot(Device(name: d.name), cold: true, profile: profile)
            }
        }
        throw Issue("等待 \(d.name) 关机超时，请确认设备退出后再启动。")
    }

    public func applyOrientation(_ value: Orientation, to d: Device) throws {
        let target = try verified(d)
        let auto = value == .automatic
        // The framebuffer is already in its natural long/short orientation.
        _ = try adb(target + ["shell","wm","user-rotation"] + (auto ? ["free"] : ["lock","0"]))
    }

    // Android stores the pair in separate settings. Serialize automatic
    // discovery with manual edits so neither observes a half-written pair.
    private static let driverLock = NSLock()

    private func readDrivers(_ target: [String]) throws -> Drivers {
        try Drivers(["angle_gl_driver_selection_pkgs", "angle_gl_driver_selection_values"].map {
            try adb(target + ["shell","settings","get","global",$0])
        })
    }

    public func gameDrivers(on d: Device) throws -> [String: GameDriver] {
        Self.driverLock.lock()
        defer { Self.driverLock.unlock() }
        let drivers = try readDrivers(verified(d))
        return Dictionary(uniqueKeysWithValues: zip(drivers.names, drivers.values).map { ($0, GameDriver(rawValue: $1) ?? .system) })
    }

    public func setAngle(_ enabled: Bool, package: String, on d: Device) throws {
        try setDriver(enabled ? .angle : .system, package: package, on: d)
    }

    public func setDriver(_ driver: GameDriver, package: String, on d: Device) throws {
        guard package.range(of: #"^[a-zA-Z0-9_.]+\z"#, options: .regularExpression) != nil,
              try packages(on: d).contains(package) else { throw Issue("无法确认应用包名。") }
        let target = try verified(d)
        _ = try writeDriver(driver, package: package, target: target, automatic: false)
        _ = try adb(target + ["shell", "am", "force-stop", "--user", "current", package])
        try perform(.launch(package), on: d)
    }

    // Apply only to an installed compatible app. Never stop or start an app on discovery.
    @discardableResult
    public func configureRecommendedDriver(for package: String, on device: Device) throws -> Bool {
        guard autoAnglePackages.contains(package),
              try packages(on: device).contains(package) else { return false }
        return try writeDriver(.angle, package: package, target: verified(device), automatic: true)
    }

    @discardableResult
    public func configureRecommendedDrivers(on device: Device) throws -> Bool {
        guard !autoAnglePackages.isEmpty else { return false }
        let installed = Set(try packages(on: device))
        let target = try verified(device)
        var changed = false
        for pkg in autoAnglePackages.sorted() where installed.contains(pkg) {
            if try writeDriver(.angle, package: pkg, target: target, automatic: true) {
                changed = true
            }
        }
        return changed
    }

    private func writeDriver(_ driver: GameDriver, package: String, target: [String], automatic: Bool) throws -> Bool {
        Self.driverLock.lock()
        defer { Self.driverLock.unlock() }
        func shell(_ args: [String]) throws -> String { try adb(target + ["shell"] + args) }
        let keys = ["angle_gl_driver_selection_pkgs", "angle_gl_driver_selection_values"]
        let old = try readDrivers(target)
        if automatic {
            guard !old.names.contains(package) else { return false }
            let features = try shell(["pm", "list", "features"])
            guard features.contains("feature:android.hardware.vulkan.version") else { return false }
        }
        var desired = old
        desired.set(driver, for: package, explicitDefault: autoAnglePackages.contains(package))
        func update(_ pair: [String]) throws {
            for (key, value) in zip(keys, pair) {
                _ = try shell(value == "null" ? ["settings", "delete", "global", key] : ["settings", "put", "global", key, value])
            }
            guard try readDrivers(target).pair == pair else { throw Issue("系统未应用图形驱动偏好。") }
        }
        if old.pair != desired.pair {
            do { try update(desired.pair) }
            catch {
                do { try update(old.pair) } catch { throw Issue("写入和恢复驱动偏好失败，请在 Android 开发者选项中检查。") }
                throw error
            }
        }
        return old.pair != desired.pair
    }

    func configureAfterInstall(on device: Device) throws {
        do { _ = try configureRecommendedDrivers(on: device) }
        catch { throw Issue("APK 已安装，自动配置图形驱动失败，请刷新重试。\n" + error.localizedDescription) }
    }

    public func preview(on d: Device) throws -> Data {
        let target = try verified(d)
        let p = process("platform-tools/adb", target + ["exec-out", "screencap", "-p"])
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) { if p.isRunning { p.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, data.starts(with: [137,80,78,71]) else { throw Issue("未能读取屏幕。") }
        return data
    }

    public func perform(_ action: Action, across devices: [Device]) throws {
        guard !devices.isEmpty else { throw Issue("没有就绪的设备。") }
        var failed = [String]()
        for device in devices {
            do { try perform(action, on: device) }
            catch { failed.append("\(device.name) · \(error.localizedDescription)") }
        }
        if !failed.isEmpty {
            throw Issue("成功 \(devices.count - failed.count) 台，失败 \(failed.count) 台\n" + failed.joined(separator: "\n"))
        }
    }

    public func perform(_ action: Action, on device: Device) throws {
        let target = try verified(device)
        switch action {
        case .stop: _ = try adb(["-s", device.serial ?? "", "emu", "kill"])
        case .install(let url):
            guard device.ready, url.pathExtension.lowercased() == "apk", url.isFileURL else { throw Issue("请等待开机完成并选择 APK 文件。") }
            let result = try adb(target + ["install", "-r", url.path], timeout: 180)
            guard result.split(whereSeparator: \.isNewline).contains("Success") else { throw Issue(result.nilIfEmpty ?? "安装未成功") }
            try configureAfterInstall(on: device)
        case .launch(let package):
            guard device.ready, package.range(of: #"^[a-zA-Z0-9_.]+\z"#, options: .regularExpression) != nil else {
                throw Issue("无效的应用包名。")
            }
            if autoAnglePackages.contains(package) { try configureRecommendedDriver(for: package, on: device) }
            let intent = ["-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER"]
            let query = try adb(target + ["shell", "cmd", "package", "query-activities",
                                          "--components", "--user", "current"] + intent + [package])
            let component = query.split(whereSeparator: \.isNewline).map(String.init).first {
                $0.hasPrefix(package + "/") && $0.range(of: #"^[a-zA-Z0-9_.]+/[a-zA-Z0-9_.]+\z"#, options: .regularExpression) != nil
            }
            guard let component else { throw Issue("未找到可用的桌面入口。\n" + String(query.prefix(240))) }
            let result = try adb(target + ["shell", "am", "start", "--user", "current"] + intent + ["-n", component])
            if result.contains("Error:") { throw Issue(result) }
        case .back, .home, .recents:
            let key: String
            switch action { case .back: key = "4"; case .home: key = "3"; default: key = "187" }
            _ = try adb(target + ["shell", "input", "keyevent", key])
        }
    }
}
private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
