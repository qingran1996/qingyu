import Foundation
@testable import Engine

// Dedicated test AVDs only. Interleave control and limited phases on the same devices.
let sdk = Android(root: Android.standard)
let devices = [Device(name: "Perf42A", serial: "emulator-5580", ready: true),
               Device(name: "Perf42B", serial: "emulator-5582", ready: true)]
let package = "dev.island.frameprobe"
func clockSeconds() -> Double { ProcessInfo.processInfo.systemUptime }

func run() throws {
    var guests = try devices.map { try sdk.guestSample($0, readVolume: false) }
    guard guests.allSatisfy({ $0.app == package }), !devices.contains(where: sdk.hasOverrides) else {
        throw Issue("需要两台独立测试实例在前台运行 Frame Probe，且无待恢复策略。")
    }
    defer { for device in devices { _ = try? sdk.adjustBackground(device) } }
    for (phase, rates) in [[0,0], [0,15], [15,0], [0,0]].enumerated() {
        let start = clockSeconds()
        let errors = NSLock()
        var failures = [String]()
        DispatchQueue.concurrentPerform(iterations: devices.count) { i in
            do {
                let note = try sdk.adjustBackground(devices[i], guest: guests[i], fps: rates[i])
                print("policy", phase, devices[i].name, rates[i], Int(1000 * (clockSeconds()-start)), note)
            } catch { errors.withLock { failures.append(error.localizedDescription) } }
        }
        guard failures.isEmpty else { throw Issue(failures.joined(separator: " / ")) }
        for i in devices.indices {
            guard sdk.hasOverrides(devices[i]) == (rates[i] != 0) else { throw Issue("策略状态不匹配") }
        }
        // Let the three-second frame history roll over before the steady-state measurements.
        Thread.sleep(forTimeInterval: 3.5)
        func hosts() throws -> [HostSample] {
            try devices.map {
                guard let host = sdk.hostSample($0, gpu: nil) else { throw Issue("无法读取进程") }
                return host
            }
        }
        var last = try hosts()
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.85)
            let current = try hosts()
            for i in devices.indices {
                let d = devices[i]
                let g = try sdk.guestSample(d, readVolume: false, previous: guests[i])
                guard g.app == package, let f = g.frames, let cpu = current[i].cpu(since: last[i]) else {
                    throw Issue("应用、帧时间或进程采样无效")
                }
                print("sample", phase, d.name, rates[i], f.fps, f.p95, cpu, current[i].memory * 1024)
                guests[i] = g.historySample
            }
            last = current
        }
    }
}

do { try run() }
catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
