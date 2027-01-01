import Engine
import SwiftUI

struct LaunchNotice {
    let text: String
    let log: URL?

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
    var stopRequested = false
    var health = LaunchHealth()

    init(_ process: Process) {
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
    func track(_ process: Process, on d: Device, profile: Profile) {
        launches[d.name] = MonitoredLaunch(process)
        launchNotices[d.name] = nil
        starting[d.name] = process
        launchedProfiles[d.name] = profile
    }

    func finishLaunch(_ name: String) {
        launches[name] = nil
        starting[name] = nil
        launchedProfiles[name] = nil
        pendingAppLaunches[name] = nil
        launchNotices[name] = nil
    }

    func checkLaunches(_ found: [Device]?) {
        for (name, var launch) in launches {
            let process = launch.process
            let event: LaunchHealth.Event?
            if !process.isRunning {
                event = launch.health.exit(status: process.terminationStatus,
                                           signal: process.terminationReason == .uncaughtSignal,
                                           requested: launch.stopRequested)
                finishLaunch(name)
            } else {
                if launch.stopRequested { continue }
                let device = found?.first { $0.name == name }
                let connection: LaunchHealth.Connection
                if found == nil { connection = .scanFailed }
                else if device?.conflict == true { connection = .conflict }
                else if device?.ready == true { connection = .ready }
                else if device?.serial != nil { connection = .booting }
                else { connection = .offline }
                event = launch.health.observe(connection)
                launches[name] = launch
            }
            guard let event else { continue }
            let text: String
            switch event {
            case let .timeout(state, seconds):
                text = "启动超时（\(seconds) 秒）· \(state.detail)"
            case let .disconnected(state, seconds):
                text = "连接异常（\(seconds) 秒）· \(state.detail)"
            case let .exited(status, signal, duringBoot, seconds):
                let reason = signal ? "信号" : "退出码"
                text = "\(duringBoot ? "启动中止" : "模拟器异常退出") · 运行 \(seconds) 秒 · \(reason) \(status)"
            case .recovered:
                launchNotices[name] = nil
                continue
            }
            launchNotices[name] = LaunchNotice(text: name + " · " + text, log: launch.log)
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
                    Menu("\(names.count) 台异常") {
                        ForEach(names, id: \.self) { name in
                            Button(name) { m.selection = name }
                        }
                    }.fixedSize()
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
