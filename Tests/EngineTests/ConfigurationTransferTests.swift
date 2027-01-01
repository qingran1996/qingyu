import XCTest
@testable import Engine

final class ConfigurationTransferTests: XCTestCase {
    func testExportAndFullRoundTripPreservesSchemaAndIsolatesMachineFields() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        var source = Library()
        source.standard.cores = 6
        source.standard.memory = 4096
        source.schedule = SchedulePolicy(staggerSeconds: 12, protectLoad: true, cpuLimit: 80, gpuLimit: 80,
                                         pauseOnMemoryPressure: true, swapLimitMiB: 512, autoBackgroundEnergy: true)
        source.windowLayout = .focusPrimary
        source.templates["多开省电"] = .lightweight
        let group = try source.createGroup(name: "主力组", mode: .dynamic, mute: .mute, staggerSeconds: 5, layout: .smartGrid)
        source.assign(["Island_1"], to: group.id)
        var customProfile = Profile()
        customProfile.cores = 4
        customProfile.memory = 3072
        customProfile.refresh = 30
        source.profiles["Island_1"] = customProfile
        let tap = try XCTUnwrap(TouchPoint(x: 0.25, y: 0.75, landscape: true))
        source.keyMaps["Island_1"] = ["A": .key(.back), "1": .tap(tap)]
        source.mediaDirectory = "/Users/example/PrivateMedia"
        source.shortcutDirectory = "/Users/example/PrivateShortcuts"

        let file = dir.appendingPathComponent("export.json")
        let exported = try source.exportConfiguration()
        XCTAssertEqual(exported.format, ConfigurationArchive.formatIdentifier)
        XCTAssertEqual(exported.schemaVersion, 1)
        try exported.write(to: file)

        let rawText = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(rawText.contains("PrivateMedia"))
        XCTAssertFalse(rawText.contains("PrivateShortcuts"))

        let loaded = try ConfigurationArchive.read(from: file)
        XCTAssertEqual(loaded.availableSections, Set(ConfigurationSection.allCases))

        var destination = Library()
        destination.mediaDirectory = "/Local/Media"
        let plan = try destination.importConfiguration(
            loaded,
            options: ConfigurationImportOptions(conflictPolicy: .overwrite)
        )
        XCTAssertTrue(plan.canApply)
        XCTAssertEqual(destination.standard.cores, 6)
        XCTAssertEqual(destination.standard.memory, 4096)
        XCTAssertEqual(destination.schedule, source.schedule)
        XCTAssertEqual(destination.windowLayout, .focusPrimary)
        XCTAssertEqual(destination.templates["多开省电"], .lightweight)
        XCTAssertEqual(destination.groups.first?.name, "主力组")
        XCTAssertEqual(destination.group(for: "Island_1")?.name, "主力组")
        XCTAssertEqual(destination.profiles["Island_1"]?.memory, 3072)
        XCTAssertEqual(destination.keyMaps["Island_1"], source.keyMaps["Island_1"])
        XCTAssertEqual(destination.mediaDirectory, "/Local/Media")
        XCTAssertTrue(destination.pending.contains("Island_1"))
    }

    func testSchemaVersionAndFormatMismatchRejected() throws {
        let wrongFormat = #"{"format":"other.tool","schemaVersion":1,"exportedAt":"2027-01-01T00:00:00Z"}"#
        XCTAssertThrowsError(try ConfigurationArchive.decode(from: Data(wrongFormat.utf8)))

        for badVersion in [0, -1, 2, 99] {
            let future = #"{"format":"local.island.configuration","schemaVersion":\#(badVersion),"exportedAt":"2027-01-01T00:00:00Z"}"#
            XCTAssertThrowsError(try ConfigurationArchive.decode(from: Data(future.utf8))) { error in
                XCTAssertTrue(error.localizedDescription.contains("v\(badVersion)"))
            }
        }

        let emptyArchive = #"{"format":"local.island.configuration","schemaVersion":1,"exportedAt":"2027-01-01T00:00:00Z"}"#
        XCTAssertThrowsError(try ConfigurationArchive.decode(from: Data(emptyArchive.utf8)))
        XCTAssertThrowsError(try ConfigurationArchive.decode(from: Data("{broken".utf8)))
        XCTAssertThrowsError(try ConfigurationArchive.decode(from: Data()))
    }

    func testInvalidValuesAndSymlinksAreIntercepted() throws {
        // 1. Out-of-range Profile parameters
        var badCores = ConfigurationArchive(standard: Profile())
        badCores.standard?.cores = 16
        XCTAssertThrowsError(try badCores.validate())

        var badStorageTier = ConfigurationArchive(templates: ["测试": Profile()])
        badStorageTier.templates?["测试"]?.storageGB = 50
        XCTAssertThrowsError(try badStorageTier.validate())

        // 2. Out-of-range SchedulePolicy
        let badSchedule = ConfigurationArchive(
            schedule: SchedulePolicy(staggerSeconds: 90, cpuLimit: 85, gpuLimit: 85, swapLimitMiB: 256)
        )
        XCTAssertThrowsError(try badSchedule.validate())

        // 3. Invalid device name or dangling group reference
        let group = DeviceGroup(id: "g1", name: "组一")
        let badDeviceName = ConfigurationArchive(profiles: ["../bad": Profile()])
        XCTAssertThrowsError(try badDeviceName.validate())

        let danglingGroup = ConfigurationArchive(groups: [group], groupMap: ["Island_1": "missing_id"])
        XCTAssertThrowsError(try danglingGroup.validate())

        // 4. Out-of-bounds TouchPoint and unsupported shortcut key via raw JSON
        let badTouchJSON = #"""
        {
          "format": "local.island.configuration",
          "schemaVersion": 1,
          "exportedAt": "2027-01-01T00:00:00Z",
          "keyMaps": {
            "Island_1": {
              "A": { "tap": { "_0": { "x": 1.8, "y": -0.2, "landscape": true } } }
            }
          }
        }
        """#
        XCTAssertThrowsError(try ConfigurationArchive.decode(from: Data(badTouchJSON.utf8)))

        let badShortcutKey = ConfigurationArchive(keyMaps: ["Island_1": ["F1": .key(.home)]])
        XCTAssertThrowsError(try badShortcutKey.validate())

        // 5. Reject reading from or exporting over symbolic links
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let targetFile = dir.appendingPathComponent("real.json")
        let validArchive = ConfigurationArchive(windowLayout: .cascade)
        try validArchive.write(to: targetFile)
        let originalBytes = try Data(contentsOf: targetFile)

        let linkFile = dir.appendingPathComponent("link.json")
        try fm.createSymbolicLink(at: linkFile, withDestinationURL: targetFile)
        XCTAssertThrowsError(try ConfigurationArchive.read(from: linkFile))
        XCTAssertThrowsError(try ConfigurationArchive(windowLayout: .horizontal).write(to: linkFile))
        XCTAssertEqual(try Data(contentsOf: targetFile), originalBytes)
    }

    func testConflictPreviewSkipVsOverwriteAndGroupUUIDRemapping() throws {
        var local = Library()
        var localTpl = Profile()
        localTpl.cores = 4
        local.templates["高帧"] = localTpl

        let localGroup = DeviceGroup(id: "local-uuid-1", name: "日常组", mode: .thirty, mute: .mute)
        local.groups = [localGroup]
        local.groupMap["LocalOnly"] = "local-uuid-1"

        var localP1 = Profile()
        localP1.cores = 4
        localP1.memory = 2048
        localP1.storageGB = 64
        local.profiles["Island_1"] = localP1
        local.keyMaps["Island_1"] = ["A": .key(.back)]

        // Incoming archive has conflicts, additions, a colliding group UUID, and a non-existent remote device.
        var remoteHigh = Profile()
        remoteHigh.cores = 6
        remoteHigh.memory = 4096
        let remoteGroups = [
            DeviceGroup(id: "remote-uuid-9", name: "日常组", mode: .dynamic, mute: .keep),
            DeviceGroup(id: "local-uuid-1", name: "活动组", mode: .fifteen, mute: .mute)
        ]
        var incomingP1 = remoteHigh
        incomingP1.storageGB = 16 // must preserve local 64 GB on Island_1
        let archive = ConfigurationArchive(
            templates: ["高帧": remoteHigh, "轻量新模板": .lightweight],
            groups: remoteGroups,
            groupMap: ["Island_2": "remote-uuid-9", "Ghost_99": "remote-uuid-9"],
            profiles: ["Island_1": incomingP1, "Island_2": .lightweight, "Ghost_99": remoteHigh],
            keyMaps: ["Island_1": ["A": .key(.home)], "Island_2": ["B": .key(.recent)], "Ghost_99": ["C": .key(.back)]]
        )

        var currentP2 = Profile()
        currentP2.storageGB = 32
        let baseOptions = ConfigurationImportOptions(
            sections: [.templates, .groups, .deviceProfiles, .keyMaps],
            conflictPolicy: .skip,
            knownDevices: ["Island_1", "Island_2", "LocalOnly"],
            currentDeviceProfiles: ["Island_1": localP1, "Island_2": currentP2],
            readyDevices: ["Island_1"]
        )

        // 1. Policy = .skip: adds non-conflicting items, preserves conflicting local items, skips Ghost_99
        var skippedLib = local
        let skipPlan = try skippedLib.importConfiguration(archive, options: baseOptions)
        XCTAssertEqual(skipPlan.skippedMissingDevices, ["Ghost_99"])
        XCTAssertEqual(skipPlan.conflicts.count, 4) // 模板「高帧」、分组「日常组」、Island_1 配置、Island_1 快捷键
        XCTAssertEqual(skipPlan.additions.count, 5) // 模板「轻量新模板」、分组「活动组」、Island_2 分组归属、Island_2 配置、Island_2 快捷键
        XCTAssertTrue(skipPlan.restartRequiredDevices.isEmpty)

        XCTAssertEqual(skippedLib.templates["高帧"]?.cores, 4)
        XCTAssertEqual(skippedLib.templates["轻量新模板"], .lightweight)
        XCTAssertEqual(skippedLib.groups.count, 2)
        XCTAssertEqual(Set(skippedLib.groups.map(\.id)).count, 2) // colliding UUID remapped cleanly
        XCTAssertEqual(skippedLib.group(for: "Island_2")?.id, "local-uuid-1")
        XCTAssertEqual(skippedLib.group(for: "LocalOnly")?.id, "local-uuid-1")
        XCTAssertEqual(skippedLib.profiles["Island_1"]?.cores, 4)
        XCTAssertEqual(skippedLib.profiles["Island_2"]?.cores, 2)
        XCTAssertEqual(skippedLib.profiles["Island_2"]?.storageGB, 32)
        XCTAssertNil(skippedLib.profiles["Ghost_99"])
        XCTAssertEqual(skippedLib.keyMaps["Island_1"]?["A"], .key(.back))
        XCTAssertEqual(skippedLib.keyMaps["Island_2"]?["B"], .key(.recent))

        // 2. Policy = .overwrite: replaces conflicts, keeps existing group's UUID and local device's storageGB
        var overwriteOptions = baseOptions
        overwriteOptions.conflictPolicy = .overwrite
        var overwrittenLib = local
        let overwritePlan = try overwrittenLib.importConfiguration(archive, options: overwriteOptions)
        XCTAssertEqual(overwritePlan.overwrites.count, 4)
        XCTAssertEqual(overwritePlan.restartRequiredDevices, ["Island_1"])
        XCTAssertEqual(overwrittenLib.templates["高帧"]?.cores, 6)
        let updatedDailyGroup = try XCTUnwrap(overwrittenLib.groups.first { $0.name == "日常组" })
        XCTAssertEqual(updatedDailyGroup.id, "local-uuid-1")
        XCTAssertEqual(updatedDailyGroup.mode, .dynamic)
        XCTAssertEqual(overwrittenLib.group(for: "LocalOnly")?.name, "日常组")
        XCTAssertEqual(overwrittenLib.profiles["Island_1"]?.cores, 6)
        XCTAssertEqual(overwrittenLib.profiles["Island_1"]?.storageGB, 64)
        XCTAssertTrue(overwrittenLib.pending.contains("Island_1"))
        XCTAssertEqual(overwrittenLib.keyMaps["Island_1"]?["A"], .key(.home))
    }

    func testAtomicRollbackOnCommitOrExportFailure() throws {
        var original = Library()
        original.standard.cores = 4
        original.templates["原有"] = Profile()
        original.templates["保留二"] = .lightweight
        let sortedEncoder = JSONEncoder()
        sortedEncoder.outputFormatting = [.sortedKeys]
        let snapshotData = try sortedEncoder.encode(original)

        var incomingProfile = Profile()
        incomingProfile.cores = 6
        let archive = ConfigurationArchive(
            standard: incomingProfile,
            templates: ["原有": .lightweight, "新增": incomingProfile],
            profiles: ["Island_1": incomingProfile]
        )

        var target = original
        XCTAssertThrowsError(
            try target.importConfiguration(
                archive,
                options: ConfigurationImportOptions(conflictPolicy: .overwrite),
                commitCheck: { _ in throw Issue("模拟落盘失败") }
            )
        )
        XCTAssertEqual(try sortedEncoder.encode(target), snapshotData)

        // Export rollback: failed export must not corrupt existing destination file
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let file = dir.appendingPathComponent("existing.json")
        try ConfigurationArchive(windowLayout: .smartGrid).write(to: file)
        let beforeBytes = try Data(contentsOf: file)

        var invalidExport = ConfigurationArchive(standard: Profile())
        invalidExport.standard?.memory = 100 // invalid memory < 1536
        XCTAssertThrowsError(try invalidExport.write(to: file))
        XCTAssertEqual(try Data(contentsOf: file), beforeBytes)
    }
}
