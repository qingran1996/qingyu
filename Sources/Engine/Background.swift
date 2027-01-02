import Foundation

// Persist only the fields changed by the controller so an interrupted session
// can be restored when the same AVD reconnects.
struct PendingRestore: Codable {
    var volume: Int?
    var package: String?
    var rate: Int?
    var empty: Bool { volume == nil && package == nil }
}

extension Android {
    // Serialize changes to one restore record, but never hold the registry
    // lock while waiting for ADB on a different emulator.
    private static let policyLock = NSCondition()
    private static var activePolicies = Set<String>()
    // Access only while holding policyLock. Never suppress a pending restore.
    private struct Rejection {
        let app: String
        let fps: Int
        let until: TimeInterval
        let message: String
    }
    private static var rejections = [String:Rejection]()
    private func restoreKey(_ d: Device) -> String {
        "Island.Restore." + AVDStore.standard.base.path + "/" + d.name
    }
    public func hasOverrides(_ d: Device) -> Bool {
        UserDefaults.standard.data(forKey: restoreKey(d)) != nil
    }

    // Android 15 retains a custom slot even after --fps 0 and mode standard.
    // Accept only the exact FPS-only slot. Unknown fields may represent user settings.
    private static func fpsOnlyConfig(_ package: String, rate: Int) -> String {
        "[Name:\(package) Modes: {4=[Game Mode:4,Scaling:-1.0,Use Angle:false,Fps:\(rate),Loading Boost Duration:-1]}]"
    }

    private static func singleConfig(_ configs: String, package: String?) -> String? {
        var rows = configs.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if let package, rows.first == "\(package) interventions:" { rows.removeFirst() }
        return rows.count == 1 ? rows[0] : nil
    }

    static func canLimit(_ modes: String, configs: String, package: String? = nil) -> Bool {
        guard modes.contains("current mode: standard,"), modes.contains("custom") else { return false }
        guard let config = singleConfig(configs, package: package) else { return false }
        if let package, config == fpsOnlyConfig(package, rate: 0) { return true }
        for prefix in ["No interventions found for ", "No intervention found for "] where config.hasPrefix(prefix) {
            let name = String(config.dropFirst(prefix.count))
            if let package { return name == package || name == "package " + package }
            return safePackage(name) || (name.hasPrefix("package ") && safePackage(String(name.dropFirst(8))))
        }
        return false
    }

    public func adjustBackground(_ d: Device, guest: GuestSample? = nil, mute: Bool = false, fps: Int = 0) throws -> String {
        let key = restoreKey(d), defaults = UserDefaults.standard
        Self.policyLock.lock()
        while Self.activePolicies.contains(key) { Self.policyLock.wait() }
        Self.activePolicies.insert(key)
        var rejection = Self.rejections[key]
        Self.policyLock.unlock()
        defer {
            Self.policyLock.lock()
            Self.rejections[key] = rejection
            Self.activePolicies.remove(key)
            Self.policyLock.broadcast()
            Self.policyLock.unlock()
        }
        if mute || fps > 0 { try Task.checkCancellation() }
        var state = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PendingRestore.self, from: $0) } ?? PendingRestore()
        let wanted = [5,10,15,30].contains(fps) ? guest?.app : nil
        let now = ProcessInfo.processInfo.systemUptime
        if let blocked = rejection,
           blocked.app != wanted || blocked.fps != fps || blocked.until <= now {
            rejection = nil
        }
        if !mute, state.empty, let blocked = rejection { return blocked.message }
        guard mute || fps > 0 || !state.empty else { return "" }
        // A steady policy can be reported directly from this round's guest
        // sample. Verify the transport once per adjustment that actually uses ADB.
        var target: [String]?
        func save() throws {
            if state.empty { defaults.removeObject(forKey: key) }
            else { defaults.set(try JSONEncoder().encode(state), forKey: key) }
        }
        func shell(_ command: String) throws -> String {
            let verifiedTarget = try target ?? verified(d)
            target = verifiedTarget
            return try adb(verifiedTarget + ["shell",command], timeout: 4)
        }
        // Some Android 15 images acknowledge "volume --set" without applying it.
        // A media mute key preserves the index. Verify the guest before and after
        // each toggle so we never toggle a manually restored stream back off.
        func toggleMute() throws -> String {
            try shell("input keyevent KEYCODE_VOLUME_MUTE && sleep 0.2 && cmd media_session volume --stream 3 --get")
        }
        var notes = [String]()
        if state.volume != nil, !mute {
            let current = try shell("cmd media_session volume --stream 3 --get")
            guard current.contains("volume is ") else { throw Issue("无法读取媒体音量。") }
            if current.contains("volume is 0 ") {
                let after = try toggleMute()
                guard after.contains("volume is "), !after.contains("volume is 0 ") else {
                    throw Issue("媒体音量未恢复，将自动重试。")
                }
            }
            state.volume = nil
            try save()
        } else if mute {
            var mutedNow = false
            if state.volume == nil, let volume = guest?.volume, volume > 0 {
                guard try shell("cmd media_session volume --stream 3 --get").contains("volume is \(volume) ") else {
                    throw Issue("音量刚刚变化，稍后重新检查。")
                }
                try Task.checkCancellation()
                state.volume = volume
                try save()
                guard try toggleMute().contains("volume is 0 ") else {
                    state.volume = nil; try save()
                    throw Issue("Android 未应用静音。")
                }
                mutedNow = true
            }
            if guest?.volume == nil { notes.append("无法获取音量") }
            else if guest?.volume == 0 || mutedNow { notes.append("后台静音") }
            else { notes.append("保留手动音量") }
        }
        let wasLimited = state.package != nil
        // Retarget a confirmed override directly, without a burst of unrestricted frames.
        let retarget = wasLimited && state.package == wanted && state.rate != nil && state.rate != fps
        if let old = state.package, old != wanted || state.rate == nil {
            guard Self.safePackage(old) else { throw Issue("无效的应用包名。") }
            let current = try shell("cmd game list-modes \(old)")
            guard current.contains("current mode:") else { throw Issue("未能确认游戏模式，将重试恢复。") }
            if current.contains("current mode: custom,") {
                _ = try shell("cmd game set --fps 0 \(old)")
                _ = try shell("cmd game mode standard \(old)")
                guard try shell("cmd game list-modes \(old)").contains("current mode: standard,") else {
                    throw Issue("未能恢复标准游戏模式。")
                }
            }
            state.package = nil; state.rate = nil
            try save()
        }
        if let app = wanted, Self.safePackage(app) {
            let continuing = state.package == app && state.rate == fps
            if !continuing {
                if let blocked = rejection { return (notes + [blocked.message]).joined(separator: " · ") }
                func skip(_ message: String) -> String {
                    rejection = Rejection(app: app, fps: fps, until: now + 60, message: message)
                    return (notes + [message]).joined(separator: " · ")
                }
                let modes = try shell("cmd game list-modes \(app)")
                if retarget, let rate = state.rate, modes.contains("current mode: custom,") {
                    let configs = try shell("cmd game list-configs \(app)")
                    guard let config = Self.singleConfig(configs, package: app), config.hasPrefix("[Name:\(app) Modes:") else {
                        throw Issue("未能确认当前限帧配置，将重试。")
                    }
                    guard config == Self.fpsOnlyConfig(app, rate: rate) else {
                        state.package = nil; state.rate = nil; try save()
                        return skip("游戏配置已变化，保留现有设置")
                    }
                } else {
                    if retarget {
                        guard modes.contains("current mode:") else { throw Issue("未能确认游戏模式，将重试。") }
                        state.package = nil; state.rate = nil; try save()
                    }
                    guard modes.contains("current mode: standard,"), modes.contains("custom"),
                          Self.canLimit(modes, configs: try shell("cmd game list-configs \(app)"), package: app) else {
                        return skip("游戏不支持或已有自定义配置，跳过限帧")
                    }
                }
                // A failed command may already have changed the device. Keep the restore
                // record, but don't mark the requested rate active until confirmed.
                try Task.checkCancellation()
                state.package = app; state.rate = nil
                try save()
                let result: String
                do {
                    result = try shell("cmd game set --fps \(fps) \(app)")
                } catch {
                    _ = skip("限帧请求失败，稍后重试")
                    throw error
                }
                if ["error", "invalid", "unsupported", "not supported"].contains(where: { result.localizedCaseInsensitiveContains($0) }) {
                    return skip("Android 拒绝 \(fps) FPS 请求，未确认生效")
                }
                let after = try shell("cmd game list-modes \(app)")
                guard after.contains("current mode: custom,") else {
                    if after.contains("current mode: standard,") {
                        state.package = nil; state.rate = nil; try save()
                    }
                    return skip("Android 未确认游戏限帧，稍后重试")
                }
                state.rate = fps
                try save()
            }
            notes.append("已请求后台 \(fps) FPS")
            notes.append(continuing ? EnergyTracker.measurement(target: fps, fps: guest?.frames?.fps) : "等待后续帧率采样")
        } else if fps > 0 {
            notes.append("未识别前台应用，跳过限帧")
        } else if wasLimited {
            notes.append("已解除后台限帧")
        }
        return notes.joined(separator: " · ")
    }
}
