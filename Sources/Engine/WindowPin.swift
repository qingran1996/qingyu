import Foundation

public enum WindowPin {
    // AXPress toggles, so only retry the read. A second press could undo a delayed change.
    public static func set(_ requested: Bool, read: () -> Int?, press: () throws -> Void,
                           retryDelay: () -> Void) throws {
        guard let state = read(), state == 0 || state == 1 else {
            throw Issue("无法读取模拟器原生置顶状态，未操作开关。")
        }
        let desired = requested ? 1 : 0
        guard state != desired else { return }
        try press()
        for _ in 0..<5 {
            retryDelay()
            if read() == desired { return }
        }
        throw Issue("无法确认置顶状态，请检查模拟器的 Emulator always on top 开关。")
    }
}
