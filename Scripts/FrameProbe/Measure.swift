import Foundation
@testable import Engine

// Run only against the dedicated Perf41 AVD with the probe in focus.
let sdk = Android(root: Android.standard)
let device = Device(name: "Perf41", serial: "emulator-5580", ready: true)
func now() -> Double { ProcessInfo.processInfo.systemUptime }

func measure() throws {
    var guest = try sdk.guestSample(device, readVolume: false)
    guard guest.app == "dev.island.frameprobe", !sdk.hasOverrides(device) else {
        throw Issue("请在独立 Perf41 实例前台运行 Frame Probe，先解除已有策略。")
    }
    var tracker = EnergyTracker()
    defer { _ = try? sdk.adjustBackground(device) }
    for state in [PlayerVisibility.foreground, .visible, .covered, .minimized, .foreground] {
        let start = now()
        let duration = state == .foreground ? 4.0 : (state == .visible ? 8.0 : 12.0)
        var previousRate: Int?
        while now() - start < duration {
            guard guest.app == "dev.island.frameprobe" else { throw Issue("测试应用失去焦点。") }
            let stable = tracker.update(state, now: now())
            let rate = tracker.dynamicRate(guest: guest, now: now())
            let request = now()
            let note = try sdk.adjustBackground(device, guest: guest, fps: rate)
            if previousRate != rate {
                print("change", state.rawValue, stable.target, rate, Int((now()-request)*1000), note)
                previousRate = rate
            }
            usleep(350000)
            guest = try sdk.guestSample(device, readVolume: false, previous: guest)
            let times = guest.frames?.timestamps.suffix(5) ?? []
            let recent = times.count == 5 && times.last! > times.first! ? 4e9 / Double(times.last! - times.first!) : 0
            print("sample", state.rawValue, rate, Int((now()-start)*1000),
                  Int(guest.frames?.fps.rounded() ?? 0), Int(recent.rounded()))
        }
    }
    guard !sdk.hasOverrides(device) else { throw Issue("未恢复前台策略。") }
}

do { try measure() }
catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
