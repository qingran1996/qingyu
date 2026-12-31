import Foundation
import ClipboardRPC

// EmulatorController uses an uncompressed unary gRPC frame containing ClipData.text (field 1).
enum ClipboardFrame {
    static let limit = 1024 * 1024
    static let invalid = Issue("剪贴板响应无效或超过 1 MiB。")

    static func request(_ text: String?) throws -> [UInt8] {
        guard let text else { return [0, 0, 0, 0, 0] }
        var size = text.utf8.count
        guard size > 0, size <= limit else { throw Issue("请选择非空纯文本，大小不能超过 1 MiB。") }
        var payload: [UInt8] = [10]
        while size >= 128 {
            payload.append(UInt8(size & 127) | 128)
            size >>= 7
        }
        payload.append(UInt8(size))
        payload.append(contentsOf: text.utf8)
        return [0] + withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Array($0) } + payload
    }

    static func decode(_ bytes: [UInt8]) throws -> String {
        guard bytes.count >= 5, bytes[0] == 0,
              bytes[1..<5].reduce(0, { $0 * 256 + Int($1) }) == bytes.count - 5 else { throw invalid }
        if bytes.count == 5 { return "" }
        guard bytes[5] == 10 else { throw invalid }
        var size = 0
        for i in 0..<3 {
            guard bytes.count > 6 + i else { throw invalid }
            let b = bytes[6 + i]
            size |= Int(b & 127) << (7 * i)
            if b < 128 {
                let start = 7 + i
                guard size <= limit, size == bytes.count - start,
                      let text = String(bytes: bytes[start...], encoding: .utf8) else { throw invalid }
                return text
            }
        }
        throw invalid
    }
}

struct ClipboardEndpoint {
    static func port(for console: Int) -> Int { 8554 + (console - 5560) / 2 }
    let port: UInt16
    private let token: String

    init(device: Device, info: [String: String]) throws {
        guard let serial = device.serial, let console = Int(serial.dropFirst("emulator-".count)),
              serial == "emulator-\(console)", (5560...5584).contains(console), console.isMultiple(of: 2),
              info["port.serial"] == String(console), (info["avd.name"] ?? info["avd.id"]) == device.name,
              let raw = info["grpc.port"], let value = UInt16(raw), value == Self.port(for: console),
              let key = info["grpc.token"], (1...4000).contains(key.utf8.count),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Issue("无法确认设备的剪贴板端口或认证信息，请检查设置后重启该设备。")
        }
        port = value
        token = key
    }

    func transfer(_ text: String?) throws -> String {
        let request = try ClipboardFrame.request(text)
        let capacity = ClipboardFrame.limit + 9
        var reply = [UInt8](repeating: 0, count: capacity)
        let count = clipboard_call(port, token, text == nil ? 0 : 1, request, request.count, &reply, capacity)
        guard count >= 0 else { throw Issue("剪贴板服务不可用，请检查模拟器版本、端口占用和设备启动状态。") }
        let result = try ClipboardFrame.decode(Array(reply.prefix(Int(count))))
        guard text == nil ? !result.isEmpty : count == 5 else {
            throw Issue("未收到有效文本或写入确认，Mac 剪贴板未更改。")
        }
        return result
    }
}

extension Android {
    public func transferClipboard(_ text: String?, on device: Device) throws -> String {
        guard device.ready else { throw Issue("请等待设备就绪。") }
        _ = try verified(device)
        let store = AVDStore.standard
        let lock = try store.directory(device.name).appendingPathComponent("hardware-qemu.ini.lock")
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/TemporaryItems/avd/running")
        guard let raw = try? String(contentsOf: lock, encoding: .utf8),
              let pid = Int32(raw.prefix(while: \.isNumber)), pid > 1, kill(pid, 0) == 0,
              let info = (try? store.values(base.appendingPathComponent("pid_\(pid).ini"))) ??
                         (try? store.values(base.appendingPathComponent("pid_\(pid)_info.ini"))) else {
            throw Issue("未发现剪贴板服务，请在设备设置中启用剪贴板传输并重启设备。")
        }
        let endpoint = try ClipboardEndpoint(device: device, info: info)
        // Confirm that the listener still belongs to this AVD before sending any text or token.
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        check.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP@127.0.0.1:\(endpoint.port)", "-sTCP:LISTEN"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else { throw Issue("无法核对剪贴板服务所属进程，已取消传输。") }
        return try endpoint.transfer(text)
    }
}
