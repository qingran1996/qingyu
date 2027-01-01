import Foundation

public struct SchedulePolicy: Codable, Equatable, Sendable {
    public static let staggerRange = 0...60
    public static let loadLimitRange = 60...95
    public static let swapLimitRange = 128...2048

    public var staggerSeconds = 8
    public var protectLoad = true
    public var cpuLimit = 85
    public var gpuLimit = 85
    public var pauseOnMemoryPressure = true
    public var swapLimitMiB = 256
    public var autoBackgroundEnergy = false

    public init(staggerSeconds: Int = 8, protectLoad: Bool = true, cpuLimit: Int = 85, gpuLimit: Int = 85,
                pauseOnMemoryPressure: Bool = true, swapLimitMiB: Int = 256, autoBackgroundEnergy: Bool = false) {
        self.staggerSeconds = staggerSeconds
        self.protectLoad = protectLoad
        self.cpuLimit = cpuLimit
        self.gpuLimit = gpuLimit
        self.pauseOnMemoryPressure = pauseOnMemoryPressure
        self.swapLimitMiB = swapLimitMiB
        self.autoBackgroundEnergy = autoBackgroundEnergy
    }

    public var clamped: Self {
        Self(
            staggerSeconds: min(max(staggerSeconds, Self.staggerRange.lowerBound), Self.staggerRange.upperBound),
            protectLoad: protectLoad,
            cpuLimit: min(max(cpuLimit, Self.loadLimitRange.lowerBound), Self.loadLimitRange.upperBound),
            gpuLimit: min(max(gpuLimit, Self.loadLimitRange.lowerBound), Self.loadLimitRange.upperBound),
            pauseOnMemoryPressure: pauseOnMemoryPressure,
            swapLimitMiB: min(max(swapLimitMiB, Self.swapLimitRange.lowerBound), Self.swapLimitRange.upperBound),
            autoBackgroundEnergy: autoBackgroundEnergy
        )
    }

    public var summary: String {
        let gap = staggerSeconds == 0 ? "连续启动" : "错峰 \(staggerSeconds) 秒"
        var parts = [gap]
        if protectLoad { parts.append("CPU \(cpuLimit)% / GPU \(gpuLimit)%") }
        if pauseOnMemoryPressure { parts.append("内存保护") }
        if autoBackgroundEnergy { parts.append("高负载自动节能") }
        return parts.joined(separator: " · ")
    }
}

public enum LaunchDecision: Equatable {
    case proceed
    case waitForLoad(reason: String, seconds: Int)
    case pause(reason: String)
}

public enum LaunchGuard {
    public static let cooldownStepSeconds = 3

    public static func evaluate(readings: [SystemReading], policy raw: SchedulePolicy,
                                retries: Int = 0, maxRetries: Int = 3) -> LaunchDecision {
        let policy = raw.clamped
        let latest = readings.last
        if policy.pauseOnMemoryPressure {
            if latest?.pressure == .critical {
                return .pause(reason: "Mac 内存压力严重，已暂停新增启动")
            }
            if latest?.pressure == .warning {
                return .pause(reason: "Mac 内存压力偏高，已暂停新增启动")
            }
            if let swap = SystemReading.swapChange(readings),
               swap.isFinite, swap >= Double(policy.swapLimitMiB) {
                return .pause(reason: "近期交换空间增长 \(Int(swap.rounded())) MiB，已暂停新增启动")
            }
        }
        if policy.protectLoad {
            var busy = [String]()
            if let cpu = latest?.cpu, cpu.isFinite, cpu >= Double(policy.cpuLimit) {
                busy.append("CPU \(Int(cpu.rounded()))%（阈值 \(policy.cpuLimit)%）")
            }
            if let gpu = latest?.gpu, gpu.isFinite, gpu >= Double(policy.gpuLimit) {
                busy.append("GPU \(Int(gpu.rounded()))%（阈值 \(policy.gpuLimit)%）")
            }
            if !busy.isEmpty {
                let detail = "整机 " + busy.joined(separator: "、") + " 负载过高"
                if retries < max(0, maxRetries) {
                    return .waitForLoad(reason: detail + "，正在等待回落", seconds: cooldownStepSeconds)
                }
                return .pause(reason: detail + "，已暂停新增启动")
            }
        }
        return .proceed
    }

    // Hysteresis prevents background FPS overrides from flapping around the limit.
    public static func shouldAutoSaveEnergy(readings: [SystemReading], policy raw: SchedulePolicy,
                                            currentlyActive: Bool) -> Bool {
        let policy = raw.clamped
        guard policy.autoBackgroundEnergy, !readings.isEmpty else { return false }
        let latest = readings.last
        if latest?.pressure == .warning || latest?.pressure == .critical { return true }
        func recentMean(_ key: KeyPath<SystemReading, Double?>) -> Double? {
            let values = readings.suffix(3).compactMap { $0[keyPath: key] }.filter { $0.isFinite && $0 >= 0 }
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }
        let margin = currentlyActive ? 5.0 : 0.0
        if let cpu = recentMean(\.cpu), cpu >= Double(policy.cpuLimit) - margin { return true }
        if let gpu = recentMean(\.gpu), gpu >= Double(policy.gpuLimit) - margin { return true }
        return false
    }
}

public enum GroupMutePolicy: String, Codable, CaseIterable, Sendable {
    case inherit = "跟随单机"
    case mute = "后台静音"
    case keep = "保持声音"
}

public struct DeviceGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var mode: SessionMode
    public var mute: GroupMutePolicy
    public var staggerSeconds: Int?
    public var layout: WindowLayoutMode?

    public init(id: String = UUID().uuidString, name: String, mode: SessionMode = .saved,
                mute: GroupMutePolicy = .inherit, staggerSeconds: Int? = nil, layout: WindowLayoutMode? = nil) {
        self.id = id
        self.name = name
        self.mode = mode
        self.mute = mute
        self.staggerSeconds = staggerSeconds.map {
            min(max($0, SchedulePolicy.staggerRange.lowerBound), SchedulePolicy.staggerRange.upperBound)
        }
        self.layout = layout
    }

    public static func cleanName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 24,
              !trimmed.contains(where: \.isNewline) else { return nil }
        return trimmed
    }

    public var policySummary: String {
        var parts = [String]()
        if mode != .saved { parts.append("后台" + mode.groupLabel) }
        if mute != .inherit { parts.append(mute.rawValue) }
        if let staggerSeconds { parts.append(staggerSeconds == 0 ? "连续启动" : "间隔 \(staggerSeconds)s") }
        if let layout { parts.append(layout.rawValue) }
        return parts.isEmpty ? "跟随单机与全局调度" : parts.joined(separator: " · ")
    }
}

public struct ResolvedPolicy: Equatable {
    public let profile: Profile?
    public let source: String?
}

public enum PolicyResolver {
    public static func resolve(saved: Profile?, session: SessionMode?, group: DeviceGroup?,
                               autoEnergy: Bool) -> ResolvedPolicy {
        var working = saved
        var source: String?

        if let group, group.mode != .saved || group.mute != .inherit {
            var base = working ?? Profile()
            if group.mode != .saved, let applied = group.mode.applying(to: base) {
                base = applied
            }
            switch group.mute {
            case .inherit: break
            case .mute: base.muteInBackground = true
            case .keep: base.muteInBackground = false
            }
            working = base
            source = "分组「\(group.name)」"
        }

        if let session, session != .saved {
            working = session.applying(to: working)
            source = "临时策略"
        } else if autoEnergy {
            let hasRateLimit = working?.dynamicFPS == true || (working?.backgroundFPS ?? 0) > 0
            if !hasRateLimit {
                var base = working ?? Profile()
                base.dynamicFPS = true
                base.backgroundFPS = 0
                working = base
                source = source.map { $0 + " · 高负载节能" } ?? "高负载保护"
            }
        }

        return ResolvedPolicy(profile: working, source: source)
    }

    public static func effectiveStagger(devices: [String], library: Library) -> Int {
        let groupIDs = Set(devices.compactMap { library.group(for: $0)?.id })
        if groupIDs.count == 1, let id = groupIDs.first,
           let custom = library.groups.first(where: { $0.id == id })?.staggerSeconds {
            return min(max(custom, SchedulePolicy.staggerRange.lowerBound), SchedulePolicy.staggerRange.upperBound)
        }
        return library.schedule.clamped.staggerSeconds
    }
}
