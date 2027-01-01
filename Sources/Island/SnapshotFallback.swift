import Engine
import SwiftUI

extension Model {
    func completeSnapshotCheck(_ attempt: SnapshotAttempt, device: String) {
        switch attempt.outcome() {
        case .loaded:
            Task.detached(priority: .utility) { attempt.discardTemporaryCopy() }
        case .failed(let reason, _):
            launchNotices[device] = LaunchNotice(
                text: "\(device) · 「\(attempt.name)」\(reason)，模拟器已自行冷启动",
                log: attempt.log, backup: attempt.backup)
        case .unknown:
            launchNotices[device] = LaunchNotice(
                text: "\(device) · 已就绪，未能确认「\(attempt.name)」是否加载，已保留副本",
                log: attempt.log, backup: attempt.backup)
        }
    }

    func startSnapshotFallback(_ d: Device, profile: Profile, attempt: SnapshotAttempt, reason: String) {
        let name = d.name
        guard let original = launches[name]?.process, !original.isRunning,
              launches[name]?.recovering == false else { return }
        launches[name]?.recovering = true
        launches[name]?.snapshot = nil
        let engine = launchEngine
        launchNotices[name] = LaunchNotice(text: "\(name) · 「\(attempt.name)」\(reason)，正在尝试一次冷启动",
                                           log: attempt.log, backup: attempt.backup)
        let job = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try engine.recoverSnapshotBoot(d, profile: profile)
        }
        launches[name]?.retry = Task {
            do {
                let process = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                guard launches[name]?.process === original else { return }
                let notice = launchNotices[name]
                track(process, on: d, profile: profile)
                launches[name]?.fallback = attempt
                launchNotices[name] = notice
            } catch {
                guard launches[name]?.process === original else { return }
                finishLaunch(name)
                launchNotices[name] = LaunchNotice(
                    text: "\(name) · \(reason)，冷启动未完成 · " + error.localizedDescription,
                    log: attempt.log, backup: attempt.backup)
            }
        }
    }
}
