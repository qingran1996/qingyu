import XCTest
import AppKit
@testable import Engine

final class CompatibilityTests: XCTestCase {
    let path = "system-images/android-35/default/arm64-v8a/"
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
    func match(_ dump: String, _ pkg: String = "com.example.astcgame") -> Compatibility {
        Compatibility(package: pkg, dump: dump, path: path, file: file)
    }

    func testExactPackageAndImage() {
        XCTAssertEqual(match("").driver, .angle)
        XCTAssertNil(match("", "com.example.astcgame.plus").driver)
        for image in [nil, "system-images/android-34/default/arm64-v8a/"] {
            XCTAssertNil(Compatibility(package: "com.example.astcgame", dump: "", path: image, file: file).driver)
        }
    }

    func testVersionBoundariesAndFallback() throws {
        let rule = GameRule(package: "com.example.astcgame", minCode: 12, maxCode: 15, image: Android.aospImage,
                            driver: .native, cores: 4, memoryMB: 2048, refreshHz: 30, scene: "首屏")
        try JSONEncoder().encode([rule]).write(to: file)
        for code in [12, 15] { XCTAssertEqual(match(" versionCode=\(code) minSdk=29").driver, .native) }
        for dump in ["", "versionCode=11", "versionCode=16"] { XCTAssertEqual(match(dump).driver, .angle) }
    }

    func testInvalidLibraryKeepsBuiltins() throws {
        for data in ["[", #"[{"package":"com.example.astcgame","minCode":3,"maxCode":1,"image":"system-images;android-35;default;arm64-v8a","driver":"native","cores":4,"memoryMB":2048,"refreshHz":60,"scene":"test"}]"#] {
            try Data(data.utf8).write(to: file)
            XCTAssertTrue(match("").note.contains("无效"))
            XCTAssertEqual(match("").driver, .angle)
        }
    }

    func testGraphicsErrorsAndRedaction() {
        var scan = GraphicsDiagnostics()
        scan.scan("""
        I/G( 1): binary shader cache exist
        E/G( 1): shader compilation failed
        E/G( 1): shader compilation failed
        E/G( 1): GL_INVALID_ENUM unsupported ASTC texture
        E/G( 1): VK_ERROR_DEVICE_LOST
        E/G( 1): fatal exception token=a
        """)
        XCTAssertEqual(Set(scan.categories), ["着色器", "OpenGL ES", "ASTC 纹理", "Vulkan", "GPU 渲染"])
        XCTAssertEqual(scan.evidence.count, 3)
    }

    func testCrashOwnershipAndMissingCapabilities() {
        let logs = "Process: com.demo.extra, PID: 4\n>>> com.demo:gpu <<<"
        XCTAssertEqual(GraphicsDiagnostics.crash(logs, package: "com.demo"), ["历史闪退（Native）"])
        let caps = GraphicsDiagnostics.capabilities("196610", features: "", display: "")
        XCTAssertTrue(caps.contains("3.2"))
        XCTAssertTrue(caps.contains("Vulkan 未确认"))
        XCTAssertTrue(caps.contains("ASTC 未确认"))
    }

    func testOnlyConsecutiveDarkForegroundFramesTriggerWarning() throws {
        func png(_ level: UInt8) throws -> Data {
            let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(image.bitmapData).update(repeating: level, count: image.bytesPerRow * 48)
            return try XCTUnwrap(image.representation(using: .png, properties: [:]))
        }
        let black = try png(0), white = try png(255)
        XCTAssertEqual(GraphicsDiagnostics.dark(white), false)
        XCTAssertEqual(GraphicsDiagnostics.dark(black), true)
        XCTAssertNil(GraphicsDiagnostics.dark(Data()))
        XCTAssertFalse(GraphicsDiagnostics.screen(foreground: { false }, capture: { XCTFail(); return black }).contains("疑似"))
        var frames = [black, white]
        XCTAssertFalse(GraphicsDiagnostics.screen(foreground: { true }, capture: { frames.removeFirst() }).contains("疑似"))
        XCTAssertTrue(GraphicsDiagnostics.screen(foreground: { true }, capture: { black }).contains("疑似"))
    }
}
