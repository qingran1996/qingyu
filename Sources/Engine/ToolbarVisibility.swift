import Foundation

// Each player watches only its own AVD. A response from a prior launch is not confirmation.
struct ToolbarVisibility {
    let directory: URL

    init(avd: URL) {
        directory = avd.appendingPathComponent(".island-toolbar", isDirectory: true)
    }

    func prepare() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw Issue("工具栏设置目录无效。")
        }
    }

    private var preference: URL { directory.appendingPathComponent("visibility") }
    var hidden: Bool { (try? String(contentsOf: preference, encoding: .utf8)) != "visible" }

    func setHidden(_ hidden: Bool, pid: Int32?) throws -> Bool {
        try prepare()
        let state = hidden ? "hidden" : "visible"
        try Data(state.utf8).write(to: preference, options: .atomic)
        guard let pid else { return false }
        let reply = directory.appendingPathComponent("state.tmp")
        for _ in 0..<20 {
            if (try? String(contentsOf: reply, encoding: .utf8)) == "\(pid) \(state)" { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    func configure(_ process: Process, name: String, port: Int) throws {
        try prepare()
        var env = process.environment ?? ProcessInfo.processInfo.environment
        env["ISLAND_TOOLBAR_DIR"] = directory.path
        env["ISLAND_AVD_NAME"] = name
        env["ISLAND_SERIAL"] = "emulator-\(port)"
        env["QT_QPA_GENERIC_PLUGINS"] = "islandtoolbar"
        process.environment = env
    }

    static func plugin(sdk: URL, bundle: Bundle = .main) -> URL? {
        let fm = FileManager.default
        guard let file = bundle.builtInPlugInsURL?.appendingPathComponent("generic/libIslandToolbar.dylib"),
              fm.isReadableFile(atPath: file.path),
              ["Core", "Gui", "Widgets"].allSatisfy({
                  fm.isReadableFile(atPath: sdk.appendingPathComponent("emulator/lib64/qt/lib/libQt6\($0)AndroidEmu.6.5.3.dylib").path)
              }) else { return nil }
        return file
    }
}

extension Android {
    public func toolbarHidden(for device: Device) -> Bool {
        guard let avd = try? AVDStore.standard.directory(device.name) else { return false }
        return ToolbarVisibility(avd: avd).hidden
    }

    public func setToolbarHidden(_ hidden: Bool, for device: Device) throws -> Bool {
        guard !device.conflict, Self.valid(device.name) else { throw Issue("设备身份不明确。") }
        guard !hidden || ToolbarVisibility.plugin(sdk: root) != nil else {
            throw Issue("当前应用或 SDK 未配备匹配的工具栏插件，请使用配备工具栏插件的开发版和兼容的 Android Emulator。")
        }
        let control = ToolbarVisibility(avd: try AVDStore.standard.directory(device.name))
        return try control.setHidden(hidden, pid: hostSample(device, gpu: nil)?.pid)
    }
}
