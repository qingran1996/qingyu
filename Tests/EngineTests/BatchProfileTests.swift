import XCTest
@testable import Engine

final class BatchProfileTests: XCTestCase {
    func testFieldSelectiveMergePreservesUnselectedFieldsAndStorage() throws {
        var profileA = Profile()
        profileA.cores = 4
        profileA.memory = 2048
        profileA.longEdge = 1600
        profileA.shortEdge = 900
        profileA.dpi = 240
        profileA.orientation = .landscape
        profileA.refresh = 60
        profileA.renderer = .auto
        profileA.vulkan = true
        profileA.slim = true
        profileA.clipboardEnabled = true
        profileA.storageGB = 32

        var profileB = Profile.lightweight
        profileB.orientation = .portrait
        profileB.renderer = .swiftshader
        profileB.vulkan = false
        profileB.slim = false
        profileB.dynamicFPS = true
        profileB.backgroundFPS = 0
        profileB.clipboardEnabled = false
        profileB.storageGB = 64

        var lib = Library()
        lib.profiles["A"] = profileA
        lib.profiles["B"] = profileB

        var draft = Profile()
        draft.cores = 8 // unselected
        draft.memory = 3072
        draft.refresh = 30
        draft.muteInBackground = true
        draft.storageGB = 128 // storage must never overwrite existing devices

        let plan = try lib.applyBatch(
            draft,
            fields: [.memory, .refresh, .muteInBackground],
            to: [
                BatchProfileTarget(name: "A", current: profileA, state: .ready),
                BatchProfileTarget(name: "B", current: profileB, state: .offline)
            ]
        )

        XCTAssertEqual(plan.changedCount, 2)
        XCTAssertEqual(plan.devices[0].changes.map(\.field), [.memory, .refresh, .muteInBackground])
        // Device B already had 30 Hz, so only memory and muteInBackground changed.
        XCTAssertEqual(plan.devices[1].changes.map(\.field), [.memory, .muteInBackground])
        XCTAssertEqual(plan.devices[0].preservedCount, ProfileField.allCases.count - 3)

        let savedA = try XCTUnwrap(lib.profiles["A"])
        XCTAssertEqual(savedA.cores, 4)
        XCTAssertEqual(savedA.memory, 3072)
        XCTAssertEqual(savedA.refresh, 30)
        XCTAssertEqual(savedA.muteInBackground, true)
        XCTAssertEqual(savedA.orientation, .landscape)
        XCTAssertEqual(savedA.clipboardEnabled, true)
        XCTAssertEqual(savedA.storageGB, 32)

        let savedB = try XCTUnwrap(lib.profiles["B"])
        XCTAssertEqual(savedB.cores, 2)
        XCTAssertEqual(savedB.memory, 3072)
        XCTAssertEqual(savedB.refresh, 30)
        XCTAssertEqual(savedB.muteInBackground, true)
        XCTAssertEqual(savedB.orientation, .portrait)
        XCTAssertEqual(savedB.renderer, .swiftshader)
        XCTAssertFalse(savedB.vulkan)
        XCTAssertFalse(savedB.slim)
        XCTAssertEqual(savedB.dynamicFPS, true)
        XCTAssertEqual(savedB.storageGB, 64)
    }

    func testDiffAndRestartClassificationAcrossRunStates() throws {
        var base = Profile()
        base.cores = 4
        base.backgroundFPS = 0

        var alreadyMatchingCores = Profile()
        alreadyMatchingCores.cores = 2
        alreadyMatchingCores.backgroundFPS = 0

        var unchangedProfile = Profile()
        unchangedProfile.cores = 2
        unchangedProfile.dynamicFPS = true
        unchangedProfile.backgroundFPS = 0

        var lib = Library()
        lib.pending.insert("UnchangedPending")

        var draft = Profile()
        draft.cores = 2
        draft.dynamicFPS = true
        draft.backgroundFPS = 0

        let targets = [
            BatchProfileTarget(name: "ReadyBoot", current: base, state: .ready),
            BatchProfileTarget(name: "OfflineBoot", current: base, state: .offline),
            BatchProfileTarget(name: "StartingBoot", current: base, state: .starting),
            BatchProfileTarget(name: "ReadyLiveOnly", current: alreadyMatchingCores, state: .ready),
            BatchProfileTarget(name: "UnchangedPending", current: unchangedProfile, state: .ready, alreadyPending: true)
        ]

        let plan = try lib.applyBatch(draft, fields: [.cores, .backgroundFPS], to: targets)
        XCTAssertEqual(plan.changedCount, 4)
        XCTAssertEqual(plan.unchangedCount, 1)
        XCTAssertEqual(plan.restartRequiredNames, ["ReadyBoot"])
        XCTAssertEqual(plan.immediateOnlyNames, ["ReadyLiveOnly"])
        XCTAssertEqual(plan.nextBootCount, 2)
        XCTAssertEqual(plan.pendingBootNames, ["ReadyBoot", "OfflineBoot", "StartingBoot"])

        let byName = Dictionary(uniqueKeysWithValues: plan.devices.map { ($0.name, $0) })
        XCTAssertEqual(byName["ReadyBoot"]?.effect, .restartRequired)
        XCTAssertEqual(byName["OfflineBoot"]?.effect, .nextBoot)
        XCTAssertEqual(byName["StartingBoot"]?.effect, .restartAfterBoot)
        XCTAssertEqual(byName["ReadyLiveOnly"]?.effect, .immediate)
        XCTAssertEqual(byName["UnchangedPending"]?.effect, .unchanged)
        XCTAssertEqual(byName["UnchangedPending"]?.statusText, "无新增变化（保留待生效）")

        // ReadyLiveOnly only changed backgroundFPS, so it must not be marked pending or restarted.
        XCTAssertEqual(lib.pending, Set(["ReadyBoot", "OfflineBoot", "StartingBoot", "UnchangedPending"]))
        XCTAssertNil(lib.profiles["UnchangedPending"])
        XCTAssertEqual(lib.profiles["ReadyLiveOnly"]?.dynamicFPS, true)
    }

    func testRuntimeOnlyBatchNeverMarksPendingAndNormalizesOptionalDefaults() throws {
        // Freshly decoded legacy profile where optional fields are nil.
        let rawJSON = #"{"cores":4,"memory":2048,"longEdge":1600,"shortEdge":900,"dpi":240,"orientation":"横屏","renderer":"auto","vulkan":true}"#
        let legacy = try JSONDecoder().decode(Profile.self, from: Data(rawJSON.utf8))

        var matchingDefaults = Profile()
        matchingDefaults.refresh = 60
        matchingDefaults.slim = true
        matchingDefaults.muteInBackground = false
        matchingDefaults.clipboardEnabled = false
        matchingDefaults.dynamicFPS = false
        matchingDefaults.backgroundFPS = 0

        let lib = Library()
        let noOpPlan = lib.previewBatch(
            matchingDefaults,
            fields: [.refresh, .slim, .muteInBackground, .clipboard, .backgroundFPS],
            targets: [BatchProfileTarget(name: "Legacy", current: legacy, state: .ready)]
        )
        XCTAssertEqual(noOpPlan.changedCount, 0)
        XCTAssertFalse(noOpPlan.canApply)

        var mutableLib = lib
        var liveDraft = Profile()
        liveDraft.backgroundFPS = 15
        liveDraft.dynamicFPS = false
        liveDraft.muteInBackground = true

        let livePlan = try mutableLib.applyBatch(
            liveDraft,
            fields: [.backgroundFPS, .muteInBackground],
            to: [BatchProfileTarget(name: "Legacy", current: legacy, state: .ready)]
        )
        XCTAssertEqual(livePlan.changedCount, 1)
        XCTAssertTrue(livePlan.restartRequiredNames.isEmpty)
        XCTAssertTrue(livePlan.pendingBootNames.isEmpty)
        XCTAssertTrue(mutableLib.pending.isEmpty)
        XCTAssertEqual(mutableLib.profiles["Legacy"]?.backgroundFPS, 15)
        XCTAssertEqual(mutableLib.profiles["Legacy"]?.muteInBackground, true)
    }

    func testCrossFieldConflictOnMergedDeviceBlocksEntireBatchAtomically() throws {
        let normal = Profile()
        var noVulkan = Profile()
        noVulkan.vulkan = false
        noVulkan.renderer = .swiftshader

        var hiDPI = Profile()
        hiDPI.longEdge = 2560
        hiDPI.shortEdge = 1440
        hiDPI.dpi = 480

        var lib = Library()
        lib.profiles["Normal"] = normal
        lib.profiles["NoVulkan"] = noVulkan
        lib.profiles["HiDPI"] = hiDPI

        // Draft itself is valid (vulkan = true, renderer = host), but merging only .renderer onto NoVulkan conflicts.
        var hostDraft = Profile()
        hostDraft.vulkan = true
        hostDraft.renderer = .host
        let vulkanTargets = [
            BatchProfileTarget(name: "Normal", current: normal, state: .offline),
            BatchProfileTarget(name: "NoVulkan", current: noVulkan, state: .offline)
        ]
        let conflictPlan = lib.previewBatch(hostDraft, fields: [.renderer], targets: vulkanTargets)
        XCTAssertFalse(conflictPlan.canApply)
        XCTAssertTrue(conflictPlan.validationIssue?.hasPrefix("NoVulkan：") == true)
        XCTAssertThrowsError(try lib.applyBatch(hostDraft, fields: [.renderer], to: vulkanTargets))
        // Atomic guarantee: Normal must remain untouched when NoVulkan fails validation.
        XCTAssertEqual(lib.profiles["Normal"]?.renderer, .auto)
        XCTAssertTrue(lib.pending.isEmpty)

        // Draft has 1280x720 @ 200 DPI (valid), but merging only .resolution onto HiDPI (480 DPI) violates >= 320 dp.
        let smallDraft = Profile.lightweight
        let dpiTargets = [
            BatchProfileTarget(name: "Normal", current: normal, state: .offline),
            BatchProfileTarget(name: "HiDPI", current: hiDPI, state: .offline)
        ]
        XCTAssertThrowsError(try lib.applyBatch(smallDraft, fields: [.resolution], to: dpiTargets))
        XCTAssertEqual(lib.profiles["Normal"]?.longEdge, 1600)

        // Selecting both .resolution and .dpi resolves the conflict cleanly.
        let resolved = try lib.applyBatch(smallDraft, fields: [.resolution, .dpi], to: dpiTargets)
        XCTAssertNil(resolved.validationIssue)
        XCTAssertEqual(lib.profiles["HiDPI"]?.shortEdge, 720)
        XCTAssertEqual(lib.profiles["HiDPI"]?.dpi, 200)
    }

    func testInvalidUnselectedDraftFieldDoesNotBlockSelectedValidFields() throws {
        var lib = Library()
        lib.profiles["A"] = Profile()

        var draft = Profile()
        draft.cores = 6
        draft.dpi = 999 // invalid, but .dpi is NOT selected

        let plan = try lib.applyBatch(draft, fields: [.cores], to: ["A"])
        XCTAssertNil(plan.validationIssue)
        XCTAssertEqual(lib.profiles["A"]?.cores, 6)
        XCTAssertEqual(lib.profiles["A"]?.dpi, 240)
        XCTAssertTrue(lib.pending.contains("A"))

        XCTAssertThrowsError(try lib.applyBatch(draft, fields: [], to: ["A"]))
        XCTAssertThrowsError(try lib.applyBatch(draft, fields: [.cores], to: [BatchProfileTarget]()))
    }
}
