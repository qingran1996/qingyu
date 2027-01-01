import Engine
import SwiftUI

struct LaunchNotice {
    let text: String
    let log: URL?
    var backup: URL? = nil

    func showLog() {
        if let log, FileManager.default.fileExists(atPath: log.path) {
            NSWorkspace.shared.activateFileViewerSelecting([log])
        } else {
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Island"))
        }
    }
}

struct MonitoredLaunch {
    let process: Process
    let log: URL?
    let endpoint: EmulatorEndpoint?
    var snapshot: SnapshotAttempt?
    var recovering = false
    var fallback: SnapshotAttempt?
    var recovery = ADBRecovery()
    var retry: Task<Void, Never>?
    var limitShown = false
    var stopRequested = false
    var health = LaunchHealth()

    init(_ process: Process, name: String) {
        endpoint = EmulatorEndpoint(name: name, pid: process.processIdentifier, arguments: process.arguments ?? [])
        self.process = process
        // Capture the exact log before the process closes its file handles.
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if let file = process.standardOutput as? FileHandle,
           fcntl(file.fileDescriptor, F_GETPATH, &path) == 0 {
            log = URL(fileURLWithPath: String(cString: path))
        } else {
            log = nil
        }
    }
}

private extension LaunchHealth.Connection {
    var detail: String {
        switch self {
        case .ready: return "设备已就绪"
        case .offline: return "进程仍在运行，ADB 未连接。请检查模拟器窗口与 ADB 连接"
        case .booting: return "ADB 已连接，Android 尚未确认就绪。请检查启动画面和日志"
        case .conflict: return "实例身份校验冲突。请检查端口占用，避免操作错误设备"
        case .scanFailed: return "设备扫描失败。请检查 SDK 和 ADB 后刷新"
        }
    }
}

extension Model {
    func track(_ process: Process, on d: Device, profile: Profile, snapshot: SnapshotAttempt? = nil) {
        launches[d.name]?.retry?.cancel()
        launches[d.name] = MonitoredLaunch(process, name: d.name)
        launches[d.name]?.snapshot = snapshot
        launchNotices[d.name] = nil
        starting[d.name] = process
        launchedProfiles[d.name] = profile
    }

    func finishLaunch(_ name: String) {
        launches[name]?.retry?.cancel()
        launches[name] = nil
        starting[name] = nil
        launchedProfiles[name] = nil
        pendingAppLaunches[name] = nil
        launchNotices[name] = nil
    }

    func checkLaunches(_ found: [Device]?) {
        for (name, var launch) in launches {
            if launch.recovering { continue }
            let process = launch.process
            let event: LaunchHealth.Event?
            if !process.isRunning {
                if let attempt = launch.snapshot, !launch.stopRequested, !launch.health.reachedReady,
                   !ending, let d = found?.first(where: { $0.name == name }),
                   let profile = launchedProfiles[name] {
                    let result = attempt.outcome()
                    let abnormal = process.terminationReason == .exit && process.terminationStatus != 0
                    if result.shouldRetry(exitedAbnormally: abnormal,
                                          wasReady: launch.health.reachedReady, stopRequested: launch.stopRequested,
                                          offline: d.serial == nil && !d.conflict),
                       case let .failed(reason, _) = result {
                        startSnapshotFallback(d, profile: profile, attempt: attempt, reason: reason)
                        continue
                    }
                }
                event = launch.health.exit(status: process.terminationStatus,
                                           signal: process.terminationReason == .uncaughtSignal,
                                           requested: launch.stopRequested)
                finishLaunch(name)
            } else {
                if launch.stopRequested { continue }
                let device = found?.first { $0.name == name }
                let connection: LaunchHealth.Connection
                if device == nil { connection = .scanFailed }
                else if device?.conflict == true { connection = .conflict }
                else if device?.ready == true { connection = .ready }
                else if device?.serial != nil { connection = .booting }
                else { connection = .offline }
                event = launch.health.observe(connection)
                if connection != .offline {
                    launch.retry?.cancel()
                    launch.retry = nil
                }
                let previousAttempts = launch.recovery.attempts
                if !ending, let endpoint = launch.endpoint, launch.recovery.shouldRetry(connection) {
                    launch.limitShown = false
                    let engine = sdk
                    launch.retry?.cancel()
                    launch.retry = Task.detached(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        try? engine.reconnect(endpoint, process: process)
                    }
                    let count = launch.recovery.attempts
                    let text = "\(name) · ADB 断连，正在核验并尝试重连（\(count)/\(ADBRecovery.limit)）"
                    launchNotices[name] = LaunchNotice(text: text, log: launch.log)
                } else if connection == .offline, launch.recovery.attempts == ADBRecovery.limit,
                          launchNotices[name] != nil, !launch.limitShown {
                    launch.limitShown = true
                    launchNotices[name] = LaunchNotice(text: "\(name) · 自动重连已达上限，请检查模拟器窗口和 ADB 后刷新", log: launch.log)
                } else if previousAttempts > 0, connection != .offline, launchNotices[name] != nil {
                    launchNotices[name] = connection == .ready ? nil
                        : LaunchNotice(text: name + " · " + connection.detail, log: launch.log)
                }
                if connection == .ready {
                    if let attempt = launch.snapshot {
                        launch.snapshot = nil
                        completeSnapshotCheck(attempt, device: name)
                    } else if let attempt = launch.fallback {
                        launch.fallback = nil
                        launchNotices[name] = LaunchNotice(text: "\(name) · 快照「\(attempt.name)」未能恢复，已冷启动",
                                                           log: attempt.log, backup: attempt.backup)
                    }
                }
                launches[name] = launch
            }
            guard let event else { continue }
            let text: String
            switch event {
            case let .timeout(state, seconds):
                text = "启动超时（\(seconds) 秒）· \(state.detail)"
            case let .disconnected(state, seconds):
                if state == .offline, launch.recovery.attempts > 0 { continue }
                text = "连接异常（\(seconds) 秒）· \(state.detail)"
            case let .exited(status, signal, duringBoot, seconds):
                let reason = signal ? "信号" : "退出码"
                text = "\(duringBoot ? "启动中止" : "模拟器异常退出") · 运行 \(seconds) 秒 · \(reason) \(status)"
            case .recovered:
                if launchNotices[name]?.backup == nil { launchNotices[name] = nil }
                continue
            }
            let attempt = launch.fallback ?? launch.snapshot
            let prefix = launch.fallback == nil ? "" : "快照回退冷启动 · "
            launchNotices[name] = LaunchNotice(text: name + " · " + prefix + text, log: launch.log,
                                               backup: attempt?.backup)
        }
    }
}

struct LaunchWarningBanner: View {
    @ObservedObject var m: Model

    var body: some View {
        let names = m.launchNotices.keys.sorted()
        let key = m.selection.flatMap { names.contains($0) ? $0 : nil } ?? names.first
        if let key, let notice = m.launchNotices[key] {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(notice.text).font(.callout).textSelection(.enabled)
                Spacer()
                if names.count > 1 {
                    Menu("\(names.count) 台提示") {
                        ForEach(names, id: \.self) { name in
                            Button(name) { m.selection = name }
                        }
                    }.fixedSize()
                }
                if let backup = notice.backup {
                    Button("查看副本") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                }
                Button("定位日志") { notice.showLog() }
                Button { m.launchNotices[key] = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("关闭这条提示")
            }
            .padding(12).background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 20).padding(.top, 12)
        }
    }
}
