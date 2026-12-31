import Foundation

struct GameRule: Codable {
    let package: String
    let minCode, maxCode: Int?
    let image: String
    let driver: GameDriver
    let cores, memoryMB, refreshHz: Int
    let scene: String

    var valid: Bool {
        var profile = Profile()
        profile.cores = cores
        profile.memory = memoryMB
        profile.refresh = refreshHz
        return profile.validation == nil && (minCode ?? 0) >= 0 && (minCode ?? 0) <= (maxCode ?? Int.max)
            && package.range(of: #"^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+\z"#, options: .regularExpression) != nil
            && [Android.aospImage, Android.googleImage].contains(image)
            && (1...120).contains(scene.trimmingCharacters(in: .whitespacesAndNewlines).count)
            && scene.rangeOfCharacter(from: .controlCharacters) == nil
    }

    func matches(_ pkg: String, code: Int?, image actual: String?) -> Bool {
        guard pkg == package, image == actual else { return false }
        guard let code else { return minCode == nil && maxCode == nil }
        return ((minCode ?? 0)...(maxCode ?? Int.max)).contains(code)
    }

    var summary: String {
        let versions = minCode == nil && maxCode == nil ? "不限版本码" :
            "版本码 \(minCode ?? 0)–\(maxCode.map(String.init) ?? "不限")"
        return "\(versions) · \(driver.label) · \(cores) 核 · \(memoryMB) MB · \(refreshHz) Hz\n建议验证场景 · \(scene)"
    }
}

public struct Compatibility {
    public static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Island/compatibility.json")
    public let environment: String
    public let note: String
    let rule: GameRule?
    public var driver: GameDriver? { rule?.driver }

    // Trial baselines, never installed as automatic driver overrides.
    static let builtins = [Android.aospImage, Android.googleImage].flatMap { image in
        [GameRule(package: "org.supertuxkart.stk", minCode: nil, maxCode: nil, image: image,
                  driver: .native, cores: 4, memoryMB: 2048, refreshHz: 60, scene: "首场比赛、赛道纹理与返回菜单"),
         GameRule(package: "com.example.astcgame", minCode: nil, maxCode: nil, image: image,
                  driver: .angle, cores: 4, memoryMB: 2048, refreshHz: 60, scene: "ASTC 示例应用的启动画面与纹理加载")]
    }

    init(package: String, dump: String, path: String?, file: URL = Compatibility.file) {
        let image = path?.split(separator: "/").joined(separator: ";")
        let code = dump.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("versionCode=") }
            .flatMap { Int($0.dropFirst("versionCode=".count)) }
        environment = "版本码 \(code.map(String.init) ?? "未知") · " + (image == Android.googleImage
            ? "Android 15 Google APIs" : image == Android.aospImage ? "Android 15 AOSP" : "未识别镜像")
        var rules = [GameRule]()
        var warning = ""
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let decoded = try JSONDecoder().decode([GameRule].self, from: Data(contentsOf: file))
                guard decoded.allSatisfy(\.valid) else { throw Issue("无效规则") }
                rules = decoded
            } catch { warning = "compatibility.json 无效，已忽略本地配置。\n" }
        }
        let local = rules.first { $0.matches(package, code: code, image: image) }
        rule = local ?? Self.builtins.first { $0.matches(package, code: code, image: image) }
        let source = local == nil ? "内置试用建议（未经实机验证）" : "本地建议"
        note = warning + (rule.map { source + "\n" + $0.summary } ?? "暂无匹配建议，保留当前驱动。")
    }
}

extension Android {
    public func compatibility(_ package: String, on device: Device) throws -> Compatibility {
        guard package.range(of: #"^[a-zA-Z0-9_.]+\z"#, options: .regularExpression) != nil,
              try packages(on: device).contains(package) else { throw Issue("无法确认应用包名。") }
        let target = try verified(device)
        let dump = try? adb(target + ["shell", "dumpsys", "package", package])
        let store = AVDStore.standard
        let path = try? store.values(store.directory(device.name).appendingPathComponent("config.ini"))["image.sysdir.1"]
        return Compatibility(package: package, dump: dump ?? "", path: path)
    }
}
