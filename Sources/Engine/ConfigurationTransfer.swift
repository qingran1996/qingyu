import Foundation

public enum ConfigurationSection: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case defaultsAndSchedule
    case templates
    case groups
    case deviceProfiles
    case keyMaps

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .defaultsAndSchedule: return "全局默认设置与多开调度"
        case .templates: return "自定义配置模板"
        case .groups: return "实例分组与归属策略"
        case .deviceProfiles: return "单实例设备配置"
        case .keyMaps: return "快捷键与触点映射"
        }
    }
}

public enum ImportConflictPolicy: String, CaseIterable, Codable, Sendable {
    case skip = "保留本地（跳过冲突）"
    case overwrite = "覆盖本地冲突项"
}

public struct ConfigurationArchive: Codable, Equatable, Sendable {
    public static let formatIdentifier = "local.island.configuration"
    public static let currentSchemaVersion = 1
    public static let maxArchiveBytes = 4 * 1024 * 1024
    public static let validShortcutKeys = Set(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890").map(String.init))

    public var format: String
    public var schemaVersion: Int
    public var exportedAt: Date
    public var standard: Profile?
    public var schedule: SchedulePolicy?
    public var windowLayout: WindowLayoutMode?
    public var templates: [String: Profile]?
    public var groups: [DeviceGroup]?
    public var groupMap: [String: String]?
    public var profiles: [String: Profile]?
    public var keyMaps: [String: [String: InputAction]]?

    public init(
        format: String = ConfigurationArchive.formatIdentifier,
        schemaVersion: Int = ConfigurationArchive.currentSchemaVersion,
        exportedAt: Date = Date(),
        standard: Profile? = nil,
        schedule: SchedulePolicy? = nil,
        windowLayout: WindowLayoutMode? = nil,
        templates: [String: Profile]? = nil,
        groups: [DeviceGroup]? = nil,
        groupMap: [String: String]? = nil,
        profiles: [String: Profile]? = nil,
        keyMaps: [String: [String: InputAction]]? = nil
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.standard = standard
        self.schedule = schedule
        self.windowLayout = windowLayout
        self.templates = templates
        self.groups = groups
        self.groupMap = groupMap
        self.profiles = profiles
        self.keyMaps = keyMaps
    }

    public var availableSections: Set<ConfigurationSection> {
        var result = Set<ConfigurationSection>()
        if standard != nil || schedule != nil || windowLayout != nil {
            result.insert(.defaultsAndSchedule)
        }
        if let templates, !templates.isEmpty {
            result.insert(.templates)
        }
        if (groups?.isEmpty == false) || (groupMap?.isEmpty == false) {
            result.insert(.groups)
        }
        if let profiles, !profiles.isEmpty {
            result.insert(.deviceProfiles)
        }
        if let keyMaps, keyMaps.contains(where: { !$0.value.isEmpty }) {
            result.insert(.keyMaps)
        }
        return result
    }

    public var contentSummary: String {
        var parts = [String]()
        if standard != nil || schedule != nil || windowLayout != nil {
            parts.append("全局默认与调度")
        }
        if let count = templates?.count, count > 0 {
            parts.append("模板 \(count) 个")
        }
        if let count = groups?.count, count > 0 {
            parts.append("分组 \(count) 个")
        }
        if let count = profiles?.count, count > 0 {
            parts.append("实例配置 \(count) 台")
        }
        if let count = keyMaps?.filter({ !$0.value.isEmpty }).count, count > 0 {
            parts.append("快捷键 \(count) 台")
        }
        return parts.isEmpty ? "空配置包" : parts.joined(separator: " · ")
    }

    public func validate() throws {
        guard format == Self.formatIdentifier else {
            throw Issue("不是有效的青屿配置文件，请检查文件来源。")
        }
        guard schemaVersion == Self.currentSchemaVersion else {
            throw Issue("不支持的配置格式版本（v\(schemaVersion)），当前版本仅支持 v\(Self.currentSchemaVersion)。")
        }
        guard !availableSections.isEmpty else {
            throw Issue("配置文件不包含任何可导入的配置项。")
        }

        if let standard {
            if let err = standard.validation {
                throw Issue("默认设置无效：\(err)")
            }
            if let gb = standard.storageGB, !Profile.sizes.contains(gb) {
                throw Issue("默认设置的存储容量档位（\(gb) GB）无效。")
            }
        }

        if let schedule {
            try Self.validateSchedule(schedule)
        }

        if let templates {
            var seenNames = Set<String>()
            for (name, profile) in templates {
                let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean == name, clean.count <= 32,
                      clean.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw Issue("模板名称「\(name)」无效（限 1–32 个有效字符，首尾不能有空格）。")
                }
                guard seenNames.insert(clean).inserted else {
                    throw Issue("模板名称「\(clean)」重复。")
                }
                if let err = profile.validation {
                    throw Issue("模板「\(clean)」参数无效：\(err)")
                }
                if let gb = profile.storageGB, !Profile.sizes.contains(gb) {
                    throw Issue("模板「\(clean)」存储容量档位（\(gb) GB）无效。")
                }
            }
        }

        var validGroupIDs = Set<String>()
        if let groups {
            var seenGroupNames = Set<String>()
            for group in groups {
                let id = group.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, id == group.id, id.count <= 64,
                      id.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw Issue("分组标识「\(group.id)」格式无效。")
                }
                guard validGroupIDs.insert(id).inserted else {
                    throw Issue("配置文件中存在重复的分组标识「\(id)」。")
                }
                guard let clean = DeviceGroup.cleanName(group.name), clean == group.name else {
                    throw Issue("分组名称「\(group.name)」无效（不能为空且不超过 24 个字符）。")
                }
                guard seenGroupNames.insert(clean.lowercased()).inserted else {
                    throw Issue("配置文件中存在同名分组「\(clean)」。")
                }
                if let stagger = group.staggerSeconds, !SchedulePolicy.staggerRange.contains(stagger) {
                    throw Issue("分组「\(clean)」的错峰启动间隔（\(stagger) 秒）超出有效范围（0–60 秒）。")
                }
            }
        }

        if let groupMap {
            for (deviceName, groupID) in groupMap {
                guard Android.valid(deviceName) else {
                    throw Issue("分组归属包含无效的实例名称「\(deviceName)」。")
                }
                guard validGroupIDs.contains(groupID) else {
                    throw Issue("实例「\(deviceName)」引用了配置文件中不存在的分组标识。")
                }
            }
        }

        if let profiles {
            for (deviceName, profile) in profiles {
                guard Android.valid(deviceName) else {
                    throw Issue("实例配置包含无效的设备名称「\(deviceName)」。")
                }
                if let err = profile.validation {
                    throw Issue("实例「\(deviceName)」配置参数无效：\(err)")
                }
                if let gb = profile.storageGB, !(1...1024).contains(gb) {
                    throw Issue("实例「\(deviceName)」存储容量（\(gb) GB）超出有效范围。")
                }
            }
        }

        if let keyMaps {
            for (deviceName, bindings) in keyMaps {
                guard Android.valid(deviceName) else {
                    throw Issue("快捷键配置包含无效的设备名称「\(deviceName)」。")
                }
                for (key, action) in bindings {
                    guard Self.validShortcutKeys.contains(key) else {
                        throw Issue("实例「\(deviceName)」包含不支持的快捷键「\(key)」（仅支持 A–Z 与 0–9）。")
                    }
                    try Self.validateAction(action, deviceName: deviceName, key: key)
                }
            }
        }
    }

    private static func validateSchedule(_ policy: SchedulePolicy) throws {
        guard SchedulePolicy.staggerRange.contains(policy.staggerSeconds) else {
            throw Issue("调度错峰间隔（\(policy.staggerSeconds) 秒）超出有效范围（0–60 秒）。")
        }
        guard SchedulePolicy.loadLimitRange.contains(policy.cpuLimit),
              SchedulePolicy.loadLimitRange.contains(policy.gpuLimit) else {
            throw Issue("CPU 或 GPU 负载保护阈值超出有效范围（60%–95%）。")
        }
        guard SchedulePolicy.swapLimitRange.contains(policy.swapLimitMiB) else {
            throw Issue("交换空间告警阈值（\(policy.swapLimitMiB) MiB）超出有效范围（128–2048 MiB）。")
        }
    }

    private static func validatePoint(_ point: TouchPoint) -> Bool {
        point.x.isFinite && point.y.isFinite && (0...1).contains(point.x) && (0...1).contains(point.y)
    }

    private static func validateAction(_ action: InputAction, deviceName: String, key: String) throws {
        let valid: Bool
        switch action {
        case .key:
            valid = true
        case .tap(let point):
            valid = validatePoint(point)
        case let .swipe(from, to, duration):
            valid = validatePoint(from) && validatePoint(to) && (60...1500).contains(duration)
        case let .wheel(point, _, amount):
            valid = validatePoint(point) && (-6...6).contains(amount) && amount != 0
        }
        if !valid {
            throw Issue("实例「\(deviceName)」快捷键「⌥+\(key)」的触控坐标或参数无效。")
        }
    }

    public func encodedData() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    private struct ProbeHeader: Decodable {
        var format: String?
        var schemaVersion: Int?
    }

    public static func decode(from data: Data) throws -> ConfigurationArchive {
        guard !data.isEmpty else {
            throw Issue("配置文件为空。")
        }
        guard data.count <= Self.maxArchiveBytes else {
            throw Issue("配置文件体积超过 4 MiB 上限，已拒绝读取。")
        }
        if let probe = try? JSONDecoder().decode(ProbeHeader.self, from: data) {
            if let format = probe.format, format != Self.formatIdentifier {
                throw Issue("不是有效的青屿配置文件，请检查文件来源。")
            }
            if let version = probe.schemaVersion, version != Self.currentSchemaVersion {
                throw Issue("不支持的配置格式版本（v\(version)），当前版本仅支持 v\(Self.currentSchemaVersion)。")
            }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive: ConfigurationArchive
        do {
            archive = try decoder.decode(ConfigurationArchive.self, from: data)
        } catch let issue as Issue {
            throw issue
        } catch {
            throw Issue("配置文件 JSON 格式损坏或字段类型不匹配，已拦截导入。")
        }
        try archive.validate()
        return archive
    }

    public static func read(from url: URL) throws -> ConfigurationArchive {
        let fm = FileManager.default
        guard url.isFileURL,
              let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              fm.isReadableFile(atPath: url.path) else {
            throw Issue("仅支持读取本机普通配置文件（不支持目录或符号链接）。")
        }
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > Self.maxArchiveBytes {
            throw Issue("配置文件体积超过 4 MiB 上限，已拒绝读取。")
        }
        let data = try Data(contentsOf: url)
        return try decode(from: data)
    }

    public func write(to url: URL) throws {
        guard url.isFileURL else {
            throw Issue("请选择有效的本机保存路径。")
        }
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        guard let parentAttrs = try? fm.attributesOfItem(atPath: parent.path),
              parentAttrs[.type] as? FileAttributeType == .typeDirectory else {
            throw Issue("保存目录不存在或包含符号链接，已取消导出。")
        }
        if fm.fileExists(atPath: url.path) {
            guard let existingAttrs = try? fm.attributesOfItem(atPath: url.path),
                  existingAttrs[.type] as? FileAttributeType == .typeRegular else {
                throw Issue("目标路径不是普通文件（可能为目录或符号链接），已取消覆盖。")
            }
        }
        let payload = try encodedData()
        _ = try Self.decode(from: payload)
        let staging = parent.appendingPathComponent(".island-export-" + UUID().uuidString + ".tmp")
        defer { try? fm.removeItem(at: staging) }
        try payload.write(to: staging, options: .withoutOverwriting)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: url)
        }
    }
}

public enum ConfigurationEntryAction: String, Equatable, Sendable {
    case add = "新增"
    case overwrite = "覆盖"
    case skipConflict = "跳过冲突"
    case unchanged = "无变化"
}

public struct ConfigurationPreviewEntry: Equatable, Sendable, Identifiable {
    public let id: String
    public let section: ConfigurationSection
    public let title: String
    public let localDetail: String?
    public let incomingDetail: String
    public let isConflict: Bool
    public let action: ConfigurationEntryAction
    public let requiresRestart: Bool
}

public struct ConfigurationImportOptions: Equatable, Sendable {
    public var sections: Set<ConfigurationSection>
    public var conflictPolicy: ImportConflictPolicy
    public var knownDevices: Set<String>?
    public var currentDeviceProfiles: [String: Profile]
    public var readyDevices: Set<String>

    public init(
        sections: Set<ConfigurationSection> = Set(ConfigurationSection.allCases),
        conflictPolicy: ImportConflictPolicy = .skip,
        knownDevices: Set<String>? = nil,
        currentDeviceProfiles: [String: Profile] = [:],
        readyDevices: Set<String> = []
    ) {
        self.sections = sections
        self.conflictPolicy = conflictPolicy
        self.knownDevices = knownDevices
        self.currentDeviceProfiles = currentDeviceProfiles
        self.readyDevices = readyDevices
    }
}

public struct ConfigurationImportPlan: Equatable, Sendable {
    public let entries: [ConfigurationPreviewEntry]
    public let skippedMissingDevices: [String]
    public let restartRequiredDevices: [String]
    public let pendingBootDevices: [String]
    public let validationIssue: String?

    public var conflicts: [ConfigurationPreviewEntry] { entries.filter(\.isConflict) }
    public var additions: [ConfigurationPreviewEntry] { entries.filter { $0.action == .add } }
    public var overwrites: [ConfigurationPreviewEntry] { entries.filter { $0.action == .overwrite } }
    public var appliedEntries: [ConfigurationPreviewEntry] {
        entries.filter { $0.action == .add || $0.action == .overwrite }
    }
    public var unchangedCount: Int { entries.filter { $0.action == .unchanged }.count }
    public var appliedCount: Int { appliedEntries.count }
    public var canApply: Bool { validationIssue == nil && appliedCount > 0 }
}

extension Library {
    public func exportConfiguration(
        sections: Set<ConfigurationSection> = Set(ConfigurationSection.allCases),
        resolvedProfiles: [String: Profile]? = nil,
        exportedAt: Date = Date()
    ) throws -> ConfigurationArchive {
        guard !sections.isEmpty else {
            throw Issue("请至少勾选一类要导出的配置项。")
        }
        var archive = ConfigurationArchive(exportedAt: exportedAt)
        if sections.contains(.defaultsAndSchedule) {
            var cleanStandard = standard
            if !Profile.sizes.contains(cleanStandard.capacity) {
                cleanStandard.capacity = 32
            }
            archive.standard = cleanStandard
            archive.schedule = schedule.clamped
            archive.windowLayout = windowLayout
        }
        if sections.contains(.templates), !templates.isEmpty {
            archive.templates = templates
        }
        if sections.contains(.groups), !groups.isEmpty {
            archive.groups = groups
            let validIDs = Set(groups.map(\.id))
            let cleanMap = groupMap.filter { Android.valid($0.key) && validIDs.contains($0.value) }
            if !cleanMap.isEmpty {
                archive.groupMap = cleanMap
            }
        }
        if sections.contains(.deviceProfiles) {
            var mergedProfiles = profiles
            if let resolvedProfiles {
                for (name, profile) in resolvedProfiles where mergedProfiles[name] == nil {
                    if Android.valid(name), profile.validation == nil {
                        mergedProfiles[name] = profile
                    }
                }
            }
            let validProfiles = mergedProfiles.filter { Android.valid($0.key) && $0.value.validation == nil }
            if !validProfiles.isEmpty {
                archive.profiles = validProfiles
            }
        }
        if sections.contains(.keyMaps) {
            let nonEmptyMaps = keyMaps.filter { Android.valid($0.key) && !$0.value.isEmpty }
            if !nonEmptyMaps.isEmpty {
                archive.keyMaps = nonEmptyMaps
            }
        }
        guard !archive.availableSections.isEmpty else {
            throw Issue("所选模块当前没有可导出的配置内容。")
        }
        try archive.validate()
        return archive
    }

    public func previewImport(
        _ archive: ConfigurationArchive,
        options: ConfigurationImportOptions = ConfigurationImportOptions()
    ) -> ConfigurationImportPlan {
        do {
            try archive.validate()
        } catch {
            return ConfigurationImportPlan(
                entries: [],
                skippedMissingDevices: [],
                restartRequiredDevices: [],
                pendingBootDevices: [],
                validationIssue: error.localizedDescription
            )
        }
        var copy = self
        return copy.buildAndApply(archive, options: options, mutate: false)
    }

    @discardableResult
    public mutating func importConfiguration(
        _ archive: ConfigurationArchive,
        options: ConfigurationImportOptions = ConfigurationImportOptions(),
        commitCheck: ((Library) throws -> Void)? = nil
    ) throws -> ConfigurationImportPlan {
        try archive.validate()
        guard !options.sections.isEmpty else {
            throw Issue("请至少选择一个要导入的配置模块。")
        }
        var candidate = self
        let plan = candidate.buildAndApply(archive, options: options, mutate: true)
        if let issue = plan.validationIssue {
            throw Issue(issue)
        }
        if let commitCheck {
            try commitCheck(candidate)
        }
        self = candidate
        return plan
    }

    private mutating func buildAndApply(
        _ archive: ConfigurationArchive,
        options: ConfigurationImportOptions,
        mutate: Bool
    ) -> ConfigurationImportPlan {
        var entries = [ConfigurationPreviewEntry]()
        var missingDevices = Set<String>()
        var restartDevices = [String]()
        var pendingBoot = [String]()
        let overwrite = options.conflictPolicy == .overwrite

        func allowsDevice(_ name: String) -> Bool {
            guard let known = options.knownDevices else { return true }
            if known.contains(name) { return true }
            missingDevices.insert(name)
            return false
        }

        // 1. Global defaults, schedule, and window layout
        if options.sections.contains(.defaultsAndSchedule) {
            if let incomingStandard = archive.standard {
                if standard == incomingStandard {
                    entries.append(ConfigurationPreviewEntry(
                        id: "global.standard",
                        section: .defaultsAndSchedule,
                        title: "新建设备默认配置",
                        localDetail: standard.summary,
                        incomingDetail: incomingStandard.summary,
                        isConflict: false,
                        action: .unchanged,
                        requiresRestart: false
                    ))
                } else {
                    let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                    entries.append(ConfigurationPreviewEntry(
                        id: "global.standard",
                        section: .defaultsAndSchedule,
                        title: "新建设备默认配置",
                        localDetail: standard.summary,
                        incomingDetail: incomingStandard.summary,
                        isConflict: true,
                        action: act,
                        requiresRestart: false
                    ))
                    if mutate && overwrite {
                        standard = incomingStandard
                    }
                }
            }
            if let incomingSchedule = archive.schedule?.clamped {
                if schedule == incomingSchedule {
                    entries.append(ConfigurationPreviewEntry(
                        id: "global.schedule",
                        section: .defaultsAndSchedule,
                        title: "智能多开调度策略",
                        localDetail: schedule.summary,
                        incomingDetail: incomingSchedule.summary,
                        isConflict: false,
                        action: .unchanged,
                        requiresRestart: false
                    ))
                } else {
                    let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                    entries.append(ConfigurationPreviewEntry(
                        id: "global.schedule",
                        section: .defaultsAndSchedule,
                        title: "智能多开调度策略",
                        localDetail: schedule.summary,
                        incomingDetail: incomingSchedule.summary,
                        isConflict: true,
                        action: act,
                        requiresRestart: false
                    ))
                    if mutate && overwrite {
                        schedule = incomingSchedule
                    }
                }
            }
            if let incomingLayout = archive.windowLayout {
                if windowLayout == incomingLayout {
                    entries.append(ConfigurationPreviewEntry(
                        id: "global.windowLayout",
                        section: .defaultsAndSchedule,
                        title: "默认多窗口排列模式",
                        localDetail: windowLayout.rawValue,
                        incomingDetail: incomingLayout.rawValue,
                        isConflict: false,
                        action: .unchanged,
                        requiresRestart: false
                    ))
                } else {
                    let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                    entries.append(ConfigurationPreviewEntry(
                        id: "global.windowLayout",
                        section: .defaultsAndSchedule,
                        title: "默认多窗口排列模式",
                        localDetail: windowLayout.rawValue,
                        incomingDetail: incomingLayout.rawValue,
                        isConflict: true,
                        action: act,
                        requiresRestart: false
                    ))
                    if mutate && overwrite {
                        windowLayout = incomingLayout
                    }
                }
            }
        }

        // 2. Custom templates
        if options.sections.contains(.templates), let incomingTemplates = archive.templates {
            for name in incomingTemplates.keys.sorted() {
                guard let tpl = incomingTemplates[name] else { continue }
                if let existing = templates[name] {
                    if existing == tpl {
                        entries.append(ConfigurationPreviewEntry(
                            id: "template.\(name)",
                            section: .templates,
                            title: "模板「\(name)」",
                            localDetail: existing.summary,
                            incomingDetail: tpl.summary,
                            isConflict: false,
                            action: .unchanged,
                            requiresRestart: false
                        ))
                    } else {
                        let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                        entries.append(ConfigurationPreviewEntry(
                            id: "template.\(name)",
                            section: .templates,
                            title: "模板「\(name)」",
                            localDetail: existing.summary,
                            incomingDetail: tpl.summary,
                            isConflict: true,
                            action: act,
                            requiresRestart: false
                        ))
                        if mutate && overwrite {
                            templates[name] = tpl
                        }
                    }
                } else {
                    entries.append(ConfigurationPreviewEntry(
                        id: "template.\(name)",
                        section: .templates,
                        title: "模板「\(name)」",
                        localDetail: nil,
                        incomingDetail: tpl.summary,
                        isConflict: false,
                        action: .add,
                        requiresRestart: false
                    ))
                    if mutate {
                        templates[name] = tpl
                    }
                }
            }
        }

        // 3. Device groups and device-to-group assignments
        if options.sections.contains(.groups) {
            var resolvedGroupIDs = [String: String]()
            var usedIDs = Set(groups.map(\.id))

            if let incomingGroups = archive.groups {
                for group in incomingGroups {
                    if let idx = groups.firstIndex(where: { $0.name.caseInsensitiveCompare(group.name) == .orderedSame }) {
                        let existing = groups[idx]
                        resolvedGroupIDs[group.id] = existing.id
                        let samePolicy = existing.mode == group.mode
                            && existing.mute == group.mute
                            && existing.staggerSeconds == group.staggerSeconds
                            && existing.layout == group.layout
                        if samePolicy {
                            entries.append(ConfigurationPreviewEntry(
                                id: "group.\(existing.name.lowercased())",
                                section: .groups,
                                title: "分组「\(existing.name)」",
                                localDetail: existing.policySummary,
                                incomingDetail: group.policySummary,
                                isConflict: false,
                                action: .unchanged,
                                requiresRestart: false
                            ))
                        } else {
                            let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                            entries.append(ConfigurationPreviewEntry(
                                id: "group.\(existing.name.lowercased())",
                                section: .groups,
                                title: "分组「\(existing.name)」",
                                localDetail: existing.policySummary,
                                incomingDetail: group.policySummary,
                                isConflict: true,
                                action: act,
                                requiresRestart: false
                            ))
                            if mutate && overwrite {
                                var updated = group
                                updated.id = existing.id
                                groups[idx] = updated
                            }
                        }
                    } else {
                        var assignedID = group.id
                        if usedIDs.contains(assignedID) {
                            assignedID = UUID().uuidString
                        }
                        usedIDs.insert(assignedID)
                        resolvedGroupIDs[group.id] = assignedID
                        entries.append(ConfigurationPreviewEntry(
                            id: "group.\(group.name.lowercased())",
                            section: .groups,
                            title: "分组「\(group.name)」",
                            localDetail: nil,
                            incomingDetail: group.policySummary,
                            isConflict: false,
                            action: .add,
                            requiresRestart: false
                        ))
                        if mutate {
                            var created = group
                            created.id = assignedID
                            groups.append(created)
                        }
                    }
                }
            }

            if let incomingMap = archive.groupMap {
                let incomingNamesByID = Dictionary(uniqueKeysWithValues: (archive.groups ?? []).map { ($0.id, $0.name) })
                for deviceName in incomingMap.keys.sorted() {
                    guard let archiveGroupID = incomingMap[deviceName],
                          allowsDevice(deviceName),
                          let targetGroupID = resolvedGroupIDs[archiveGroupID] else { continue }
                    let incomingGroupName = incomingNamesByID[archiveGroupID] ?? targetGroupID
                    if let currentGroupID = groupMap[deviceName],
                       let currentGroup = groups.first(where: { $0.id == currentGroupID }) {
                        if currentGroupID == targetGroupID {
                            entries.append(ConfigurationPreviewEntry(
                                id: "groupMap.\(deviceName)",
                                section: .groups,
                                title: "实例「\(deviceName)」所属分组",
                                localDetail: currentGroup.name,
                                incomingDetail: incomingGroupName,
                                isConflict: false,
                                action: .unchanged,
                                requiresRestart: false
                            ))
                        } else {
                            let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                            entries.append(ConfigurationPreviewEntry(
                                id: "groupMap.\(deviceName)",
                                section: .groups,
                                title: "实例「\(deviceName)」所属分组",
                                localDetail: currentGroup.name,
                                incomingDetail: incomingGroupName,
                                isConflict: true,
                                action: act,
                                requiresRestart: false
                            ))
                            if mutate && overwrite {
                                groupMap[deviceName] = targetGroupID
                            }
                        }
                    } else {
                        entries.append(ConfigurationPreviewEntry(
                            id: "groupMap.\(deviceName)",
                            section: .groups,
                            title: "实例「\(deviceName)」所属分组",
                            localDetail: nil,
                            incomingDetail: incomingGroupName,
                            isConflict: false,
                            action: .add,
                            requiresRestart: false
                        ))
                        if mutate {
                            groupMap[deviceName] = targetGroupID
                        }
                    }
                }
            }
        }

        // 4. Per-device profiles
        if options.sections.contains(.deviceProfiles), let incomingProfiles = archive.profiles {
            for deviceName in incomingProfiles.keys.sorted() {
                guard let rawIncoming = incomingProfiles[deviceName],
                      allowsDevice(deviceName) else { continue }
                let liveBaseline = options.currentDeviceProfiles[deviceName]
                var incoming = rawIncoming
                if let existingStorage = liveBaseline?.storageGB ?? profiles[deviceName]?.storageGB {
                    incoming.storageGB = existingStorage
                }
                if let err = incoming.validation {
                    return ConfigurationImportPlan(
                        entries: entries,
                        skippedMissingDevices: missingDevices.sorted(),
                        restartRequiredDevices: restartDevices,
                        pendingBootDevices: pendingBoot,
                        validationIssue: "实例「\(deviceName)」合并后配置无效：\(err)"
                    )
                }

                let comparisonBase = profiles[deviceName] ?? liveBaseline
                let bootDiffers: Bool = {
                    guard let base = comparisonBase else { return true }
                    return ProfileField.allCases.contains { $0.requiresBoot && $0.differs(between: base, and: incoming) }
                }()
                let isReady = options.readyDevices.contains(deviceName)

                if let existingSaved = profiles[deviceName] {
                    var normalizedSaved = existingSaved
                    normalizedSaved.storageGB = incoming.storageGB
                    if normalizedSaved == incoming {
                        entries.append(ConfigurationPreviewEntry(
                            id: "profile.\(deviceName)",
                            section: .deviceProfiles,
                            title: "实例「\(deviceName)」设备配置",
                            localDetail: normalizedSaved.summary,
                            incomingDetail: incoming.summary,
                            isConflict: false,
                            action: .unchanged,
                            requiresRestart: false
                        ))
                    } else {
                        let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                        let needsRestart = act == .overwrite && bootDiffers && isReady
                        entries.append(ConfigurationPreviewEntry(
                            id: "profile.\(deviceName)",
                            section: .deviceProfiles,
                            title: "实例「\(deviceName)」设备配置",
                            localDetail: normalizedSaved.summary,
                            incomingDetail: incoming.summary,
                            isConflict: true,
                            action: act,
                            requiresRestart: needsRestart
                        ))
                        if act == .overwrite {
                            if bootDiffers {
                                pendingBoot.append(deviceName)
                                if isReady { restartDevices.append(deviceName) }
                            }
                            if mutate {
                                profiles[deviceName] = incoming
                                if bootDiffers { pending.insert(deviceName) }
                            }
                        }
                    }
                } else if let liveBaseline, liveBaseline == incoming {
                    entries.append(ConfigurationPreviewEntry(
                        id: "profile.\(deviceName)",
                        section: .deviceProfiles,
                        title: "实例「\(deviceName)」设备配置",
                        localDetail: liveBaseline.summary,
                        incomingDetail: incoming.summary,
                        isConflict: false,
                        action: .unchanged,
                        requiresRestart: false
                    ))
                } else {
                    let needsRestart = bootDiffers && isReady
                    entries.append(ConfigurationPreviewEntry(
                        id: "profile.\(deviceName)",
                        section: .deviceProfiles,
                        title: "实例「\(deviceName)」设备配置",
                        localDetail: liveBaseline?.summary,
                        incomingDetail: incoming.summary,
                        isConflict: false,
                        action: .add,
                        requiresRestart: needsRestart
                    ))
                    if bootDiffers {
                        pendingBoot.append(deviceName)
                        if isReady { restartDevices.append(deviceName) }
                    }
                    if mutate {
                        profiles[deviceName] = incoming
                        if bootDiffers { pending.insert(deviceName) }
                    }
                }
            }
        }

        // 5. Key maps
        if options.sections.contains(.keyMaps), let incomingKeyMaps = archive.keyMaps {
            for deviceName in incomingKeyMaps.keys.sorted() {
                guard let bindings = incomingKeyMaps[deviceName], !bindings.isEmpty,
                      allowsDevice(deviceName) else { continue }
                let existing = keyMaps[deviceName] ?? [:]
                if existing == bindings {
                    entries.append(ConfigurationPreviewEntry(
                        id: "keyMap.\(deviceName)",
                        section: .keyMaps,
                        title: "实例「\(deviceName)」快捷键映射",
                        localDetail: "\(existing.count) 项绑定",
                        incomingDetail: "\(bindings.count) 项绑定",
                        isConflict: false,
                        action: .unchanged,
                        requiresRestart: false
                    ))
                } else if existing.isEmpty {
                    entries.append(ConfigurationPreviewEntry(
                        id: "keyMap.\(deviceName)",
                        section: .keyMaps,
                        title: "实例「\(deviceName)」快捷键映射",
                        localDetail: nil,
                        incomingDetail: "\(bindings.count) 项绑定",
                        isConflict: false,
                        action: .add,
                        requiresRestart: false
                    ))
                    if mutate {
                        keyMaps[deviceName] = bindings
                    }
                } else {
                    let act: ConfigurationEntryAction = overwrite ? .overwrite : .skipConflict
                    entries.append(ConfigurationPreviewEntry(
                        id: "keyMap.\(deviceName)",
                        section: .keyMaps,
                        title: "实例「\(deviceName)」快捷键映射",
                        localDetail: "\(existing.count) 项绑定",
                        incomingDetail: "\(bindings.count) 项绑定",
                        isConflict: true,
                        action: act,
                        requiresRestart: false
                    ))
                    if mutate && overwrite {
                        keyMaps[deviceName] = bindings
                    }
                }
            }
        }

        return ConfigurationImportPlan(
            entries: entries,
            skippedMissingDevices: missingDevices.sorted(),
            restartRequiredDevices: restartDevices,
            pendingBootDevices: pendingBoot,
            validationIssue: nil
        )
    }
}
