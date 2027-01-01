import Foundation

/// One value per launched process. Uptime excludes system sleep.
public struct LaunchHealth {
    public enum Connection: Equatable {
        case ready, offline, booting, conflict, scanFailed
    }

    public enum Event: Equatable {
        case timeout(Connection, seconds: Int)
        case disconnected(Connection, seconds: Int)
        case recovered
        case exited(status: Int32, signal: Bool, duringBoot: Bool, seconds: Int)
    }

    private let started: TimeInterval
    private var lostSince: TimeInterval?
    private var warned = false
    private var finished = false
    public private(set) var reachedReady = false

    public init(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        started = now
    }

    public mutating func pauseForSleep() { lostSince = nil }

    public mutating func observe(_ connection: Connection,
                                 now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Event? {
        guard !finished else { return nil }
        if connection == .ready {
            reachedReady = true
            lostSince = nil
            defer { warned = false }
            return warned ? .recovered : nil
        }
        guard !warned else { return nil }
        if reachedReady {
            let since = lostSince ?? now
            lostSince = since
            guard now - since >= 30 else { return nil }
            warned = true
            return .disconnected(connection, seconds: Int(now - since))
        }
        guard now - started >= 120 else { return nil }
        warned = true
        return .timeout(connection, seconds: Int(now - started))
    }

    public mutating func exit(status: Int32, signal: Bool, requested: Bool,
                              now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Event? {
        guard !finished else { return nil }
        finished = true
        guard !requested, signal || status != 0 || !reachedReady else { return nil }
        return .exited(status: status, signal: signal, duringBoot: !reachedReady,
                       seconds: Int(max(0, now - started)))
    }
}
