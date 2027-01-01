import XCTest
@testable import Engine

final class MediaCaptureTests: XCTestCase {
    private var root: URL!
    private var outputDir: URL!
    private var sdk: Android { Android(root: root) }

    private static var validPNG: Data {
        var data = Data([137, 80, 78, 71, 13, 10, 26, 10])
        data.append(contentsOf: [0, 0, 0, 13, 73, 72, 68, 82])
        data.append(contentsOf: Array(repeating: UInt8(0), count: 24))
        data.append(contentsOf: [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130])
        return data
    }

    private static var validMP4: Data {
        var data = Data([0, 0, 0, 24, 102, 116, 121, 112, 109, 112, 52, 50, 0, 0, 0, 0])
        data.append(contentsOf: Array(repeating: UInt8(0x41), count: 48))
        return data
    }

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("MediaSDK-" + UUID().uuidString, isDirectory: true)
        outputDir = fm.temporaryDirectory.appendingPathComponent("MediaOut-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try installMockADB()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: outputDir)
    }

    private func installMockADB() throws {
        let adbURL = root.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: adbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.validPNG.write(to: root.appendingPathComponent("sample.png"))
        try Self.validMP4.write(to: root.appendingPathComponent("sample.mp4"))

        let script = #"""
        #!/bin/bash
        set -eu
        cd "$ANDROID_HOME"
        serial="$2"
        case "$serial" in
          emulator-5560) avd="Island_1" ;;
          emulator-5562) avd="Island_2" ;;
          emulator-5564) avd="Island_10" ;;
          *) exit 2 ;;
        esac
        shift 2
        mkdir -p "guest/$avd"
        echo "[$avd] $*" >> adb_calls.log

        case "$*" in
          "emu avd name"|"shell getprop ro.boot.qemu.avd_name")
            if [[ -f "conflict_$avd" ]]; then echo "WrongDevice"; else echo "$avd"; fi
            ;;
          "exec-out screencap -p")
            if [[ -f "truncate_png" ]]; then
              head -c 12 sample.png
            else
              cat sample.png
            fi
            ;;
          "shell mkdir -p /sdcard/Movies")
            mkdir -p "guest/$avd/Movies"
            ;;
          "shell screenrecord "*)
            if [[ -f "fail_record_start" ]]; then
              echo "ERROR: unable to configure codec" >&2
              exit 1
            fi
            remote="${@: -1}"
            base="$(basename "$remote")"
            cp sample.mp4 "guest/$avd/$base"
            touch "guest/$avd/$base.running"
            trap 'rm -f "guest/$avd/$base.running"; exit 0' INT TERM
            while [[ -f "guest/$avd/$base.running" ]]; do
              sleep 0.05
            done
            ;;
          "shell pkill -SIGINT -f "*)
            token="$(echo "$*" | sed -n 's/.*island-rec-\([a-z0-9]*\).*/\1/p')"
            rm -f "guest/$avd/island-rec-${token}.mp4.running"
            ;;
          "shell for i in 1 2 3 4 5;"*)
            remote="$(echo "$*" | sed -n "s/.*ls -l '\([^']*\)'.*/\1/p")"
            base="$(basename "$remote")"
            if [[ -f "guest/$avd/$base" ]]; then
              ls -l "guest/$avd/$base"
            else
              echo "MISSING"
            fi
            ;;
          "pull "*)
            remote="$2"
            local_dst="$3"
            base="$(basename "$remote")"
            if [[ -f "fail_pull" ]]; then
              echo "adb: error: remote read failed" >&2
              exit 1
            fi
            if [[ -f "corrupt_mp4" ]]; then
              printf 'NOT_AN_MP4_FILE_AT_ALL' > "$local_dst"
            else
              cp "guest/$avd/$base" "$local_dst"
            fi
            ;;
          "shell rm -f "*)
            remote="${@: -1}"
            base="$(basename "$remote")"
            rm -f "guest/$avd/$base" "guest/$avd/$base.running"
            ;;
          *)
            exit 3
            ;;
        esac
        """#
        try script.write(to: adbURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adbURL.path)
    }

    func testPNGAndMP4BinaryValidation() throws {
        XCTAssertTrue(MediaCapture.validatePNG(Self.validPNG))
        XCTAssertFalse(MediaCapture.validatePNG(Self.validPNG.prefix(14)))
        XCTAssertFalse(MediaCapture.validatePNG(Data([1, 2, 3, 4])))

        let mp4File = root.appendingPathComponent("valid.mp4")
        try Self.validMP4.write(to: mp4File)
        XCTAssertTrue(MediaCapture.validateMP4(at: mp4File))

        let badFile = root.appendingPathComponent("bad.mp4")
        try Data("invalid header bytes".utf8).write(to: badFile)
        XCTAssertFalse(MediaCapture.validateMP4(at: badFile))
    }

    func testCustomDirectoryValidationAndLibraryPersistence() throws {
        XCTAssertNil(try MediaCapture.validateCustomPath(nil))
        XCTAssertNil(try MediaCapture.validateCustomPath("   "))
        XCTAssertThrowsError(try MediaCapture.validateCustomPath("relative/folder"))
        XCTAssertThrowsError(try MediaCapture.validateCustomPath("/tmp/../escape"))
        XCTAssertThrowsError(try MediaCapture.validateCustomPath("/tmp/bad\nname"))

        let regularFile = root.appendingPathComponent("not_a_dir.txt")
        try Data("hi".utf8).write(to: regularFile)
        XCTAssertThrowsError(try MediaCapture.prepareDirectory(customPath: regularFile.path))

        let realSubdir = outputDir.appendingPathComponent("Nested/Captures", isDirectory: true)
        let prepared = try MediaCapture.prepareDirectory(customPath: realSubdir.path)
        XCTAssertEqual(prepared.path, realSubdir.resolvingSymlinksInPath().path)

        let symlink = root.appendingPathComponent("link_dir")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: prepared)
        XCTAssertThrowsError(try MediaCapture.prepareDirectory(customPath: symlink.path))

        var lib = Library()
        lib.mediaDirectory = prepared.path
        let decoded = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(lib))
        XCTAssertEqual(decoded.mediaDirectory, prepared.path)
    }

    func testScreenshotCollisionSafetyTruncationGuardAndMultiInstanceIsolation() throws {
        let d1 = Device(name: "Island_1", serial: "emulator-5560", ready: true)
        let d2 = Device(name: "Island_2", serial: "emulator-5562", ready: true)
        let d10 = Device(name: "Island_10", serial: "emulator-5564", ready: true)
        let fixedDate = Date(timeIntervalSince1970: 1_798_700_000)

        let s1 = try sdk.saveScreenshot(on: d1, customDirectory: outputDir.path, now: fixedDate)
        let s2 = try sdk.saveScreenshot(on: d1, customDirectory: outputDir.path, now: fixedDate)
        let s10 = try sdk.saveScreenshot(on: d10, customDirectory: outputDir.path, now: fixedDate)
        let sOther = try sdk.saveScreenshot(on: d2, customDirectory: outputDir.path, now: fixedDate)

        XCTAssertNotEqual(s1.url, s2.url)
        XCTAssertTrue(s2.url.lastPathComponent.hasSuffix("-2.png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: s1.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: s2.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: s10.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sOther.url.path))

        // Strict per-instance isolation: Island_1 must NOT include Island_10!
        let list1 = MediaCapture.listFiles(in: outputDir, forDevice: "Island_1")
        XCTAssertEqual(list1.count, 2)
        XCTAssertTrue(list1.allSatisfy { $0.deviceName == "Island_1" && $0.kind == .screenshot })

        let list10 = MediaCapture.listFiles(in: outputDir, forDevice: "Island_10")
        XCTAssertEqual(list10.map(\.url.lastPathComponent), [s10.url.lastPathComponent])

        let listAll = MediaCapture.listFiles(in: outputDir)
        XCTAssertEqual(listAll.count, 4)

        // Truncated PNG stream must fail and leave no partial file behind.
        try Data().write(to: root.appendingPathComponent("truncate_png"))
        XCTAssertThrowsError(try sdk.saveScreenshot(on: d1, customDirectory: outputDir.path))
        XCTAssertEqual(MediaCapture.listFiles(in: outputDir).count, 4)
    }

    func testMultiInstanceIndependentScreenRecordingAndVideoExport() throws {
        let d1 = Device(name: "Island_1", serial: "emulator-5560", ready: true)
        let d2 = Device(name: "Island_2", serial: "emulator-5562", ready: true)

        let rec1 = try sdk.startRecording(on: d1, options: RecordingOptions(bitRateMbps: 4, timeLimitSeconds: 60))
        let rec2 = try sdk.startRecording(on: d2, options: RecordingOptions(bitRateMbps: 16, timeLimitSeconds: 600))
        XCTAssertTrue(rec1.isRunning)
        XCTAssertTrue(rec2.isRunning)
        XCTAssertNotEqual(rec1.token, rec2.token)

        // Stopping Island_1 exports Island_1's MP4 and keeps Island_2 recording independently.
        let exported1 = try sdk.stopRecording(rec1, on: d1, customDirectory: outputDir.path)
        XCTAssertFalse(rec1.isRunning)
        XCTAssertTrue(rec2.isRunning)
        XCTAssertEqual(exported1.deviceName, "Island_1")
        XCTAssertEqual(exported1.kind, .recording)
        XCTAssertTrue(MediaCapture.validateMP4(at: exported1.url))
        let remote1 = root.appendingPathComponent("guest/Island_1/island-rec-\(rec1.token).mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: remote1.path))

        // Stopping Island_2 exports Island_2's MP4 cleanly.
        let exported2 = try sdk.stopRecording(rec2, on: d2, customDirectory: outputDir.path)
        XCTAssertFalse(rec2.isRunning)
        XCTAssertEqual(exported2.deviceName, "Island_2")
        XCTAssertTrue(MediaCapture.validateMP4(at: exported2.url))

        XCTAssertEqual(MediaCapture.listFiles(in: outputDir, forDevice: "Island_1").map(\.url), [exported1.url])
        XCTAssertEqual(MediaCapture.listFiles(in: outputDir, forDevice: "Island_2").map(\.url), [exported2.url])
    }

    func testRecordingFailureHandlingAndPullPreservesRemoteOnError() throws {
        let d1 = Device(name: "Island_1", serial: "emulator-5560", ready: true)
        let d2 = Device(name: "Island_2", serial: "emulator-5562", ready: true)

        // Immediate encoder startup failure surfaces error cleanly.
        let failStartFlag = root.appendingPathComponent("fail_record_start")
        try Data().write(to: failStartFlag)
        XCTAssertThrowsError(try sdk.startRecording(on: d1)) { error in
            XCTAssertTrue(error.localizedDescription.contains("codec"))
        }
        try FileManager.default.removeItem(at: failStartFlag)

        // Mismatched device on stop is rejected before touching remote session.
        let session = try sdk.startRecording(on: d1)
        XCTAssertThrowsError(try sdk.stopRecording(session, on: d2, customDirectory: outputDir.path))
        sdk.discardRecording(session, on: d1)

        // Failed pull leaves remote recording intact on device and leaves no staging file on Mac.
        let session2 = try sdk.startRecording(on: d1)
        let failPullFlag = root.appendingPathComponent("fail_pull")
        try Data().write(to: failPullFlag)
        XCTAssertThrowsError(try sdk.stopRecording(session2, on: d1, customDirectory: outputDir.path))
        let remote2 = root.appendingPathComponent("guest/Island_1/island-rec-\(session2.token).mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: remote2.path))
        XCTAssertTrue(MediaCapture.listFiles(in: outputDir).isEmpty)
    }
}
