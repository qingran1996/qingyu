import Foundation

/// One retry budget per process and outage. Only a verified ready scan resets it.
public struct ADBRecovery {
    public static let limit = 3
    public private(set) var attempts = 0
    private var next: TimeInterval?
    private var armed = false
    public init() {}

    /// Rediscover the device before retrying. Sleep must not replenish an exhausted budget.
    public mutating func pauseForSleep() { next = nil }

    public mutating func shouldRetry(_ connection: LaunchHealth.Connection,
                                     now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        switch connection {
        case .ready:
            attempts = 0
            next = nil
            armed = true
        case .conflict:
            armed = false
            next = nil
        case .booting, .scanFailed:
            next = nil
        case .offline:
            guard armed, attempts < Self.limit else { return false }
            guard let deadline = next else { next = now + 10; return false }
            guard now >= deadline else { return false }
            attempts += 1
            next = now + (attempts == 1 ? 20 : 40)
            return true
        }
        return false
    }
}

/// Bound to the original launch arguments, never inferred from the order of ADB devices.
public struct EmulatorEndpoint: Sendable {
    public let name: String
    public let pid: Int32
    let port: Int
    public var serial: String { "emulator-\(port)" }

    public init?(name: String, pid: Int32, arguments: [String]) {
        guard pid > 1, Android.valid(name), arguments.count >= 4,
              arguments.prefix(3).elementsEqual(["-avd", name, "-port"]),
              let port = Int(arguments[3]), (5560...5584).contains(port), port.isMultiple(of: 2)
        else { return nil }
        self.name = name
        self.pid = pid
        self.port = port
    }

    func command(listing: String) -> [String]? {
        let lines = listing.split(whereSeparator: \.isNewline)
        guard lines.first == "List of devices attached" else { return nil }
        let rows = lines.dropFirst().map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        let matches = rows.filter { $0.first == serial }
        guard !rows.contains(where: { $0.first == "127.0.0.1:\(port+1)" || $0.first == "localhost:\(port+1)" }) else { return nil }
        if matches.isEmpty {
            // Preserve emulator-N naming and console access, unlike a generic TCP connection.
            return ["connect", "emu:\(port),\(port+1)"]
        }
        guard matches.count == 1, let row = matches.first, row.count >= 3, row[1] == "offline",
              let field = row.first(where: { $0.hasPrefix("transport_id:") }),
              let id = UInt64(field.dropFirst("transport_id:".count)), id > 0,
              rows.filter({ $0.contains(field) }).count == 1 else { return nil }
        return ["-t", String(id), "reconnect"]
    }

    func ownsListeners(_ output: String) -> Bool {
        let lines = Set(output.split(whereSeparator: \.isNewline).map(String.init))
        return lines.contains("p\(pid)") && lines.contains("n127.0.0.1:\(port)")
            && lines.contains("n127.0.0.1:\(port+1)")
    }

    public func ownsPorts() -> Bool {
        guard let dir = try? AVDStore.standard.directory(name),
              let lock = try? String(contentsOf: dir.appendingPathComponent("hardware-qemu.ini.lock"), encoding: .utf8),
              Int32(lock.prefix(while: \.isNumber)) == pid else { return false }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        probe.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP:\(port)-\(port+1)", "-sTCP:LISTEN", "-Fn"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        probe.standardError = FileHandle.nullDevice
        do { try probe.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        return probe.terminationStatus == 0 && ownsListeners(String(decoding: data, as: UTF8.self))
    }
}

extension Android {
    public func reconnect(_ endpoint: EmulatorEndpoint, process: Process) throws {
        guard process.isRunning, process.processIdentifier == endpoint.pid, endpoint.ownsPorts(),
              try avdName(endpoint.serial) == endpoint.name else { throw Issue("无法确认原模拟器进程和控制台身份。") }
        let listing = try adb(["devices", "-l"], timeout: 4)
        guard let command = endpoint.command(listing: listing) else { return }
        try Task.checkCancellation()
        guard process.isRunning, endpoint.ownsPorts() else { return }
        try Task.checkCancellation()
        _ = try adb(command, timeout: 5)
        // A successful command only schedules reconnection. The next full scan verifies the guest.
    }
}
