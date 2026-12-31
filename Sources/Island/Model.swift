import SwiftUI
import Engine
import UniformTypeIdentifiers

struct LaunchQueue: Equatable {
    enum Phase: Equatable {
        case launching(String)
        case waitingGap(next: String, remaining: Int)
        case waitingLoad(next: String, reason: String)
        case paused(next: String, reason: String)
    }
    var pending: [String]
    var launched: [String] = []
    var failures: [String] = []
    var cold: Bool
    var staggerSeconds: Int
    var phase: Phase
    var total: Int { launched.count + failures.count + pending.count }
}

@MainActor final class Model: ObservableObject {
    @Published var sdk = Android(root: UserDefaults.standard.url(forKey: "sdk") ?? Android.standard)
    @Published var devices = [Device]()
    @Published var selection: String?
    @Published var packages = [String]()
    @Published var message = "正在检查运行环境…"
    @Published var busy = false
    @Published var starting = [String: Process]()
    @Published var error: String?
    @Published var setup = false
    @Published var history = [String: [Observation]]()
    @Published var systemHistory = [SystemReading]()
    @Published var sessionModes = [String: SessionMode]()
    @Published var windows = [String: PlayerVisibility]()
    @Published var miniWindows: [String: MiniWindow] = {
        guard let data = UserDefaults.standard.data(forKey: "IslandMiniWindows") else { return [:] }
        return (try? JSONDecoder().decode([String: MiniWindow].self, from: data)) ?? [:]
    }() {
        didSet {
            if oldValue != miniWindows, let data = try? JSONEncoder().encode(miniWindows) {
                UserDefaults.standard.set(data, forKey: "IslandMiniWindows")
            }
        }
    }
    var sampling = false
    var ending = false
    var policyWrites = [String: Task<String, Error>]()
    var energyTrackers = [String: EnergyTracker]()
    @Published var policyNotes = [String:String]()
    @Published var launchQueue: LaunchQueue?
    @Published var autoEnergyActive = false
    private var launchTask: Task<Void, Never>?
    private var skipCurrentWait = false
    func endMonitoring() {
        ending = true
        launchTask?.cancel()
        launchTask = nil
        launchQueue = nil
        autoEnergyActive = false
        sessionModes.removeAll()
        energyTrackers.removeAll()
        windows.removeAll()
        for job in policyWrites.values { job.cancel() }
        for d in ready where policyWrites[d.name] != nil || sdk.hasOverrides(d) {
            _ = try? sdk.adjustBackground(d)
        }
    }
    @Published var panel: Panel?
    @Published var drivers: [String: GameDriver] = [:]
    @Published var library: Library = {
        guard let data = UserDefaults.standard.data(forKey: "IslandLibrary"),
              var lib = try? JSONDecoder().decode(Library.self, from: data) else {
            var fresh = Library()
            fresh.optimizationVersion = 1
            return fresh
        }
        let oldVersion = lib.optimizationVersion
        lib.upgradeLegacyDefaults()
        if lib.optimizationVersion != oldVersion, let saved = try? JSONEncoder().encode(lib) {
            UserDefaults.standard.set(saved, forKey: "IslandLibrary")
        }
        return lib
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(library) { UserDefaults.standard.set(data, forKey: "IslandLibrary") }
        }
    }
    private var launchEngine: Android {
        var engine = sdk
        engine.players = library.players
        return engine
    }
    private var launchedProfiles = [String: Profile]()
    private var solidified = Set<String>()
    private var revision = 0
    private var scanning = false
    var current: Device? { devices.first { $0.name == selection } }
    var ready: [Device] { devices.filter(\.ready) }
    var canCreate: Bool { sdk.manager != nil && sdk.hasImage && sdk.missing.isEmpty }

    func refresh(manual: Bool = false) async {
        guard !scanning, !busy else { return }
        let engine = sdk
        if !engine.missing.isEmpty {
            devices = []
            message = "缺少 " + engine.missing.joined(separator: "、")
            return
        }
        scanning = true
        defer { scanning = false }
        let old = current
        let stamp = revision
        do {
            let found = try await Task.detached { try engine.devices() }.value
            guard engine.root == sdk.root, !busy, stamp == revision else { return }
            if found.contains(where: { library.players[$0.name] == nil }) {
                library.assignPlayerNumbers(found.map(\.name))
            }
            devices = found
            let validMiniWindows = miniWindows.filter { name, mini in
                guard let device = found.first(where: { $0.name == name }) else { return false }
                if device.serial == nil { return kill(mini.pid, 0) == 0 }
                guard let host = engine.hostSample(device, gpu: nil) else { return true }
                return mini.belongs(to: host)
            }
            if validMiniWindows != miniWindows { miniWindows = validMiniWindows }
            history = history.filter { name, _ in found.contains { $0.ready && $0.name == name } }
            sessionModes = sessionModes.filter { history[$0.key] != nil }
            windows = windows.filter { history[$0.key] != nil }
            energyTrackers = energyTrackers.filter { history[$0.key] != nil }
            policyNotes = policyNotes.filter { history[$0.key] != nil }
            if current == nil { selection = found.first?.name }
            for (name, task) in starting {
                if let d = found.first(where: { $0.name == name && $0.ready }) {
                    let active = launchedProfiles.removeValue(forKey: name) ?? self.profile(d)
                    var newlyDisabled = 0
                    do {
                        newlyDisabled = try await Task.detached {
                            try engine.applyOrientation(active.orientation, to: d)
                            return (try? engine.applySystemSlimming(active.slim, to: d)) ?? 0
                        }.value
                        if library.profiles[name] == active || library.profiles[name] == nil {
                            library.pending.remove(name)
                        }
                    } catch { message = "启动后配置未完全应用 · " + error.localizedDescription }
                    starting[name] = nil
                    updatePlayerTitle(d)
                    if let saved = library.windowMemory[name] {
                        do { try await applyWindowMemory(d, saved: saved) }
                        catch { message = "未恢复 " + name + " 的窗口 · " + error.localizedDescription }
                    }
                    if active.slim, newlyDisabled >= 5, solidified.insert(name).inserted {
                        scheduleSolidify(d, profile: active, disabledCount: newlyDisabled)
                    } else if newlyDisabled > 0 {
                        message = "已精简 \(newlyDisabled) 个冗余后台组件"
                    }
                } else if !task.isRunning {
                    launchedProfiles[name] = nil
                    starting[name] = nil
                    if task.terminationStatus != 0 { error = "\(name) 启动失败，请查看 ~/Library/Logs/Island 中的日志。" }
                }
            }
            if manual || message.hasPrefix("正在检查") || message.hasPrefix("缺少") {
                message = "共 \(devices.count) 台设备，\(ready.count) 台可用"
            }
            if old != current || manual { await loadApps() }
        } catch {
            if sdk.root == engine.root { message = error.localizedDescription; devices = [] }
        }
    }

    func loadApps() async {
        let engine = sdk
        guard let d = current, d.ready else { packages = []; drivers = [:]; return }
        do {
            let list = try await Task.detached { try engine.packages(on: d) }.value
            guard current == d else { return }
            packages = list
            do {
                let (preferences, changed) = try await Task.detached {
                    var prefs = try engine.gameDrivers(on: d)
                    var applied = false
                    if engine.autoAnglePackages.contains(where: { list.contains($0) && prefs[$0] == nil }) {
                        applied = try engine.configureRecommendedDrivers(on: d)
                        prefs = try engine.gameDrivers(on: d)
                    }
                    return (prefs, applied)
                }.value
                if current == d {
                    drivers = preferences
                    if changed { message = "已为兼容预设应用自动配置 Android ANGLE，下次启动生效" }
                }
            } catch {
                if current == d { drivers = [:]; message = "游戏驱动检查失败 · " + error.localizedDescription }
            }
        } catch { if current == d { packages = []; message = error.localizedDescription } }
    }

    func execute(_ title: String, success: String, work: @escaping (Android) throws -> Process?) {
        guard !busy else { return }
        busy = true
        revision += 1
        message = title
        let engine = sdk
        Task {
            do {
                _ = try await Task.detached { try work(engine) }.value
                message = success
            } catch {
                self.error = error.localizedDescription
                message = "操作失败"
            }
            busy = false
            await refresh()
            await loadApps()
        }
    }

    func profile(_ d: Device) -> Profile {
        let actual = sdk.originalProfile(d)
        var profile = library.profiles[d.name] ?? actual ?? library.standard
        profile.storageGB = actual?.storageGB
        return profile
    }

    func isQueued(_ d: Device) -> Bool { launchQueue?.pending.contains(d.name) == true }
    func isOff(_ d: Device) -> Bool { d.serial == nil && starting[d.name] == nil && !isQueued(d) }
    func queueStatus(_ d: Device) -> String? {
        guard let q = launchQueue, q.pending.contains(d.name) else { return nil }
        guard q.pending.first == d.name else { return "排队启动" }
        switch q.phase {
        case .launching: return "正在启动"
        case .waitingGap(_, let sec): return "排队启动 (\(sec)s)"
        case .waitingLoad: return "等待负载回落"
        case .paused: return "已暂停启动"
        }
    }
    func present(_ kind: Panel.Kind, _ targets: [Device] = []) {
        panel = Panel(kind: kind, devices: targets)
    }

    func manage(_ kind: Panel.Kind, source: Device?, name: String, settings: Profile, groupID: String? = nil) {
        guard !busy else { return }
        panel = nil
        busy = true
        revision += 1
        let engine = sdk
        message = kind == .copy ? "正在复制设备及数据…" : "正在更新设备…"
        Task {
            do {
                try await Task.detached {
                    if kind == .create { try engine.create(name, storageGB: settings.capacity) }
                    else if let source, kind == .copy { try engine.duplicate(source, as: name) }
                    else if let source, kind == .rename { try engine.rename(source, to: name) }
                    else { throw Issue("未找到源设备。") }
                }.value
                if let source, kind != .create {
                    library.transfer(from: source.name, to: name, rename: kind == .rename)
                    if kind == .copy, let groupID { library.assign([name], to: groupID) }
                } else {
                    try library.apply(settings, to: [name])
                    if let groupID { library.assign([name], to: groupID) }
                }
                selection = name
                message = "已完成 · " + name
            } catch { self.error = error.localizedDescription; message = "设备操作失败" }
            busy = false
            await refresh()
        }
    }

    func save(_ profile: Profile, for devices: [Device], restart: Bool, storage: Int? = nil, closePanel: Bool = true) {
        do {
            if let error = profile.validation { throw Issue(error) }
            if let storage, devices.count == 1, let d = devices.first {
                guard isOff(d) else { throw Issue("设备已启动，无法更改存储容量。") }
                try sdk.initializeStorage(storage, for: d)
            }
            var updated = library
            for d in devices {
                var previous = self.profile(d)
                var saved = profile
                saved.storageGB = previous.storageGB
                previous.backgroundFPS = saved.backgroundFPS
                previous.dynamicFPS = saved.dynamicFPS
                previous.muteInBackground = saved.muteInBackground
                if previous == saved && !restart && !updated.pending.contains(d.name) {
                    updated.profiles[d.name] = saved
                } else {
                    try updated.apply(saved, to: [d.name])
                }
            }
            library = updated
            for d in devices {
                policyWrites[d.name]?.cancel()
                sessionModes[d.name] = nil
                energyTrackers[d.name] = nil
            }
            if closePanel { panel = nil }
            message = devices.contains { updated.pending.contains($0.name) }
                ? "已保存设置，硬件配置下次启动生效" : "已保存设置"
            if restart { run(.restart, on: devices.filter(\.ready)) }
        } catch { self.error = error.localizedDescription }
    }

    func updateSchedule(_ policy: SchedulePolicy) {
        let clamped = policy.clamped
        guard library.schedule != clamped else { return }
        library.schedule = clamped
        let nextAuto = LaunchGuard.shouldAutoSaveEnergy(
            readings: systemHistory, policy: clamped, currentlyActive: autoEnergyActive)
        if nextAuto != autoEnergyActive {
            autoEnergyActive = nextAuto
            for d in ready { energyTrackers[d.name] = nil }
            if !sampling { Task { await sample() } }
        }
    }

    @discardableResult
    func createGroup(name: String) throws -> DeviceGroup {
        var updated = library
        let created = try updated.createGroup(name: name)
        library = updated
        return created
    }

    func updateGroup(_ group: DeviceGroup) throws {
        let previous = library.groups.first { $0.id == group.id }
        var updated = library
        try updated.updateGroup(group)
        library = updated
        let policyChanged = previous?.mode != group.mode || previous?.mute != group.mute
        if policyChanged {
            for d in updated.devices(in: group.id, from: ready) {
                policyWrites[d.name]?.cancel()
                energyTrackers[d.name] = nil
            }
            if !sampling { Task { await sample() } }
        }
    }

    func deleteGroup(id: String) {
        let affected = library.devices(in: id, from: ready)
        var updated = library
        updated.deleteGroup(id: id)
        library = updated
        for d in affected {
            policyWrites[d.name]?.cancel()
            energyTrackers[d.name] = nil
        }
        if !sampling { Task { await sample() } }
    }

    func assignGroup(_ groupID: String?, to targets: [Device]) {
        var updated = library
        updated.assign(targets.map(\.name), to: groupID)
        library = updated
        for d in targets where d.ready {
            policyWrites[d.name]?.cancel()
            energyTrackers[d.name] = nil
        }
        if !sampling { Task { await sample() } }
    }

    func startGroup(_ group: DeviceGroup, cold: Bool = false) {
        let members = library.devices(in: group.id, from: devices).filter { isOff($0) && !$0.conflict }
        enqueueStart(members, cold: cold, staggerOverride: group.staggerSeconds)
    }

    func removeQueued(_ d: Device) {
        guard var q = launchQueue else { return }
        let wasFirst = q.pending.first == d.name
        q.pending.removeAll { $0 == d.name }
        if q.pending.isEmpty {
            cancelLaunchQueue()
        } else {
            launchQueue = q
            if wasFirst { skipCurrentWait = true }
        }
    }

    func skipLaunchWait() {
        skipCurrentWait = true
    }

    func pauseLaunchQueue(reason: String = "已手动暂停错峰启动队列") {
        guard var q = launchQueue, let next = q.pending.first else { return }
        launchTask?.cancel()
        launchTask = nil
        q.phase = .paused(next: next, reason: reason)
        launchQueue = q
        message = reason
    }

    func resumeLaunchQueue(forceNext: Bool = false) {
        guard let q = launchQueue, !q.pending.isEmpty else { return }
        launchTask?.cancel()
        skipCurrentWait = true
        startLaunchWorker(bypassFirstGuard: forceNext)
    }

    func cancelLaunchQueue() {
        launchTask?.cancel()
        launchTask = nil
        let launchedCount = launchQueue?.launched.count ?? 0
        launchQueue = nil
        skipCurrentWait = false
        message = launchedCount > 0 ? "已取消后续启动（此前已启动 \(launchedCount) 台）" : "已取消启动队列"
    }

    func enqueueStart(_ targets: [Device], cold: Bool = false, staggerOverride: Int? = nil,
                      bypassFirstGuard: Bool = false) {
        let candidates = targets.filter { !$0.conflict && $0.serial == nil && starting[$0.name] == nil }
        let names = candidates.map(\.name)
        guard !names.isEmpty else { return }
        if panel?.kind == .batch { panel = nil }
        if var existing = launchQueue {
            let freshNames = names.filter { !existing.pending.contains($0) }
            guard !freshNames.isEmpty else { return }
            existing.pending.append(contentsOf: freshNames)
            if cold { existing.cold = true }
            launchQueue = existing
            if case .paused = existing.phase {
                message = "已加入待启动队列（当前队列已暂停）"
            } else {
                message = "已加入错峰启动队列 · 共 \(existing.pending.count) 台待启动"
            }
            return
        }
        let gap = staggerOverride ?? PolicyResolver.effectiveStagger(devices: names, library: library)
        launchQueue = LaunchQueue(
            pending: names,
            cold: cold,
            staggerSeconds: gap,
            phase: .launching(names[0])
        )
        startLaunchWorker(bypassFirstGuard: bypassFirstGuard)
    }

    private func freshSystemReadings() async -> [SystemReading] {
        if let last = systemHistory.last {
            let next = SystemReading(previous: last)
            if next.cpu != nil {
                systemHistory = Array((systemHistory + [next]).suffix(120))
                return systemHistory
            }
        }
        let seed = SystemReading(previous: nil)
        try? await Task.sleep(for: .milliseconds(220))
        let measured = SystemReading(previous: seed)
        systemHistory = Array((systemHistory + [measured]).suffix(120))
        return systemHistory
    }

    private func startLaunchWorker(bypassFirstGuard: Bool) {
        skipCurrentWait = false
        launchTask = Task { [weak self] in
            guard let self else { return }
            var bypassGuardOnce = bypassFirstGuard
            while !Task.isCancelled {
                while self.busy && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard let q = self.launchQueue, let nextName = q.pending.first else { break }

                if !q.launched.isEmpty, q.staggerSeconds > 0, !bypassGuardOnce, !self.skipCurrentWait {
                    for remaining in stride(from: q.staggerSeconds, through: 1, by: -1) {
                        if Task.isCancelled || self.skipCurrentWait { break }
                        guard var currentQ = self.launchQueue, currentQ.pending.first == nextName else { break }
                        currentQ.phase = .waitingGap(next: nextName, remaining: remaining)
                        self.launchQueue = currentQ
                        self.message = "错峰启动等待 \(remaining) 秒 · 下一台 \(nextName)"
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                if Task.isCancelled { return }
                let manualSkip = self.skipCurrentWait
                self.skipCurrentWait = false

                guard let currentQ = self.launchQueue, currentQ.pending.first == nextName else { continue }

                if !bypassGuardOnce {
                    var retries = 0
                    let maxRetries = currentQ.launched.isEmpty || manualSkip ? 0 : 3
                    var blockedReason: String?
                    while !Task.isCancelled {
                        let readings = await self.freshSystemReadings()
                        let decision = LaunchGuard.evaluate(
                            readings: readings,
                            policy: self.library.schedule,
                            retries: retries,
                            maxRetries: maxRetries
                        )
                        switch decision {
                        case .proceed:
                            blockedReason = nil
                        case .waitForLoad(let reason, let sec):
                            if var waitQ = self.launchQueue, waitQ.pending.first == nextName {
                                waitQ.phase = .waitingLoad(next: nextName, reason: reason)
                                self.launchQueue = waitQ
                            }
                            self.message = reason
                            for _ in 0..<sec {
                                if Task.isCancelled || self.skipCurrentWait { break }
                                try? await Task.sleep(for: .seconds(1))
                            }
                            if self.skipCurrentWait {
                                self.skipCurrentWait = false
                                blockedReason = nil
                                break
                            }
                            retries += 1
                            continue
                        case .pause(let reason):
                            blockedReason = reason
                        }
                        break
                    }
                    if Task.isCancelled { return }
                    if let blockedReason {
                        if var pausedQ = self.launchQueue {
                            pausedQ.phase = .paused(next: nextName, reason: blockedReason)
                            self.launchQueue = pausedQ
                        }
                        self.message = blockedReason
                        self.launchTask = nil
                        return
                    }
                }
                bypassGuardOnce = false

                guard var activeQ = self.launchQueue, activeQ.pending.first == nextName else { continue }
                guard let d = self.devices.first(where: { $0.name == nextName }),
                      !d.conflict, d.serial == nil, self.starting[d.name] == nil else {
                    activeQ.pending.removeFirst()
                    self.launchQueue = activeQ
                    continue
                }

                activeQ.phase = .launching(nextName)
                self.launchQueue = activeQ
                self.message = "正在启动 · \(d.name)  (\(activeQ.launched.count + 1)/\(activeQ.total))"

                let profile = self.profile(d)
                let fresh = activeQ.cold || self.library.pending.contains(d.name)
                let engine = self.launchEngine
                do {
                    let p = try await Task.detached {
                        try engine.boot(d, cold: fresh, profile: profile)
                    }.value
                    if Task.isCancelled { return }
                    self.starting[d.name] = p
                    self.launchedProfiles[d.name] = profile
                    if var afterQ = self.launchQueue {
                        afterQ.pending.removeAll { $0 == nextName }
                        afterQ.launched.append(nextName)
                        self.launchQueue = afterQ
                    }
                } catch {
                    if var afterQ = self.launchQueue {
                        afterQ.pending.removeAll { $0 == nextName }
                        afterQ.failures.append(d.name + " · " + error.localizedDescription)
                        self.launchQueue = afterQ
                    }
                }
                await self.refresh()
            }

            guard !Task.isCancelled, let finalQ = self.launchQueue else { return }
            self.launchQueue = nil
            self.launchTask = nil
            let attempted = finalQ.launched.count + finalQ.failures.count
            if attempted > 0 {
                self.message = "已发送启动请求 · \(finalQ.launched.count)/\(attempted) 台"
            }
            if !finalQ.failures.isEmpty {
                self.error = finalQ.failures.joined(separator: "\n")
            }
            await self.refresh()
        }
    }

    private func scheduleSolidify(_ d: Device, profile: Profile, disabledCount: Int) {
        guard !busy else { return }
        busy = true
        revision += 1
        let engine = launchEngine
        policyWrites[d.name]?.cancel()
        message = "首次停用 \(disabledCount) 个 Google 后台服务，正在自动重启释放开机内存…"
        Task {
            do {
                let p = try await Task.detached {
                    _ = try engine.adjustBackground(d)
                    return try engine.solidifyAndRestart(d, profile: profile)
                }.value
                starting[d.name] = p
                launchedProfiles[d.name] = profile
                message = "已完成系统精简，正在轻量化重新启动 · \(d.name)"
            } catch {
                self.error = error.localizedDescription
                message = "自动重启未完成"
            }
            busy = false
            await refresh()
        }
    }

    enum Operation: String { case start = "启动", restart = "重启", stop = "关机" }

    func run(_ op: Operation, on targets: [Device], cold: Bool = false) {
        guard !busy, !targets.isEmpty else { return }
        if op == .start {
            enqueueStart(targets, cold: cold)
            return
        }
        for d in targets where isQueued(d) { removeQueued(d) }
        panel = nil
        busy = true
        revision += 1
        for d in targets { policyWrites[d.name]?.cancel() }
        let engine = launchEngine
        Task {
            var failures = [String]()
            for (i, d) in targets.enumerated() {
                message = "正在" + op.rawValue + " · \(d.name)  (\(i+1)/\(targets.count))"
                let profile = self.profile(d)
                let fresh = cold || library.pending.contains(d.name)
                if op != .start { await saveWindowBeforeStop(d) }
                do {
                    let p: Process? = try await Task.detached {
                        if op != .start { _ = try engine.adjustBackground(d) }
                        switch op {
                        case .start: return try engine.boot(d, cold: fresh, profile: profile)
                        case .stop: try engine.perform(.stop, on: d); return nil
                        case .restart: return try engine.restart(d, profile: profile)
                        }
                    }.value
                    if let p {
                        starting[d.name] = p
                        launchedProfiles[d.name] = profile
                    }
                } catch { failures.append(d.name + " · " + error.localizedDescription) }
            }
            message = "已发送" + op.rawValue + "请求 · \(targets.count - failures.count)/\(targets.count) 台"
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
            busy = false
            await refresh()
        }
    }

    func boot(_ d: Device, cold: Bool = false) { run(.start, on: [d], cold: cold) }

    func expandDeviceStorage(_ d: Device, to targetGB: Int, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        if isQueued(d) { removeQueued(d) }
        busy = true
        revision += 1
        let engine = sdk
        message = "正在准备扩容 \(d.name) 至 \(targetGB) GB…"
        Task { [weak self] in
            guard let self else { return }
            do {
                let manifest = try await Task.detached { [weak self] in
                    try engine.expandStorage(to: targetGB, for: d) { step in
                        Task { @MainActor in self?.message = step }
                    }
                }.value
                var updated = self.library
                if var prof = updated.profiles[d.name] {
                    prof.storageGB = targetGB
                    updated.profiles[d.name] = prof
                }
                updated.pending.insert(d.name)
                self.library = updated
                self.message = "已完成 \(d.name) 离线扩容（\(manifest.previousGB) GB → \(manifest.targetGB) GB），首次启动将自动冷启动并核验容量"
            } catch {
                self.error = error.localizedDescription
                self.message = "磁盘扩容未完成"
            }
            self.busy = false
            await self.refresh()
            onComplete()
        }
    }

    func rollbackDeviceStorage(_ d: Device, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        if isQueued(d) { removeQueued(d) }
        busy = true
        revision += 1
        let engine = sdk
        message = "正在回滚 \(d.name) 至扩容前磁盘备份…"
        Task {
            do {
                let previousGB = try await Task.detached { try engine.rollbackExpansion(for: d) }.value
                var updated = library
                if var prof = updated.profiles[d.name] {
                    prof.storageGB = previousGB
                    updated.profiles[d.name] = prof
                }
                updated.pending.insert(d.name)
                library = updated
                message = "已将 \(d.name) 恢复至扩容前的 \(previousGB) GB 状态"
            } catch {
                self.error = error.localizedDescription
                message = "回滚失败"
            }
            busy = false
            await refresh()
            onComplete()
        }
    }

    func removeDeviceBackup(_ d: Device, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        let engine = sdk
        Task {
            do {
                let freed = try await Task.detached { try engine.removeExpansionBackup(for: d.name) }.value
                message = "已清理 \(d.name) 的扩容备份，释放 \(DiskFormatting.bytes(freed))"
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
            onComplete()
        }
    }

    func createDeviceSnapshot(_ name: String, on d: Device, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        let engine = sdk
        message = "正在保存快照「\(name)」…"
        Task {
            do {
                try await Task.detached { try engine.saveSnapshot(name, on: d) }.value
                message = "已保存快照「\(name)」"
            } catch {
                self.error = error.localizedDescription
                message = "保存快照失败"
            }
            busy = false
            onComplete()
        }
    }

    func restoreDeviceSnapshot(_ name: String, on d: Device, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        let engine = sdk
        message = "正在恢复快照「\(name)」…"
        Task {
            do {
                try await Task.detached { try engine.loadSnapshot(name, on: d) }.value
                message = "已恢复至快照「\(name)」"
            } catch {
                self.error = error.localizedDescription
                message = "恢复快照失败"
            }
            busy = false
            await refresh()
            await loadApps()
            onComplete()
        }
    }

    func bootDeviceSnapshot(_ name: String, on d: Device) {
        guard !busy, isOff(d) else { return }
        panel = nil
        busy = true
        revision += 1
        let engine = launchEngine
        let profile = self.profile(d)
        let fresh = library.pending.contains(d.name)
        message = "正在从快照「\(name)」启动 \(d.name)…"
        Task {
            do {
                let p = try await Task.detached {
                    try engine.boot(d, cold: fresh, profile: profile, snapshot: name)
                }.value
                starting[d.name] = p
                launchedProfiles[d.name] = profile
                message = "已请求从快照「\(name)」启动 \(d.name)"
            } catch {
                self.error = error.localizedDescription
                message = "快照启动失败"
            }
            busy = false
            await refresh()
        }
    }

    func deleteDeviceSnapshot(_ name: String, on d: Device, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        let engine = sdk
        message = "正在删除快照「\(name)」…"
        Task {
            do {
                try await Task.detached { try engine.deleteSnapshot(name, on: d) }.value
                message = "已删除快照「\(name)」"
            } catch {
                self.error = error.localizedDescription
                message = "删除快照失败"
            }
            busy = false
            onComplete()
        }
    }

    func reclaimDeviceSpace(_ d: Device, clearQuickboot: Bool, onComplete: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        let engine = sdk
        message = d.ready ? "正在执行 Android 存储 TRIM 整理…" : "正在回收镜像碎片与缓存空间…"
        Task {
            do {
                let freed = try await Task.detached {
                    try engine.reclaimDiskSpace(for: d, clearQuickboot: clearQuickboot)
                }.value
                message = d.ready
                    ? "已完成 \(d.name) 的 Android 在线 TRIM 整理"
                    : "已完成 \(d.name) 离线空间回收，释放 \(DiskFormatting.bytes(freed))"
            } catch {
                self.error = error.localizedDescription
                message = "空间回收未完成"
            }
            busy = false
            onComplete()
        }
    }

    func action(_ a: Android.Action, _ d: Device, _ text: String) {
        execute("正在执行…", success: text, work: { try $0.perform(a, on: d); return nil })
    }

    func transferClipboard(on d: Device, sending: Bool) {
        guard !busy, current == d, d.ready, !d.conflict, profile(d).clipboardEnabled == true,
              !library.pending.contains(d.name) else { return }
        let board = NSPasteboard.general
        let revisionAtStart = board.changeCount
        let text = sending ? board.string(forType: .string) : nil
        if sending && (text?.isEmpty != false || board.changeCount != revisionAtStart) {
            error = "请先在 Mac 上复制一段文本。"
            return
        }
        let engine = sdk
        busy = true
        revision += 1
        message = "正在传输剪贴板文本…"
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { try engine.transferClipboard(text, on: d) }.value
                if sending {
                    message = "已向 " + d.name + " 发送剪贴板文本"
                } else {
                    guard current == d, board.changeCount == revisionAtStart else {
                        throw Issue("设备或 Mac 剪贴板已变化，已取消写入。")
                    }
                    board.clearContents()
                    guard board.setString(result, forType: .string) else { throw Issue("写入 Mac 剪贴板失败。") }
                    message = "已从 " + d.name + " 复制文本到 Mac"
                }
            } catch {
                self.error = error.localizedDescription
                message = "剪贴板传输未完成"
            }
        }
    }

    func install(_ targets: [Device]) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        execute("正在安装到 \(targets.count) 台设备…", success: "已安装 \(file.lastPathComponent) · \(targets.count) 台设备", work: { engine in
            try engine.perform(.install(file), across: targets)
            return nil
        })
    }

    func selectSDK() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        launchTask?.cancel()
        launchTask = nil
        launchQueue = nil
        autoEnergyActive = false
        for job in policyWrites.values { job.cancel() }
        sessionModes.removeAll()
        history.removeAll()
        windows.removeAll()
        policyNotes.removeAll()
        energyTrackers.removeAll()
        sdk = Android(root: url)
        UserDefaults.standard.set(url, forKey: "sdk")
        devices = []; selection = nil; packages = []
        Task { await refresh(manual: true) }
    }

    func configure() {
        let bundled = Bundle.main.url(forResource: "Setup", withExtension: "command")
        let script = bundled ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Scripts/Setup.command")
        func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Island-\(UUID()).command")
            let content = "#!/bin/bash\ntrap 'rm -f -- \"$0\"' EXIT\n/bin/bash \(quote(script.path)) \(quote(sdk.root.path))\n"
            try content.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            if !NSWorkspace.shared.open(file) { throw Issue("无法打开安装脚本。") }
            setup = false
        } catch { self.error = error.localizedDescription }
    }
}
