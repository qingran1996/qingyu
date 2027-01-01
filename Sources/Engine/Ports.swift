import Foundation

// An emulator uses two consecutive ports. Never infer that an ADB connection
// belongs to the console just because their port numbers are adjacent.
enum Ports {
    static let lock = NSLock()
    static var launches = [Int: Process]()

    static func select(occupied: Set<Int>) throws -> Int {
        for port in stride(from: 5560, through: 5584, by: 2) {
            if !occupied.contains(port) && !occupied.contains(port + 1) { return port }
        }
        throw Issue("没有空闲的模拟器端口对（5560–5585）。")
    }

    static func start(_ make: (Int) throws -> Process) throws -> Process {
        lock.lock()
        defer { lock.unlock() }
        launches = launches.filter { $0.value.isRunning }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        probe.arguments = ["-nP", "-iTCP:5560-5585", "-Fpn"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        guard [0, 1].contains(probe.terminationStatus) else { throw Issue("无法检查模拟器端口。") }
        var occupied = Set(launches.keys)
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.first == "n" {
            for address in line.components(separatedBy: "->") {
                if let field = address.split(separator: ":").last, let port = Int(field) { occupied.insert(port) }
            }
        }
        let port = try select(occupied: occupied)
        let process = try make(port)
        try process.run()
        launches[port] = process
        return process
    }
}
