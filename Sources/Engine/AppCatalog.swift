import CryptoKit
import Foundation

public final class AppCatalog: @unchecked Sendable {
    struct CachedRecord: Codable, Equatable {
        let package: String
        let fingerprint: String
        let title: String
        let iconFile: String?
    }

    public static let standard = AppCatalog(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("local.island.Android/AppCatalog", isDirectory: true)
    )

    public let directory: URL
    private let lock = NSLock()
    private var loaded = false
    private var records: [String: CachedRecord] = [:]

    public init(directory: URL) {
        self.directory = directory
    }

    private var indexURL: URL {
        directory.appendingPathComponent("index-v1.json")
    }

    private var iconsDirectory: URL {
        directory.appendingPathComponent("Icons", isDirectory: true)
    }

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([String: CachedRecord].self, from: data) else {
            return
        }
        records = decoded
    }

    private func saveIndexLocked() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private static func recordKey(deviceName: String, package: String) -> String {
        "\(deviceName)::\(package)"
    }

    public func cachedApp(deviceName: String, package: String, expectedFingerprint: String? = nil) -> InstalledApp? {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        let key = Self.recordKey(deviceName: deviceName, package: package)
        guard let record = records[key] else { return nil }
        if let expectedFingerprint, record.fingerprint != expectedFingerprint {
            return nil
        }
        var iconPath: String?
        if let iconFile = record.iconFile {
            let full = iconsDirectory.appendingPathComponent(iconFile)
            if FileManager.default.fileExists(atPath: full.path) {
                iconPath = full.path
            } else if expectedFingerprint != nil {
                // Re-extract if cached icon file was cleared externally.
                return nil
            }
        }
        return InstalledApp(package: package, title: record.title, iconPath: iconPath)
    }

    public func cachedApps(deviceName: String, packages: [String]) -> [String: InstalledApp] {
        var result = [String: InstalledApp]()
        for pkg in packages {
            if let hit = cachedApp(deviceName: deviceName, package: pkg) {
                result[pkg] = hit
            }
        }
        return result
    }

    @discardableResult
    public func store(deviceName: String, package: String, fingerprint: String,
                      title: String?, iconPNG: Data?) -> InstalledApp {
        let fm = FileManager.default
        var savedIconFile: String?
        var savedIconPath: String?
        if let iconPNG, MediaCapture.validatePNG(iconPNG) {
            let digest = SHA256.hash(data: iconPNG).prefix(16).map { String(format: "%02x", $0) }.joined()
            let fileName = "\(digest).png"
            try? fm.createDirectory(at: iconsDirectory, withIntermediateDirectories: true)
            let dest = iconsDirectory.appendingPathComponent(fileName)
            if !fm.fileExists(atPath: dest.path) {
                try? iconPNG.write(to: dest, options: .atomic)
            }
            if fm.fileExists(atPath: dest.path) {
                savedIconFile = fileName
                savedIconPath = dest.path
            }
        }

        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle = cleanTitle.isEmpty ? package : cleanTitle
        let key = Self.recordKey(deviceName: deviceName, package: package)
        let record = CachedRecord(package: package, fingerprint: fingerprint,
                                  title: resolvedTitle, iconFile: savedIconFile)

        lock.lock()
        ensureLoadedLocked()
        if records[key] != record {
            records[key] = record
            saveIndexLocked()
        }
        lock.unlock()

        return InstalledApp(package: package, title: resolvedTitle, iconPath: savedIconPath)
    }
}

extension Android {
    struct PackageRemoteLayout: Equatable {
        let package: String
        let paths: [String]
        let fingerprint: String
    }

    static func parseRemotePackageProbe(_ output: String) -> [String: PackageRemoteLayout] {
        var result = [String: PackageRemoteLayout]()
        var currentPkg: String?
        var pathLines = [String]()
        var statTag = ""

        func flush() {
            guard let pkg = currentPkg else { return }
            if let validPaths = try? apkPaths(pathLines.joined(separator: "\n")) {
                let fp = validPaths.joined(separator: "|") + "::" + statTag
                result[pkg] = PackageRemoteLayout(package: pkg, paths: validPaths, fingerprint: fp)
            }
            currentPkg = nil
            pathLines.removeAll(keepingCapacity: true)
            statTag = ""
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("===PKG:") {
                flush()
                currentPkg = String(line.dropFirst("===PKG:".count))
            } else if line.hasPrefix("===STAT:") {
                statTag = String(line.dropFirst("===STAT:".count))
            } else if line.hasPrefix("package:") {
                pathLines.append(line)
            }
        }
        flush()
        return result
    }

    static func selectRelevantAPKPaths(_ paths: [String]) -> [String] {
        guard !paths.isEmpty else { return [] }
        if paths.count == 1 { return paths }
        var selected = [String]()
        for path in paths {
            let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
            if name == "base.apk" {
                selected.insert(path, at: 0)
            } else if name.hasPrefix("split_config.") && (
                name.contains("dpi") || name.contains("zh") || name.contains("en") || name.contains("master")
            ) {
                selected.append(path)
            }
        }
        if selected.isEmpty { selected.append(paths[0]) }
        return Array(selected.prefix(8))
    }

    public func installedApps(for packages: [String], on device: Device,
                              catalog: AppCatalog = .standard) throws -> [String: InstalledApp] {
        guard device.ready, !device.conflict else {
            throw Issue("设备未就绪，请刷新后重试。")
        }
        let validPackages = packages.filter(Self.safePackage)
        if validPackages.isEmpty { return [:] }

        let target = try verified(device)
        let listLiteral = validPackages.joined(separator: " ")
        let probeScript = "for p in \(listLiteral); do echo \"===PKG:$p\"; paths=$(pm path \"$p\" 2>/dev/null || true); printf '%s\\n' \"$paths\"; base=$(printf '%s\\n' \"$paths\" | head -n 1); base=${base#package:}; if [ -n \"$base\" ]; then stat -c \"===STAT:%Y:%s\" \"$base\" 2>/dev/null || true; fi; done"
        let probeOutput = try adb(target + ["shell", probeScript], timeout: 25)
        let layouts = Self.parseRemotePackageProbe(probeOutput)

        var resolved = [String: InstalledApp]()
        let fm = FileManager.default

        for pkg in validPackages {
            guard let layout = layouts[pkg] else {
                if let cached = catalog.cachedApp(deviceName: device.name, package: pkg) {
                    resolved[pkg] = cached
                } else {
                    resolved[pkg] = InstalledApp(package: pkg, title: pkg, iconPath: nil)
                }
                continue
            }

            if let hit = catalog.cachedApp(deviceName: device.name, package: pkg,
                                           expectedFingerprint: layout.fingerprint) {
                resolved[pkg] = hit
                continue
            }

            let pullTargets = Self.selectRelevantAPKPaths(layout.paths)
            let tempDir = fm.temporaryDirectory.appendingPathComponent("island-apk-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: tempDir) }

            var localAPKs = [URL]()
            for (index, remotePath) in pullTargets.enumerated() {
                let dest = tempDir.appendingPathComponent("part-\(index).apk")
                if (try? adb(target + ["pull", remotePath, dest.path], timeout: 90)) != nil,
                   fm.fileExists(atPath: dest.path) {
                    localAPKs.append(dest)
                }
            }

            if localAPKs.isEmpty {
                resolved[pkg] = catalog.cachedApp(deviceName: device.name, package: pkg)
                    ?? InstalledApp(package: pkg, title: pkg, iconPath: nil)
                continue
            }

            let extracted = APKMetadata.extract(from: localAPKs)
            resolved[pkg] = catalog.store(
                deviceName: device.name,
                package: pkg,
                fingerprint: layout.fingerprint,
                title: extracted.title,
                iconPNG: extracted.iconPNG
            )
        }
        return resolved
    }
}
