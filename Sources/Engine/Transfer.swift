import Foundation

extension Android {
    static func apkPaths(_ reply: String) throws -> [String] {
        let paths = reply.split(whereSeparator: \.isNewline).map(String.init)
        guard !paths.isEmpty, paths.allSatisfy({ line in
            line.hasPrefix("package:/data/app/") && line.hasSuffix(".apk") && !line.contains("/../")
        }) else { throw Issue("未找到可读取的标准 APK 文件。") }
        return paths.map { String($0.dropFirst(8)) }
    }

    public func installCopy(_ package: String, from source: Device, to destination: Device) throws {
        guard source.name != destination.name, Self.safePackage(package),
              try packages(on: source).contains(package), destination.ready else { throw Issue("请核对应用和目标设备。") }
        let sourceTarget = try verified(source)
        let paths = try Self.apkPaths(adb(sourceTarget + ["shell", "pm", "path", package]))
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        var files = [String]()
        for (i, path) in paths.enumerated() {
            let local = folder.appendingPathComponent("part-\(i).apk").path
            _ = try adb(sourceTarget + ["pull", path, local], timeout: 180)
            files.append(local)
        }
        let target = try verified(destination)
        let installed = try adb(target + ["shell", "pm", "list", "packages", package])
        guard !installed.split(whereSeparator: \.isNewline).contains("package:" + package) else {
            throw Issue("目标设备已安装此应用，已跳过，未覆盖原应用。")
        }
        let result = try adb(target + [files.count == 1 ? "install" : "install-multiple"] + files, timeout: 240)
        guard result.contains("Success") else { throw Issue("无法确认安装结果，请刷新目标设备。") }
        if autoAnglePackages.contains(package) { try configureAfterInstall(on: destination) }
    }
}
