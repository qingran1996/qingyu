import XCTest
@testable import Engine

final class SchedulerTests: XCTestCase {
    func testSchedulePolicyClampingAndSummary() {
        let raw = SchedulePolicy(
            staggerSeconds: 99,
            protectLoad: true,
            cpuLimit: 40,
            gpuLimit: 99,
            pauseOnMemoryPressure: true,
            swapLimitMiB: 64,
            autoBackgroundEnergy: true
        )
        let clamped = raw.clamped
        XCTAssertEqual(clamped.staggerSeconds, 60)
        XCTAssertEqual(clamped.cpuLimit, 60)
        XCTAssertEqual(clamped.gpuLimit, 95)
        XCTAssertEqual(clamped.swapLimitMiB, 128)
        XCTAssertTrue(clamped.summary.contains("错峰 60 秒"))
        XCTAssertTrue(clamped.summary.contains("高负载自动节能"))

        let continuous = SchedulePolicy(staggerSeconds: -5).clamped
        XCTAssertEqual(continuous.staggerSeconds, 0)
        XCTAssertTrue(continuous.summary.contains("连续启动"))
    }

    func testLaunchGuardMemoryPressureAndSwapPauseImmediately() {
        let policy = SchedulePolicy()
        let warn = [SystemReading(cpu: 25, gpu: 30, swapMiB: 100, pressure: .warning)]
        XCTAssertEqual(
            LaunchGuard.evaluate(readings: warn, policy: policy, retries: 0, maxRetries: 3),
            .pause(reason: "Mac 内存压力偏高，已暂停新增启动")
        )

        let critical = [SystemReading(cpu: 20, gpu: 20, swapMiB: 100, pressure: .critical)]
        XCTAssertEqual(
            LaunchGuard.evaluate(readings: critical, policy: policy, retries: 0, maxRetries: 3),
            .pause(reason: "Mac 内存压力严重，已暂停新增启动")
        )

        let swapSpike = [
            SystemReading(cpu: 30, gpu: 40, swapMiB: 100, pressure: .normal),
            SystemReading(cpu: 35, gpu: 45, swapMiB: 380, pressure: .normal)
        ]
        if case .pause(let reason) = LaunchGuard.evaluate(readings: swapSpike, policy: policy, retries: 0, maxRetries: 3) {
            XCTAssertTrue(reason.contains("280 MiB"))
        } else {
            XCTFail("Expected swap growth pause")
        }

        var memOff = policy
        memOff.pauseOnMemoryPressure = false
        XCTAssertEqual(LaunchGuard.evaluate(readings: critical, policy: memOff), .proceed)
    }

    func testLaunchGuardCPUGPUCooldownAndPause() {
        let policy = SchedulePolicy(cpuLimit: 85, gpuLimit: 80)
        let highGPU = [SystemReading(cpu: nil, gpu: 82, swapMiB: 0, pressure: .normal)]
        if case .waitForLoad(let reason, let sec) = LaunchGuard.evaluate(readings: highGPU, policy: policy, retries: 1, maxRetries: 3) {
            XCTAssertEqual(sec, LaunchGuard.cooldownStepSeconds)
            XCTAssertTrue(reason.contains("GPU 82%"))
            XCTAssertFalse(reason.contains("CPU"))
        } else {
            XCTFail("Expected cooldown wait while retries remain")
        }

        if case .pause(let reason) = LaunchGuard.evaluate(readings: highGPU, policy: policy, retries: 3, maxRetries: 3) {
            XCTAssertTrue(reason.contains("已暂停新增启动"))
        } else {
            XCTFail("Expected pause once max retries reached")
        }

        let bothHigh = [SystemReading(cpu: 90, gpu: 85, pressure: .normal)]
        if case .pause(let reason) = LaunchGuard.evaluate(readings: bothHigh, policy: policy, retries: 0, maxRetries: 0) {
            XCTAssertTrue(reason.contains("CPU 90%"))
            XCTAssertTrue(reason.contains("GPU 85%"))
        } else {
            XCTFail("Expected immediate pause when maxRetries is 0")
        }

        var loadOff = policy
        loadOff.protectLoad = false
        XCTAssertEqual(LaunchGuard.evaluate(readings: bothHigh, policy: loadOff, retries: 0, maxRetries: 0), .proceed)
    }

    func testAutoBackgroundEnergyHysteresis() {
        var policy = SchedulePolicy(cpuLimit: 85, gpuLimit: 85, autoBackgroundEnergy: false)
        let overloaded = [SystemReading(cpu: 88, gpu: 50, pressure: .normal)]
        XCTAssertFalse(LaunchGuard.shouldAutoSaveEnergy(readings: overloaded, policy: policy, currentlyActive: false))

        policy.autoBackgroundEnergy = true
        XCTAssertTrue(LaunchGuard.shouldAutoSaveEnergy(readings: overloaded, policy: policy, currentlyActive: false))

        // Within 5% hysteresis band (80%...84.9%): do not activate fresh, but stay active once triggered.
        let borderline = [SystemReading(cpu: 82, gpu: 60, pressure: .normal)]
        XCTAssertFalse(LaunchGuard.shouldAutoSaveEnergy(readings: borderline, policy: policy, currentlyActive: false))
        XCTAssertTrue(LaunchGuard.shouldAutoSaveEnergy(readings: borderline, policy: policy, currentlyActive: true))

        let recovered = [SystemReading(cpu: 72, gpu: 70, pressure: .normal)]
        XCTAssertFalse(LaunchGuard.shouldAutoSaveEnergy(readings: recovered, policy: policy, currentlyActive: true))

        let pressureWarn = [SystemReading(cpu: 30, gpu: 30, pressure: .warning)]
        XCTAssertTrue(LaunchGuard.shouldAutoSaveEnergy(readings: pressureWarn, policy: policy, currentlyActive: false))
    }

    func testGroupsPolicyResolutionAndLegacyCompatibility() throws {
        let legacy = #"{"favorites":{},"templates":{},"profiles":{},"pending":[],"standard":{"shortEdge":900,"memory":2048,"cores":4,"orientation":"横屏","renderer":"auto","dpi":240,"longEdge":1600,"vulkan":true}}"#
        var lib = try JSONDecoder().decode(Library.self, from: Data(legacy.utf8))
        XCTAssertEqual(lib.schedule, SchedulePolicy())
        XCTAssertTrue(lib.groups.isEmpty)
        XCTAssertEqual(lib.windowLayout, .smartGrid)

        XCTAssertThrowsError(try lib.createGroup(name: "   "))
        XCTAssertThrowsError(try lib.createGroup(name: String(repeating: "组", count: 25)))
        let mainGroup = try lib.createGroup(name: " 主力组 ", mode: .dynamic, mute: .mute, staggerSeconds: 12, layout: .focusPrimary)
        XCTAssertEqual(mainGroup.name, "主力组")
        XCTAssertThrowsError(try lib.createGroup(name: "主力组"))

        let farmGroup = try lib.createGroup(name: "挂机组", mode: .fifteen, mute: .inherit)
        lib.assign(["Island_1", "Island_2"], to: mainGroup.id)
        lib.assign(["Island_3"], to: farmGroup.id)

        let all = ["Island_1", "Island_2", "Island_3", "Island_4"].map { Device(name: $0) }
        XCTAssertEqual(lib.devices(in: mainGroup.id, from: all).map(\.name), ["Island_1", "Island_2"])
        XCTAssertEqual(lib.devices(in: nil, from: all).map(\.name), ["Island_4"])
        XCTAssertEqual(PolicyResolver.effectiveStagger(devices: ["Island_1", "Island_2"], library: lib), 12)
        XCTAssertEqual(PolicyResolver.effectiveStagger(devices: ["Island_1", "Island_3"], library: lib), 8)

        // Copy and rename preserve group membership.
        lib.transfer(from: "Island_1", to: "Island_1_copy", rename: false)
        XCTAssertEqual(lib.group(for: "Island_1_copy")?.id, mainGroup.id)
        lib.transfer(from: "Island_3", to: "Island_3_renamed", rename: true)
        XCTAssertNil(lib.group(for: "Island_3"))
        XCTAssertEqual(lib.group(for: "Island_3_renamed")?.id, farmGroup.id)

        // Priority: SessionMode > Group > AutoEnergy > Saved, without mutating saved hardware.
        var saved = Profile.lightweight
        saved.muteInBackground = false
        let fromGroup = PolicyResolver.resolve(saved: saved, session: nil, group: mainGroup, autoEnergy: false)
        XCTAssertEqual(fromGroup.profile?.dynamicFPS, true)
        XCTAssertEqual(fromGroup.profile?.muteInBackground, true)
        XCTAssertEqual(fromGroup.profile?.memory, 1792)
        XCTAssertEqual(fromGroup.source, "分组「主力组」")

        let sessionOverride = PolicyResolver.resolve(saved: saved, session: .thirty, group: mainGroup, autoEnergy: true)
        XCTAssertEqual(sessionOverride.profile?.dynamicFPS, false)
        XCTAssertEqual(sessionOverride.profile?.backgroundFPS, 30)
        XCTAssertEqual(sessionOverride.profile?.muteInBackground, true)
        XCTAssertEqual(sessionOverride.source, "临时策略")

        let autoOnly = PolicyResolver.resolve(saved: saved, session: nil, group: nil, autoEnergy: true)
        XCTAssertEqual(autoOnly.profile?.dynamicFPS, true)
        XCTAssertEqual(autoOnly.profile?.muteInBackground, false)
        XCTAssertEqual(autoOnly.source, "高负载保护")

        // Round-trip encode/decode and delete cleanup.
        let roundTrip = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(lib))
        XCTAssertEqual(roundTrip.groups.count, 2)
        XCTAssertEqual(roundTrip.group(for: "Island_1")?.name, "主力组")

        lib.deleteGroup(id: mainGroup.id)
        XCTAssertNil(lib.group(for: "Island_1"))
        XCTAssertEqual(lib.devices(in: nil, from: all).map(\.name), ["Island_1", "Island_2", "Island_3", "Island_4"])
    }

    func testWindowLayoutMultiMonitorAndModes() {
        // External monitor positioned above primary screen (primary height = 900, external y: 900...1980).
        let externalVisible = CGRect(x: -200, y: 900, width: 1920, height: 1055)
        let workspace = WindowLayout.quartzWorkspace(visibleFrame: externalVisible, primaryScreenHeight: 900, inset: 10)
        XCTAssertEqual(workspace, CGRect(x: -190, y: -1045, width: 1900, height: 1035))

        // Portrait apps on landscape display prefer side-by-side columns over stacked rows.
        let portraits = [
            WindowLayoutItem(name: "P_1", contentWidth: 900, contentHeight: 1600),
            WindowLayoutItem(name: "P_2", contentWidth: 900, contentHeight: 1600),
            WindowLayoutItem(name: "P_3", contentWidth: 900, contentHeight: 1600)
        ]
        let grid = WindowLayout.bestGrid(for: portraits, in: CGRect(x: 0, y: 25, width: 1600, height: 950))
        XCTAssertEqual(grid.columns, 3)
        XCTAssertEqual(grid.rows, 1)

        // Natural sorting and group priority.
        let mixed = [
            WindowLayoutItem(name: "Island_10", contentWidth: 1600, contentHeight: 900, groupIndex: 0),
            WindowLayoutItem(name: "Island_2", contentWidth: 1600, contentHeight: 900, groupIndex: 0),
            WindowLayoutItem(name: "Ungrouped_1", contentWidth: 1600, contentHeight: 900, groupIndex: nil, isPrimary: true),
            WindowLayoutItem(name: "Other_1", contentWidth: 1600, contentHeight: 900, groupIndex: 1)
        ]
        XCTAssertEqual(WindowLayout.ordered(mixed, mode: .smartGrid).map(\.name),
                       ["Island_2", "Island_10", "Other_1", "Ungrouped_1"])
        XCTAssertEqual(WindowLayout.ordered(mixed, mode: .focusPrimary).first?.name, "Ungrouped_1")

        let screenArea = CGRect(x: 8, y: 33, width: 1500, height: 900)
        for mode in WindowLayoutMode.allCases {
            let placed = WindowLayout.arrange(mixed, in: screenArea, mode: mode)
            XCTAssertEqual(placed.count, 4)
            for item in placed {
                XCTAssertGreaterThan(item.frame.width, 100)
                XCTAssertGreaterThan(item.frame.height, 100)
                XCTAssertGreaterThanOrEqual(item.frame.minX, screenArea.minX - 1)
                XCTAssertGreaterThanOrEqual(item.frame.minY, screenArea.minY - 1)
                XCTAssertLessThanOrEqual(item.frame.maxX, screenArea.maxX + 1)
                XCTAssertLessThanOrEqual(item.frame.maxY, screenArea.maxY + 1)
            }
            if mode == .focusPrimary {
                let primaryArea = placed[0].frame.width * placed[0].frame.height
                let auxArea = placed[1].frame.width * placed[1].frame.height
                XCTAssertGreaterThan(primaryArea, auxArea)
            }
        }
    }
}
