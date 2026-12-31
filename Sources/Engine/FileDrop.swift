import Foundation

public struct FileDrop: Identifiable {
    public let id = UUID()
    public let device: Device
    public let files: [URL]
    public var folder: String { "/sdcard/Download/Island-" + id.uuidString.prefix(12) }
    public var installations: Int { files.filter(Self.isAPK).count }
    public var transfers: Int { files.count - installations }

    public static func isAPK(_ file: URL) -> Bool { file.pathExtension.lowercased() == "apk" }

    public init(files: [URL], device: Device) throws {
        guard device.ready, !device.conflict, device.serial != nil else { throw Issue("请先选择已就绪的设备。") }
        guard !files.isEmpty else { throw Issue("请拖入本机文件。") }
        self.device = device
        self.files = files
    }

    func validate() throws {
        var names = Set<String>()
        for file in files {
            let name = file.lastPathComponent
            guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost",
                  !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  FileManager.default.isReadableFile(atPath: file.path) else {
                throw Issue("仅支持可读的本机普通文件，无法处理「\(name)」。")
            }
            guard names.insert(name.lowercased()).inserted else {
                throw Issue("本批次存在同名文件「\(name)」，请分批拖入。")
            }
        }
    }
}

extension Android {
    public func receive(_ drop: FileDrop) throws {
        try drop.validate()
        var created = false
        for (index, file) in drop.files.enumerated() {
            do {
                if FileDrop.isAPK(file) {
                    try perform(.install(file), on: drop.device)
                } else {
                    let target = try verified(drop.device)
                    // Only the generated directory goes through the Android shell.
                    if !created {
                        _ = try adb(target + ["shell", "mkdir", "-p", "/sdcard/Download"])
                        _ = try adb(target + ["shell", "mkdir", drop.folder])
                        created = true
                    }
                    _ = try adb(target + ["push", file.path, drop.folder + "/"], timeout: 300)
                }
            } catch {
                let location = created ? "\n下载目录 \(drop.folder)" : ""
                throw Issue("已完成 \(index)/\(drop.files.count)，已停止后续操作。\n\(file.lastPathComponent) · \(error.localizedDescription)\(location)")
            }
        }
    }
}
