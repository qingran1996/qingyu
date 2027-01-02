import Foundation

public enum Renderer: String, Codable, CaseIterable, Sendable {
    case auto, host, swiftshader, lavapipe
    public var label: String {
        switch self {
        case .auto: return "自动"
        case .host: return "硬件加速"
        case .swiftshader: return "SwiftShader"
        case .lavapipe: return "Lavapipe"
        }
    }
}

public enum Orientation: String, Codable, CaseIterable, Sendable {
    case landscape = "横屏", portrait = "竖屏", automatic = "自动旋转"
}

public struct Profile: Codable, Equatable, Sendable {
    public var cores = 4
    public var memory = 2048
    public var longEdge = 1600
    public var shortEdge = 900
    public var dpi = 240
    public var orientation: Orientation = .landscape
    public var renderer: Renderer = .auto
    public var vulkan = true
    // Optional fields preserve profiles saved before storage, refresh, and slimming controls.
    public var backgroundFPS: Int?
    public var dynamicFPS: Bool?
    public var tracksWindow: Bool { dynamicFPS == true || (backgroundFPS ?? 0) > 0 || muteInBackground == true }
    public var muteInBackground: Bool?
    public var storageGB: Int?
    public var refreshHz: Int?
    public var clipboardEnabled: Bool?
    public var slimMode: Bool?
    public var capacity: Int {
        get { storageGB ?? 32 }
        set { storageGB = newValue }
    }
    public var refresh: Int {
        get { refreshHz ?? 60 }
        set { refreshHz = newValue }
    }
    public var slim: Bool {
        get { slimMode ?? true }
        set { slimMode = newValue }
    }
    public static let sizes = [16, 32, 64, 128]
    public static var lightweight: Profile {
        var p = Profile()
        p.cores = 2; p.memory = 1792
        p.longEdge = 1280; p.shortEdge = 720; p.dpi = 200; p.refresh = 30
        p.slim = true
        return p
    }
    public init() {}

    public var effectiveRenderer: Renderer { !vulkan && renderer == .auto ? .swiftshader : renderer }
    public var width: Int { orientation == .landscape ? longEdge : shortEdge }
    public var height: Int { orientation == .landscape ? shortEdge : longEdge }
    public var summary: String { "\(cores) 核  ·  \(memory) MB  ·  \(width) × \(height)  ·  \(dpi) DPI" }
    public var validation: String? {
        if ![30, 60].contains(refresh) { return "请选择 30 或 60 Hz。" }
        if !vulkan && renderer == .host { return "此 Mac 的硬件加速依赖 Vulkan。请启用 Vulkan 或切换为软件渲染。" }
        if !(1...8).contains(cores) { return "CPU 请选择 1 至 8 核。" }
        if !(1536...8192).contains(memory) { return "内存应为 1536 至 8192 MB。" }
        if !(480...4096).contains(longEdge) || !(320...2160).contains(shortEdge) || longEdge < shortEdge
            || longEdge % 2 != 0 || shortEdge % 2 != 0 {
            return "长边为 480–4096，短边为 320–2160。请填写偶数，长边不能小于短边。"
        }
        if !(120...640).contains(dpi) || shortEdge * 160 < dpi * 320 {
            return "DPI 应在 120–640 之间，并确保短边至少为 320 dp。请降低 DPI 或增加短边。"
        }
        return nil
    }

    public func arguments() throws -> [String] {
        if let validation { throw Issue(validation) }
        let vsync = refresh == 60 ? [] : ["-vsync-rate", String(refresh)]
        let base = ["-cores", String(cores), "-memory", String(memory), "-skin", "\(width)x\(height)",
                    "-gpu", effectiveRenderer.rawValue]
        let vk = vulkan ? "Vulkan" : "-Vulkan"
        // Emulator 37.3.10 crashes in amodem_state_save during Quick Boot saves
        // when forcing the legacy modem backend with hw.gsmModem=no.
        let features = slim
            ? ["-no-boot-anim", "-no-sim", "-feature", vk + ",-VirtualScene,-ScreenRecording"]
            : ["-feature", vk]
        // API 35 launcher raises -memory below 2560 MB unless QEMU -m overrides it at the tail.
        let qemuTail = (slim || memory < 2560) ? ["-qemu", "-m", String(memory)] : []
        return vsync + base + features + qemuTail
    }

    public static let presets: [(String, Int, Int)] = [
        ("多开", 2, 1792), ("省内存", 4, 1792), ("推荐", 4, 2048),
        ("畅玩", 4, 2560), ("高配", 6, 4096)
    ]
}

public struct Library: Codable {
    public var profiles: [String: Profile] = [:]
    public var templates: [String: Profile] = [:]
    public var standard = Profile()
    public var pending = Set<String>()
    public var favorites: [String: Set<String>] = [:]
    public var optimizationVersion: Int?
    public var schedule = SchedulePolicy()
    public var groups = [DeviceGroup]()
    public var groupMap = [String: String]()
    public internal(set) var players: [String: PlayerIdentity] = [:]
    public var keyMaps: [String: [String: InputAction]] = [:]
    public var windowMemory: [String: WindowMemory] = [:]
    public var windowLayout: WindowLayoutMode = .smartGrid
    public var mediaDirectory: String?
    public var shortcutDirectory: String?
    public var shortcutAutoBoot: Bool?

    enum CodingKeys: String, CodingKey {
        case profiles, templates, standard, pending, favorites, optimizationVersion
        case schedule, groups, groupMap, windowLayout, windowMemory, players, keyMaps, mediaDirectory
        case shortcutDirectory, shortcutAutoBoot
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([String: Profile].self, forKey: .profiles) ?? [:]
        templates = try c.decodeIfPresent([String: Profile].self, forKey: .templates) ?? [:]
        standard = try c.decodeIfPresent(Profile.self, forKey: .standard) ?? Profile()
        pending = try c.decodeIfPresent(Set<String>.self, forKey: .pending) ?? []
        favorites = try c.decodeIfPresent([String: Set<String>].self, forKey: .favorites) ?? [:]
        optimizationVersion = try c.decodeIfPresent(Int.self, forKey: .optimizationVersion)
        schedule = (try c.decodeIfPresent(SchedulePolicy.self, forKey: .schedule) ?? SchedulePolicy()).clamped
        groups = try c.decodeIfPresent([DeviceGroup].self, forKey: .groups) ?? []
        let validIDs = Set(groups.map(\.id))
        groupMap = (try c.decodeIfPresent([String: String].self, forKey: .groupMap) ?? [:])
            .filter { validIDs.contains($0.value) }
        keyMaps = (try? c.decode([String: [String: InputAction]].self, forKey: .keyMaps)) ?? [:]
        players = (try? c.decode([String: PlayerIdentity].self, forKey: .players)) ?? [:]
        assignPlayerNumbers(Array(players.keys))
        windowMemory = (try? c.decode([String: WindowMemory].self, forKey: .windowMemory)) ?? [:]
        windowLayout = try c.decodeIfPresent(WindowLayoutMode.self, forKey: .windowLayout) ?? .smartGrid
        mediaDirectory = try c.decodeIfPresent(String.self, forKey: .mediaDirectory)
        shortcutDirectory = try c.decodeIfPresent(String.self, forKey: .shortcutDirectory)
        shortcutAutoBoot = try c.decodeIfPresent(Bool.self, forKey: .shortcutAutoBoot)
    }

    public mutating func upgradeLegacyDefaults() {
        guard (optimizationVersion ?? 0) < 1 else { return }
        optimizationVersion = 1
        if standard.slimMode == nil {
            standard.slim = true
            if standard.memory == 4096 && standard.cores == 4 { standard.memory = 2048 }
        }
        for (name, var p) in profiles where p.slimMode == nil {
            p.slim = true
            if p.memory == 4096 && p.cores == 4 { p.memory = 2048 }
            profiles[name] = p
            pending.insert(name)
        }
    }

    public mutating func apply(_ p: Profile, to names: [String]) throws {
        if let error = p.validation { throw Issue(error) }
        for name in names {
            profiles[name] = p
            pending.insert(name)
        }
    }
    public mutating func transfer(from source: String, to name: String, rename: Bool) {
        profiles[name] = profiles[source]
        favorites[name] = favorites[source]
        keyMaps[name] = keyMaps[source]
        groupMap[name] = groupMap[source]
        pending.insert(name)
        players[name] = rename ? players.removeValue(forKey: source) : nil
        assignPlayerNumbers([name])
        windowMemory[name] = rename ? windowMemory.removeValue(forKey: source) : nil
        if rename {
            profiles[source] = nil
            favorites[source] = nil
            keyMaps[source] = nil
            groupMap[source] = nil
            pending.remove(source)
        }
    }

    public func group(for deviceName: String) -> DeviceGroup? {
        guard let id = groupMap[deviceName] else { return nil }
        return groups.first { $0.id == id }
    }

    public func devices(in groupID: String?, from all: [Device]) -> [Device] {
        let validIDs = Set(groups.map(\.id))
        guard let groupID else {
            return all.filter { d in
                guard let assigned = groupMap[d.name] else { return true }
                return !validIDs.contains(assigned)
            }
        }
        return all.filter { groupMap[$0.name] == groupID }
    }

    @discardableResult
    public mutating func createGroup(name raw: String, mode: SessionMode = .saved,
                                     mute: GroupMutePolicy = .inherit, staggerSeconds: Int? = nil,
                                     layout: WindowLayoutMode? = nil) throws -> DeviceGroup {
        guard let clean = DeviceGroup.cleanName(raw) else {
            throw Issue("分组名称不能为空，且不超过 24 个字符。")
        }
        guard !groups.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw Issue("分组「\(clean)」已存在。")
        }
        let created = DeviceGroup(name: clean, mode: mode, mute: mute, staggerSeconds: staggerSeconds, layout: layout)
        groups.append(created)
        return created
    }

    public mutating func updateGroup(_ updated: DeviceGroup) throws {
        guard let clean = DeviceGroup.cleanName(updated.name) else {
            throw Issue("分组名称不能为空，且不超过 24 个字符。")
        }
        guard let index = groups.firstIndex(where: { $0.id == updated.id }) else {
            throw Issue("未找到要更新的分组。")
        }
        guard !groups.contains(where: { $0.id != updated.id && $0.name.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw Issue("分组「\(clean)」已存在。")
        }
        var normalized = updated
        normalized.name = clean
        normalized.staggerSeconds = updated.staggerSeconds.map {
            min(max($0, SchedulePolicy.staggerRange.lowerBound), SchedulePolicy.staggerRange.upperBound)
        }
        groups[index] = normalized
    }

    public mutating func deleteGroup(id: String) {
        groups.removeAll { $0.id == id }
        groupMap = groupMap.filter { $0.value != id }
    }

    public mutating func assign(_ deviceNames: [String], to groupID: String?) {
        let valid = groupID.flatMap { id in groups.contains(where: { $0.id == id }) ? id : nil }
        for name in deviceNames {
            groupMap[name] = valid
        }
    }
}

public enum GameDriver: String, CaseIterable, Codable {
    case system = "default", angle, native
    public var label: String {
        switch self {
        case .system: return "系统默认"
        case .angle: return "Android ANGLE"
        case .native: return "原生 GLES"
        }
    }
}

// Android stores per-package preferences in two parallel comma-separated lists.
struct Drivers {
    var names: [String]
    var values: [String]
    init(_ pair: [String]) throws {
        func split(_ s: String) -> [String] {
            (s == "null" || s.isEmpty) ? [] : s.components(separatedBy: ",")
        }
        names = split(pair[0])
        values = split(pair[1])
        guard names.count == values.count, Set(names).count == names.count,
              (names + values).allSatisfy({ $0.range(of: #"^[a-zA-Z0-9_.]+\z"#, options: .regularExpression) != nil })
        else { throw Issue("Android 的驱动偏好格式不完整，已保留原设置。") }
    }
    var pair: [String] { names.isEmpty ? ["null", "null"] : [names.joined(separator: ","), values.joined(separator: ",")] }
    mutating func set(_ driver: GameDriver, for package: String, explicitDefault: Bool = false) {
        // An explicit "default" is Android's system driver and doubles as
        // the per-device opt-out for packages with an automatic preference.
        if explicitDefault && driver == .system {
            if let index = names.firstIndex(of: package) { values[index] = driver.rawValue }
            else { names.append(package); values.append(driver.rawValue) }
            return
        }
        if let index = names.firstIndex(of: package) {
            if driver == .system { names.remove(at: index); values.remove(at: index) }
            else { values[index] = driver.rawValue }
        } else if driver != .system {
            names.append(package)
            values.append(driver.rawValue)
        }
    }
}
