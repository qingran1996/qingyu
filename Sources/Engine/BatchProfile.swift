import Foundation

public enum ProfileFieldGroup: String, CaseIterable, Sendable {
    case performance = "性能"
    case display = "显示"
    case graphics = "图形渲染"
    case background = "后台策略"
    case clipboard = "剪贴板"

    public var fields: [ProfileField] {
        ProfileField.allCases.filter { $0.group == self }
    }
}

public enum ProfileField: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case cores
    case memory
    case slim
    case orientation
    case refresh
    case resolution
    case dpi
    case renderer
    case vulkan
    case backgroundFPS
    case muteInBackground
    case clipboard

    public var id: String { rawValue }

    public var group: ProfileFieldGroup {
        switch self {
        case .cores, .memory, .slim: return .performance
        case .orientation, .refresh, .resolution, .dpi: return .display
        case .renderer, .vulkan: return .graphics
        case .backgroundFPS, .muteInBackground: return .background
        case .clipboard: return .clipboard
        }
    }

    public var label: String {
        switch self {
        case .cores: return "CPU 核心数"
        case .memory: return "运行内存"
        case .slim: return "轻量游戏优化"
        case .orientation: return "屏幕方向"
        case .refresh: return "屏幕刷新率"
        case .resolution: return "分辨率"
        case .dpi: return "屏幕密度"
        case .renderer: return "渲染引擎"
        case .vulkan: return "Vulkan"
        case .backgroundFPS: return "后台目标帧率"
        case .muteInBackground: return "后台自动静音"
        case .clipboard: return "双向剪贴板"
        }
    }

    public var requiresBoot: Bool {
        switch self {
        case .backgroundFPS, .muteInBackground:
            return false
        case .cores, .memory, .slim, .orientation, .refresh, .resolution, .dpi, .renderer, .vulkan, .clipboard:
            return true
        }
    }

    public func displayValue(in profile: Profile) -> String {
        switch self {
        case .cores:
            return "\(profile.cores) 核"
        case .memory:
            return "\(profile.memory) MB"
        case .slim:
            return profile.slim ? "开启" : "关闭"
        case .orientation:
            return profile.orientation.rawValue
        case .refresh:
            return "\(profile.refresh) Hz"
        case .resolution:
            return "\(profile.longEdge) × \(profile.shortEdge)"
        case .dpi:
            return "\(profile.dpi) DPI"
        case .renderer:
            return profile.renderer.label
        case .vulkan:
            return profile.vulkan ? "开启" : "关闭"
        case .backgroundFPS:
            if profile.dynamicFPS == true { return "动态节能" }
            let fps = profile.backgroundFPS ?? 0
            return fps > 0 ? "\(fps) FPS" : "不限制"
        case .muteInBackground:
            return profile.muteInBackground == true ? "开启" : "关闭"
        case .clipboard:
            return profile.clipboardEnabled == true ? "开启" : "关闭"
        }
    }

    public func differs(between lhs: Profile, and rhs: Profile) -> Bool {
        switch self {
        case .cores:
            return lhs.cores != rhs.cores
        case .memory:
            return lhs.memory != rhs.memory
        case .slim:
            return lhs.slim != rhs.slim
        case .orientation:
            return lhs.orientation != rhs.orientation
        case .refresh:
            return lhs.refresh != rhs.refresh
        case .resolution:
            return lhs.longEdge != rhs.longEdge || lhs.shortEdge != rhs.shortEdge
        case .dpi:
            return lhs.dpi != rhs.dpi
        case .renderer:
            return lhs.renderer != rhs.renderer
        case .vulkan:
            return lhs.vulkan != rhs.vulkan
        case .backgroundFPS:
            let lhsMode = lhs.dynamicFPS == true ? -1 : max(0, lhs.backgroundFPS ?? 0)
            let rhsMode = rhs.dynamicFPS == true ? -1 : max(0, rhs.backgroundFPS ?? 0)
            return lhsMode != rhsMode
        case .muteInBackground:
            return (lhs.muteInBackground == true) != (rhs.muteInBackground == true)
        case .clipboard:
            return (lhs.clipboardEnabled == true) != (rhs.clipboardEnabled == true)
        }
    }

    public func copy(from source: Profile, into target: inout Profile) {
        switch self {
        case .cores:
            target.cores = source.cores
        case .memory:
            target.memory = source.memory
        case .slim:
            target.slim = source.slim
        case .orientation:
            target.orientation = source.orientation
        case .refresh:
            target.refresh = source.refresh
        case .resolution:
            target.longEdge = source.longEdge
            target.shortEdge = source.shortEdge
        case .dpi:
            target.dpi = source.dpi
        case .renderer:
            target.renderer = source.renderer
        case .vulkan:
            target.vulkan = source.vulkan
        case .backgroundFPS:
            let dynamic = source.dynamicFPS == true
            target.dynamicFPS = dynamic
            target.backgroundFPS = dynamic ? 0 : max(0, source.backgroundFPS ?? 0)
        case .muteInBackground:
            target.muteInBackground = source.muteInBackground == true
        case .clipboard:
            target.clipboardEnabled = source.clipboardEnabled == true
        }
    }
}

extension Profile {
    public func merging(_ source: Profile, fields: Set<ProfileField>) -> Profile {
        var result = self
        for field in ProfileField.allCases where fields.contains(field) {
            field.copy(from: source, into: &result)
        }
        result.storageGB = self.storageGB
        return result
    }

    public func validation(for fields: Set<ProfileField>) -> String? {
        if fields.contains(.refresh), ![30, 60].contains(refresh) {
            return "请选择 30 或 60 Hz。"
        }
        if fields.contains(.renderer), fields.contains(.vulkan), !vulkan, renderer == .host {
            return "此 Mac 的硬件加速依赖 Vulkan。请启用 Vulkan 或切换为软件渲染。"
        }
        if fields.contains(.cores), !(1...8).contains(cores) {
            return "CPU 请选择 1 至 8 核。"
        }
        if fields.contains(.memory), !(1536...8192).contains(memory) {
            return "内存应为 1536 至 8192 MB。"
        }
        if fields.contains(.resolution) {
            if !(480...4096).contains(longEdge) || !(320...2160).contains(shortEdge) || longEdge < shortEdge
                || longEdge % 2 != 0 || shortEdge % 2 != 0 {
                return "长边为 480–4096，短边为 320–2160。请填写偶数，长边不能小于短边。"
            }
        }
        if fields.contains(.dpi) {
            if !(120...640).contains(dpi) {
                return "DPI 应在 120–640 之间，并确保短边至少为 320 dp。请降低 DPI 或增加短边。"
            }
            if fields.contains(.resolution), shortEdge * 160 < dpi * 320 {
                return "DPI 应在 120–640 之间，并确保短边至少为 320 dp。请降低 DPI 或增加短边。"
            }
        }
        return nil
    }
}

public enum BatchDeviceRunState: String, Equatable, Sendable {
    case offline = "已关机"
    case starting = "启动中"
    case ready = "已就绪"
}

public enum BatchEffectRequirement: Equatable, Sendable {
    case unchanged
    case immediate
    case nextBoot
    case restartAfterBoot
    case restartRequired

    public var label: String {
        switch self {
        case .unchanged: return "无变化"
        case .immediate: return "即时生效"
        case .nextBoot: return "下次启动生效"
        case .restartAfterBoot: return "下次重启生效"
        case .restartRequired: return "需重启生效"
        }
    }
}

public struct BatchProfileTarget: Equatable, Sendable {
    public let name: String
    public let current: Profile
    public let state: BatchDeviceRunState
    public let alreadyPending: Bool

    public init(name: String, current: Profile, state: BatchDeviceRunState = .offline, alreadyPending: Bool = false) {
        self.name = name
        self.current = current
        self.state = state
        self.alreadyPending = alreadyPending
    }
}

public struct BatchFieldChange: Equatable, Sendable, Identifiable {
    public let field: ProfileField
    public let oldValue: String
    public let newValue: String

    public var id: String { field.rawValue }
    public var requiresBoot: Bool { field.requiresBoot }
}

public struct BatchDevicePreview: Equatable, Sendable, Identifiable {
    public let name: String
    public let state: BatchDeviceRunState
    public let alreadyPending: Bool
    public let original: Profile
    public let merged: Profile
    public let changes: [BatchFieldChange]
    public let preservedCount: Int
    public let effect: BatchEffectRequirement
    public let validationError: String?

    public var id: String { name }
    public var hasChanges: Bool { !changes.isEmpty }
    public var hasBootChanges: Bool { changes.contains(where: \.requiresBoot) }
    public var needsRestart: Bool { effect == .restartRequired }

    public var statusText: String {
        if validationError != nil { return "参数冲突" }
        if effect == .unchanged && alreadyPending { return "无新增变化（保留待生效）" }
        return effect.label
    }
}

public struct BatchProfilePlan: Equatable, Sendable {
    public let fields: Set<ProfileField>
    public let draftIssue: String?
    public let devices: [BatchDevicePreview]

    public init(draft: Profile, fields: Set<ProfileField>, targets: [BatchProfileTarget]) {
        self.fields = fields
        self.draftIssue = draft.validation(for: fields)
        let orderedFields = ProfileField.allCases.filter { fields.contains($0) }
        let preserved = ProfileField.allCases.count - orderedFields.count
        var seen = Set<String>()
        var previews = [BatchDevicePreview]()
        for target in targets where seen.insert(target.name).inserted {
            let merged = target.current.merging(draft, fields: fields)
            let changes: [BatchFieldChange] = orderedFields.compactMap { field in
                guard field.differs(between: target.current, and: merged) else { return nil }
                return BatchFieldChange(
                    field: field,
                    oldValue: field.displayValue(in: target.current),
                    newValue: field.displayValue(in: merged)
                )
            }
            let bootChanged = changes.contains(where: \.requiresBoot)
            let effect: BatchEffectRequirement
            if changes.isEmpty {
                effect = .unchanged
            } else if !bootChanged {
                effect = .immediate
            } else {
                switch target.state {
                case .offline: effect = .nextBoot
                case .starting: effect = .restartAfterBoot
                case .ready: effect = .restartRequired
                }
            }
            let deviceIssue = fields.isEmpty ? nil : merged.validation
            previews.append(BatchDevicePreview(
                name: target.name,
                state: target.state,
                alreadyPending: target.alreadyPending,
                original: target.current,
                merged: merged,
                changes: changes,
                preservedCount: preserved,
                effect: effect,
                validationError: deviceIssue
            ))
        }
        self.devices = previews
    }

    public var changedDevices: [BatchDevicePreview] { devices.filter(\.hasChanges) }
    public var changedCount: Int { changedDevices.count }
    public var unchangedCount: Int { devices.count - changedCount }
    public var restartRequiredNames: [String] { devices.filter(\.needsRestart).map(\.name) }
    public var pendingBootNames: [String] { devices.filter(\.hasBootChanges).map(\.name) }
    public var immediateOnlyNames: [String] { devices.filter { $0.effect == .immediate }.map(\.name) }
    public var nextBootCount: Int {
        devices.filter { $0.effect == .nextBoot || $0.effect == .restartAfterBoot }.count
    }

    public var validationIssue: String? {
        if let draftIssue { return draftIssue }
        if let failed = devices.first(where: { $0.validationError != nil }),
           let reason = failed.validationError {
            return "\(failed.name)：\(reason)"
        }
        return nil
    }

    public var canApply: Bool {
        !fields.isEmpty && validationIssue == nil && changedCount > 0
    }
}

extension Library {
    public func previewBatch(_ draft: Profile, fields: Set<ProfileField>,
                             targets: [BatchProfileTarget]) -> BatchProfilePlan {
        BatchProfilePlan(draft: draft, fields: fields, targets: targets)
    }

    @discardableResult
    public mutating func applyBatch(_ draft: Profile, fields: Set<ProfileField>,
                                    to targets: [BatchProfileTarget]) throws -> BatchProfilePlan {
        guard !fields.isEmpty else {
            throw Issue("请至少勾选一个要覆盖的配置字段。")
        }
        guard !targets.isEmpty else {
            throw Issue("请先选择要配置的设备。")
        }
        let plan = BatchProfilePlan(draft: draft, fields: fields, targets: targets)
        if let issue = plan.validationIssue {
            throw Issue(issue)
        }
        for item in plan.devices where item.hasChanges {
            profiles[item.name] = item.merged
            if item.hasBootChanges {
                pending.insert(item.name)
            }
        }
        return plan
    }

    @discardableResult
    public mutating func applyBatch(_ draft: Profile, fields: Set<ProfileField>,
                                    to names: [String]) throws -> BatchProfilePlan {
        let targets = names.map { name in
            BatchProfileTarget(
                name: name,
                current: profiles[name] ?? standard,
                state: .offline,
                alreadyPending: pending.contains(name)
            )
        }
        return try applyBatch(draft, fields: fields, to: targets)
    }
}
