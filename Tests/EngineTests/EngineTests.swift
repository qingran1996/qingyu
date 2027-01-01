import XCTest
@testable import Engine

final class EngineTests: XCTestCase {
    private static let sampleAutoGame = "com.example.astcgame"
    private var root: URL!
    private var sdk: Android { Android(root: root, autoAnglePackages: [Self.sampleAutoGame]) }

    private func write(_ path: String, _ script: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/bash\n" + script).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SDK test " + UUID().uuidString)
        try write("emulator/emulator", #"""
        if [[ "$1" == -list-avds ]]; then printf 'One\nTwo\nThree\n'; else echo "$*" > "$ANDROID_HOME/boot"; fi
        """#)
        try write("platform-tools/adb", #"""
        echo "$*" >> "$ANDROID_HOME/actions"
        if [[ "$1" == devices ]]; then
          printf 'List of devices attached\nphysical\tdevice\nemulator-5556\tdevice\nemulator-5554\tdevice\nemulator-5558\toffline\n'
          exit 0
        fi
        case "$2" in
          emulator-5554) name=One ;;
          emulator-5556) name=Two ;;
          *) exit 2 ;;
        esac
        shift 2
        case "$*" in
          "emu avd name") echo "$name"; echo OK ;;
          "shell getprop ro.boot.qemu.avd_name") if [[ -f "$ANDROID_HOME/conflict" ]]; then echo Other; else echo "$name"; fi ;;
          "shell getprop sys.boot_completed; getprop ro.boot.qemu.avd_name") echo 1; if [[ -f "$ANDROID_HOME/conflict" ]]; then echo Other; else echo "$name"; fi ;;
          "shell dumpsys window displays") echo "Display: mDisplayId=0"; echo "init=480x800 cur=480x800" ;;
          "shell input tap 120 400"|"shell input keyevent 19") exit 0 ;;
          "shell pm list packages -3")
            printf 'package:com.z\npackage:com.a\n'
            if [[ -f "$ANDROID_HOME/game" ]]; then echo package:com.example.astcgame; fi ;;
          "shell pm list features")
            if [[ ! -f "$ANDROID_HOME/no-vulkan" ]]; then echo 'feature:android.hardware.vulkan.version=4202496'; fi ;;
          "shell cmd package query-activities "*com.example.astcgame) echo "com.example.astcgame/.Launcher" ;;
          "shell mkdir -p /sdcard/Download"|"shell mkdir /sdcard/Download/Island-"*) exit 0 ;;
          "push "*)
            [[ "$#" == 3 && -f "$2" && "$3" == /sdcard/Download/Island-*/ ]] || exit 3
            echo "1 file pushed" ;;
          "install -r "*)
            [[ "$#" == 3 ]] || exit 3
            if [[ "$name" == Two ]]; then echo 'Failure [INSTALL_FAILED_NO_MATCHING_ABIS]' >&2; exit 1; fi
            echo Success ;;
          "shell settings get global "*) cat "$ANDROID_HOME/$5" 2>/dev/null || echo null ;;
          "shell settings put global "*) echo "$6" > "$ANDROID_HOME/$5" ;;
          "shell settings delete global "*) rm -f "$ANDROID_HOME/$5" ;;
          "shell am force-stop "*) exit 0 ;;
          "shell cmd package query-activities "*com.z) echo "com.z/.Launcher" ;;
          "shell cmd package query-activities "*) echo "com.a/.Launcher" ;;
          "shell am start "*) echo Starting ;;
          "shell pidof com.z") echo 823 ;;
          "shell dumpsys window") echo 'mCurrentFocus=Window{a u0 com.z.extra/.Main}' ;;
          "logcat -d -t 2000 --pid=823 -v brief") echo "E/GL(823): shader compile failed" ;;
          "logcat -b crash "*) echo "E/AndroidRuntime(123): Process: com.a, PID: 123"; echo "private payload" ;;
          "emu kill") echo OK ;;
          *) exit 4 ;;
        esac
        """#)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testDiscoveryAndTargeting() throws {
        let ds = try sdk.devices()
        XCTAssertEqual(ds.map(\.serial), ["emulator-5554", "emulator-5556", nil])
        XCTAssertEqual(ds.map(\.ready), [true, true, false])
        XCTAssertEqual(try sdk.packages(on: ds[0]), ["com.a", "com.z"])
        try sdk.perform(.launch("com.a"), on: ds[1])
        try sdk.perform(.stop, on: ds[0])
        let actions = try String(contentsOf: root.appendingPathComponent("actions"))
        XCTAssertTrue(actions.contains("-s emulator-5556 shell am start --user current -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n com.a/.Launcher"))
        XCTAssertTrue(actions.contains("-s emulator-5554 emu kill"))
        XCTAssertFalse(actions.contains("-s physical"))
        XCTAssertThrowsError(try sdk.perform(.launch("com.other"), on: ds[0]))
        XCTAssertThrowsError(try sdk.perform(.launch("a; echo fail"), on: ds[0]))
    }
    func testRejectChangedSerial() throws {
        var d = try sdk.devices()[0]
        d.serial = "emulator-5556"
        XCTAssertThrowsError(try sdk.perform(.stop, on: d))
        XCTAssertFalse(try String(contentsOf: root.appendingPathComponent("actions")).contains("emu kill"))
    }
    func testInstall() throws {
        let ds = try sdk.devices()
        let apk = root.appendingPathComponent("an app.apk")
        try sdk.perform(.install(apk), on: ds[0])
        XCTAssertThrowsError(try sdk.perform(.install(apk), on: ds[1])) {
            XCTAssertTrue($0.localizedDescription.contains("NO_MATCHING_ABIS"))
        }
        XCTAssertThrowsError(try sdk.perform(.install(apk), on: ds[2]))
        XCTAssertThrowsError(try sdk.perform(.install(root), on: ds[0]))
    }
    func testBatchContinuesAfterFailure() throws {
        let ds = try sdk.devices()
        let targets = [ds[1], ds[0]]
        XCTAssertThrowsError(try sdk.perform(.install(root.appendingPathComponent("test.apk")), across: targets)) {
            XCTAssertTrue($0.localizedDescription.contains("成功 1 台，失败 1 台"))
            XCTAssertTrue($0.localizedDescription.contains("Two"))
        }
        try sdk.perform(.launch("com.a"), across: targets)
        let log = try String(contentsOf: root.appendingPathComponent("actions"))
        for serial in ["emulator-5554", "emulator-5556"] {
            XCTAssertTrue(log.contains("-s \(serial) install -r"))
            XCTAssertTrue(log.contains("-s \(serial) shell am start"))
        }
    }

    func testBoot() throws {
        let ds = try sdk.devices()
        XCTAssertThrowsError(try sdk.boot(ds[0], cold: false, logDirectory: root))
        let process = try sdk.boot(ds[2], cold: true, logDirectory: root)
        process.waitUntilExit()
        let args = try String(contentsOf: root.appendingPathComponent("boot")).split(whereSeparator: \.isWhitespace)
        XCTAssertEqual(Array(args.prefix(3)), ["-avd", "Three", "-port"])
        XCTAssertTrue(stride(from: 5560, through: 5584, by: 2).contains(Int(args[3]) ?? 0))
        XCTAssertEqual(args.last, "-no-snapshot-load")
        XCTAssertFalse(args.contains("-grpc"))
    }

    func testClipboardBootIsAuthenticatedAndBeforeQemuArguments() throws {
        var profile = Profile()
        profile.clipboardEnabled = true
        let d = try sdk.devices()[2]
        let process = try sdk.boot(d, cold: true, profile: profile, logDirectory: root)
        process.waitUntilExit()
        let args = try String(contentsOf: root.appendingPathComponent("boot")).split(whereSeparator: \.isWhitespace)
        let port = try XCTUnwrap(Int(args[3]))
        XCTAssertEqual(Array(args[4...6].map(String.init)), ["-grpc-use-token", "-grpc", String(ClipboardEndpoint.port(for: port))])
        XCTAssertEqual(args.suffix(3), ["-qemu", "-m", "2048"])
    }

    func testConflict() throws {
        let before = try sdk.devices()[0]
        try write("conflict", "")
        let after = try sdk.devices()[0]
        XCTAssertFalse(after.ready)
        XCTAssertTrue(after.conflict)
        XCTAssertThrowsError(try sdk.packages(on: before))
        XCTAssertThrowsError(try sdk.perform(.launch("com.a"), on: before))
        XCTAssertThrowsError(try sdk.perform(.install(root.appendingPathComponent("test.apk")), on: before))
        XCTAssertThrowsError(try sdk.perform(.stop, on: before))
        let log = try String(contentsOf: root.appendingPathComponent("actions"))
        for command in ["pm list", "am start", "install -r", "emu kill"] { XCTAssertFalse(log.contains(command)) }
    }

    func testPorts() throws {
        XCTAssertEqual(try Ports.select(occupied: [5555, 5561, 5562]), 5564)
        XCTAssertThrowsError(try Ports.select(occupied: Set(5560...5585)))
    }

    func testDiagnosticAfterExitIsReadOnlyAndScoped() throws {
        let d = try sdk.devices()[0]
        let report = try sdk.diagnosticReport("com.a", on: d)
        XCTAssertTrue(report.contains("历史闪退（AndroidRuntime）"))
        XCTAssertTrue(report.contains("Vulkan 已声明"))
        XCTAssertFalse(report.contains("private payload"))
        let background = try sdk.diagnosticReport("com.z", on: d)
        XCTAssertFalse(background.contains("历史闪退"))
        XCTAssertTrue(background.contains("异常线索 · 着色器"))
        XCTAssertTrue(background.contains("黑屏未确认"))
        XCTAssertThrowsError(try sdk.diagnosticReport("com.a; id", on: d))
        let actions = try String(contentsOf: root.appendingPathComponent("actions"))
        for action in ["settings put", "am start", "force-stop", "screencap"] {
            XCTAssertFalse(actions.contains(action))
        }
    }

    func testMixedDropUsesOneDeviceAndFreshFolder() throws {
        let d = try sdk.devices()[0]
        let files = ["游戏.APK", "照片 1; $(id).jpg", "a.txt"].map { root.appendingPathComponent($0) }
        for file in files { try Data([1]).write(to: file) }
        let drop = try FileDrop(files: files, device: d)
        XCTAssertEqual(drop.installations, 1)
        XCTAssertEqual(drop.transfers, 2)
        XCTAssertNotEqual(drop.folder, try FileDrop(files: files, device: d).folder)
        try sdk.receive(drop)
        let actions = try String(contentsOf: root.appendingPathComponent("actions"))
        XCTAssertTrue(actions.contains("-s emulator-5554 install -r \(files[0].path)"))
        for file in files.dropFirst() {
            XCTAssertTrue(actions.contains("-s emulator-5554 push \(file.path) \(drop.folder)/"))
        }
        XCTAssertEqual(actions.components(separatedBy: "shell mkdir \(drop.folder)").count, 2)
        XCTAssertFalse(actions.contains("-s emulator-5556 push"))
    }

    func testDropRejectsInvalidBatchBeforeFirstWrite() throws {
        let d = try sdk.devices()[0]
        let file = root.appendingPathComponent("first.apk")
        let link = root.appendingPathComponent("link")
        try Data().write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        for invalid in [file, root!, link, root.appendingPathComponent("missing"), URL(string: "https://example.org/a")!] {
            XCTAssertThrowsError(try sdk.receive(FileDrop(files: [file, invalid], device: d)))
        }
        XCTAssertThrowsError(try FileDrop(files: [], device: d))
        XCTAssertThrowsError(try FileDrop(files: [file], device: Device(name: "Offline")))
        try Data().write(to: root.appendingPathComponent("conflict"))
        XCTAssertThrowsError(try sdk.receive(FileDrop(files: [file], device: d)))
        let actions = try String(contentsOf: root.appendingPathComponent("actions"))
        XCTAssertFalse(actions.contains("install -r"))
        XCTAssertFalse(actions.contains("shell mkdir"))
    }

    func testDropStopsAtFirstInstallFailure() throws {
        let d = try sdk.devices()[1]
        let files = ["before.txt", "bad.apk", "after.txt"].map { root.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        XCTAssertThrowsError(try sdk.receive(FileDrop(files: files, device: d))) { error in
            XCTAssertTrue(error.localizedDescription.contains("1/3"))
            XCTAssertTrue(error.localizedDescription.contains("INSTALL_FAILED_NO_MATCHING_ABIS"))
        }
        let actions = try String(contentsOf: root.appendingPathComponent("actions"))
        XCTAssertTrue(actions.contains("before.txt"))
        XCTAssertFalse(actions.contains("after.txt"))
    }

    func testMappedInputChecksWindowAndDeviceBeforeSending() throws {
        let d = try sdk.devices()[0]
        let p = try XCTUnwrap(TouchPoint(x: 0.25, y: 0.5, landscape: false))
        try sdk.sendInput(.key(.up), to: d)
        try sdk.sendInput(.tap(p), to: d)
        XCTAssertThrowsError(try sdk.sendInput(.key(.up), to: d, whileActive: { false }))
        try Data().write(to: root.appendingPathComponent("conflict"))
        XCTAssertThrowsError(try sdk.sendInput(.tap(p), to: d))
        let actions = try String(contentsOf: root.appendingPathComponent("actions"))
        let sent = actions.components(separatedBy: .newlines).filter { $0.contains("shell input") }
        XCTAssertEqual(sent, ["-s emulator-5554 shell input keyevent 19", "-s emulator-5554 shell input tap 120 400"])
    }

    func testDriverPreference() throws {
        let d = try sdk.devices()[0]
        let key = root.appendingPathComponent("angle_gl_driver_selection_pkgs")
        try sdk.setAngle(true, package: "com.a", on: d)
        XCTAssertEqual(try String(contentsOf: key), "com.a\n")
        try sdk.setDriver(.native, package: "com.z", on: d)
        XCTAssertEqual(try String(contentsOf: key), "com.a,com.z\n")
        XCTAssertEqual(try sdk.gameDrivers(on: d), ["com.a": .angle, "com.z": .native])
        try sdk.setAngle(false, package: "com.a", on: d)
        XCTAssertEqual(try sdk.gameDrivers(on: d), ["com.z": .native])
        try sdk.setAngle(false, package: "com.z", on: d)
        XCTAssertFalse(FileManager.default.fileExists(atPath: key.path))
    }

    func testAutomaticGameInstallAndManualOverrides() throws {
        let d = try sdk.devices()[0]
        try sdk.setDriver(.native, package: "com.z", on: d)
        let actions = root.appendingPathComponent("actions")
        try Data().write(to: actions)
        try Data().write(to: root.appendingPathComponent("game"))
        try sdk.perform(.install(root.appendingPathComponent("game.apk")), on: d)
        XCTAssertEqual(try sdk.gameDrivers(on: d), ["com.z": .native, Self.sampleAutoGame: .angle])
        XCTAssertFalse(try String(contentsOf: actions).contains("am force-stop"))
        XCTAssertFalse(try String(contentsOf: actions).contains("am start"))
        XCTAssertFalse(try sdk.configureRecommendedDriver(for: Self.sampleAutoGame, on: d))
        for driver in [GameDriver.system, .native, .angle] {
            try sdk.setDriver(driver, package: Self.sampleAutoGame, on: d)
            XCTAssertFalse(try sdk.configureRecommendedDriver(for: Self.sampleAutoGame, on: d))
            XCTAssertEqual(try sdk.gameDrivers(on: d)[Self.sampleAutoGame], driver)
        }
    }

    func testGameLaunchChecksVulkanAndExactPackage() throws {
        let d = try sdk.devices()[0]
        XCTAssertFalse(try sdk.configureRecommendedDriver(for: Self.sampleAutoGame, on: d))
        try Data().write(to: root.appendingPathComponent("game"))
        let disabled = root.appendingPathComponent("no-vulkan")
        try Data().write(to: disabled)
        XCTAssertFalse(try sdk.configureRecommendedDriver(for: Self.sampleAutoGame, on: d))
        XCTAssertTrue(try sdk.gameDrivers(on: d).isEmpty)
        try FileManager.default.removeItem(at: disabled)
        try sdk.perform(.launch("com.a"), on: d)
        XCTAssertTrue(try sdk.gameDrivers(on: d).isEmpty)
        try sdk.perform(.launch(Self.sampleAutoGame), on: d)
        XCTAssertEqual(try sdk.gameDrivers(on: d), [Self.sampleAutoGame: .angle])
        let log = try String(contentsOf: root.appendingPathComponent("actions"))
        let write = try XCTUnwrap(log.range(of: "angle_gl_driver_selection_values angle"))
        let launch = try XCTUnwrap(log.range(of: "am start", options: .backwards))
        XCTAssertLessThan(write.lowerBound, launch.lowerBound)
    }

    func testCreation() throws {
        XCTAssertTrue(Android.valid("Island_2"))
        for name in ["", "../test", "test\n", "-f", String(repeating: "x", count: 49)] {
            XCTAssertFalse(Android.valid(name))
        }
        XCTAssertThrowsError(try sdk.create("New"))
        try write("cmdline-tools/latest/bin/avdmanager", #"""
        read answer
        [[ "$answer" == no ]] || exit 1
        echo "$*" > "$ANDROID_HOME/created"
        mkdir "$ANDROID_HOME/New.avd"
        echo "path=$ANDROID_HOME/New.avd" > "$ANDROID_HOME/New.ini"
        printf 'disk.dataPartition.path=<temp>\ndisk.dataPartition.size=10G\n' > "$ANDROID_HOME/New.avd/config.ini"
        """#)
        try write("system-images/android-35/google_apis/arm64-v8a/system.img", "")
        let store = AVDStore(base: root)
        try sdk.create("New", storageGB: Profile().capacity, store: store)
        XCTAssertEqual(try store.readProfile("New").storageGB, 32)
        XCTAssertEqual(try store.values(root.appendingPathComponent("New.avd/config.ini"))["hw.gsmModem"], "no")
        XCTAssertThrowsError(try sdk.create("New", storageGB: 64, store: store))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("created")), "create avd -n New -k system-images;android-35;google_apis;arm64-v8a -d pixel_6\n")
        try write("system-images/android-35/default/arm64-v8a/system.img", "")
        XCTAssertEqual(sdk.preferredImage, Android.aospImage)
    }
}
