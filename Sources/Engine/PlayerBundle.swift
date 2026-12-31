import Foundation

// The SDK launcher expects qemu/darwin-aarch64 under its own directory.
// Give that executable its own macOS bundle without editing the installed SDK.
struct PlayerBundle {
    let sdk: URL
    let icon: URL
    let cache: URL
    private let fm = FileManager.default

    static func launcher(for sdk: URL) -> URL? {
        guard let icon = Bundle.main.url(forResource: "Player", withExtension: "icns"),
              let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return try? PlayerBundle(sdk: sdk, icon: icon, cache: cache.appendingPathComponent("local.island.Android/Players")).prepare()
    }

    func prepare() throws -> URL {
        let source = sdk.appendingPathComponent("emulator")
        let name = "qemu-system-aarch64"
        let launcher = source.appendingPathComponent("emulator")
        let machine = source.appendingPathComponent("qemu/darwin-aarch64/" + name)
        guard fm.isExecutableFile(atPath: machine.path), fm.isExecutableFile(atPath: launcher.path) else {
            throw Issue("未找到 ARM64 模拟器。")
        }
        // Rebuild on SDK/app updates. Publish only a complete layout and never
        // replace an executable that's already running in a different instance.
        let key = try [launcher, machine, icon].map { file -> String in
            let a = try fm.attributesOfItem(atPath: file.path)
            let inode = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let time = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(inode)-\(Int(time))"
        }.joined(separator: "_")
        let root = cache.appendingPathComponent("v1-" + key)
        let output = root.appendingPathComponent("emulator/emulator")
        if fm.isExecutableFile(atPath: output.path),
           fm.isExecutableFile(atPath: root.appendingPathComponent("emulator/qemu/darwin-aarch64/" + name).path) { return output }

        let stage = cache.appendingPathComponent(UUID().uuidString)
        let runtime = stage.appendingPathComponent("emulator")
        let bundle = runtime.appendingPathComponent("青屿模拟器.app")
        let contents = bundle.appendingPathComponent("Contents")
        let bin = contents.appendingPathComponent("MacOS")
        let resources = contents.appendingPathComponent("Resources")
        let qemu = runtime.appendingPathComponent("qemu")
        defer { try? fm.removeItem(at: stage) }
        for dir in [bin, resources, qemu] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try fm.copyItem(at: launcher, to: runtime.appendingPathComponent("emulator"))
        try fm.copyItem(at: machine, to: bin.appendingPathComponent(name))
        try fm.copyItem(at: icon, to: resources.appendingPathComponent("Player.icns"))
        for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            guard !["emulator", "qemu", "_CodeSignature", "青屿模拟器.app"].contains(file.lastPathComponent) else { continue }
            try fm.createSymbolicLink(at: runtime.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
        }
        try fm.createSymbolicLink(atPath: qemu.appendingPathComponent("darwin-aarch64").path,
                                  withDestinationPath: "../青屿模拟器.app/Contents/MacOS")
        let info = ["CFBundleIdentifier": "local.island.Android.Player", "CFBundleName": "青屿模拟器",
                    "CFBundlePackageType": "APPL", "CFBundleExecutable": name, "CFBundleIconFile": "Player.icns",
                    "CFBundleVersion": "1", "NSHighResolutionCapable": true] as [String: Any]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        do { try fm.moveItem(at: stage, to: root) }
        catch { if !fm.isExecutableFile(atPath: output.path) { throw error } }
        return output
    }
}
