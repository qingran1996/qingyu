import Foundation

struct ThreadReading: Codable {
    let id: UInt64
    let name: String
    let nanoseconds: UInt64
    let cpu: Double

    static func read(_ pid: Int32) -> [Self] {
        var ids = [UInt64](repeating: 0, count: 2048)
        let capacity = Int32(ids.count * MemoryLayout<UInt64>.stride)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &ids, capacity)
        guard bytes > 0 else { return [] }
        return ids.prefix(Int(bytes)/8).compactMap { id in
            var t = proc_threadinfo()
            let size = Int32(MemoryLayout.size(ofValue: t))
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, id, &t, size) == size else { return nil }
            let name = withUnsafeBytes(of: t.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return Self(id: id, name: name, nanoseconds: t.pth_user_time + t.pth_system_time,
                        cpu: Double(t.pth_cpu_usage) / 10)
        }.sorted { $0.cpu > $1.cpu }
    }
}

struct HostDetails: Codable {
    let threads: [ThreadReading]
    let faults, pageins, switches: Int32?
    let compressedMiB, swapMiB: Double?

    init(_ pid: Int32) {
        threads = ThreadReading.read(pid)
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: task))
        let ok = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size
        faults = ok ? task.pti_faults : nil
        pageins = ok ? task.pti_pageins : nil
        switches = ok ? task.pti_csw : nil

        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats)/4)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(port, HOST_VM_INFO64, $0, &count)
            }
        }
        compressedMiB = result == KERN_SUCCESS ? Double(stats.compressor_page_count) * Double(vm_page_size) / 1048576 : nil
        swapMiB = SystemReading.swapUsed()
    }
}

extension SamplingPolicy {
    public static func spike(cpu: Double?, elapsed: Double) -> Bool {
        (cpu ?? 0) > 200 && elapsed >= 60
    }
}

public enum Diagnostics {
    public static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Island/CPU", isDirectory: true)

    public static func saveGuest(_ guest: GuestSample?, in directory: URL) throws {
        struct Context: Encodable {
            let available: Bool
            let app: String?
            let fps, displayHz: Double?
            let availableMiB, totalMiB: Int?
        }
        let context = Context(available: guest != nil, app: guest?.app, fps: guest?.frames?.fps,
                              displayHz: guest?.frames?.displayHz, availableMiB: guest?.availableMiB,
                              totalMiB: guest.flatMap { $0.totalMemoryMB > 0 ? $0.totalMemoryMB : nil })
        try JSONEncoder().encode(context).write(to: directory.appendingPathComponent("guest.json"), options: .atomic)
    }

    public static func capture(_ host: HostSample, previous: HostSample?, cpu: Double,
                               device: String, destination: URL = folder) throws -> URL {
        let details = HostDetails(host.pid)
        guard Android.hostSample(pid: host.pid)?.start == host.start else { throw Issue("实例已退出或重启") }
        let directory = destination.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        struct Event: Encodable {
            let date: String
            let device: String
            let pid: Int32
            let ageSeconds, cpu, footprintGiB: Double
            let intervalSeconds, residentGiB: Double?
            let pressure: HostPressure?
            let details: HostDetails
        }
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let age = (Double(mach_absolute_time()) - Double(host.start)) * Double(scale.numer) / Double(scale.denom) / 1e9
        let event = Event(date: ISO8601DateFormatter().string(from: Date()), device: device, pid: host.pid,
                          ageSeconds: age, cpu: cpu, footprintGiB: host.memory,
                          intervalSeconds: previous.map { host.seconds - $0.seconds }, residentGiB: host.residentGiB,
                          pressure: host.pressure, details: details)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(event).write(to: directory.appendingPathComponent("event.json"), options: .atomic)
        do {
            let system = Android(root: URL(fileURLWithPath: "/usr/bin"))
            _ = try system.run("sample", [String(host.pid), "1", "10", "-file",
                                          directory.appendingPathComponent("stacks.txt").path], timeout: 8)
        } catch {
            try error.localizedDescription.write(to: directory.appendingPathComponent("sample-error.txt"),
                                                atomically: true, encoding: .utf8)
        }
        return directory
    }
}
