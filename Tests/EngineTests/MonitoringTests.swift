import XCTest
@testable import Engine

final class MonitoringTests: XCTestCase {
    func testAndroid15Layers() {
        let list = """
        RequestedLayerState{ActivityRecord{42 com.test/.Main#55}
        RequestedLayerState{com.test/.Main#12 parentId=10}
        RequestedLayerState{com.test/.Main#215 parentId=10}
        RequestedLayerState{abc ActivityRecordInputSink com.test/.Main#24}
        SurfaceView[com.test/.Main](BLAST)#44
        com.test/.Main'; echo bad
        com.test.other/.Main#5
        """
        XCTAssertEqual(Android.frameLayers(list, app: "com.test"), ["SurfaceView[com.test/.Main](BLAST)#44", "com.test/.Main#215", "com.test/.Main#12"])
    }

    func testSpikeAndIdlePolling() {
        XCTAssertFalse(SamplingPolicy.capture(cpu: 250, previous: 90, elapsed: 120))
        XCTAssertFalse(SamplingPolicy.capture(cpu: 250, previous: 200, elapsed: 59))
        XCTAssertTrue(SamplingPolicy.capture(cpu: 250, previous: 200, elapsed: 60))
        XCTAssertFalse(SamplingPolicy.guest(selected: false, policy: false, elapsed: 20))
        XCTAssertTrue(SamplingPolicy.guest(selected: false, policy: true, elapsed: 5))
        XCTAssertTrue(SamplingPolicy.guest(selected: true, policy: false, elapsed: 5))
        XCTAssertTrue(SamplingPolicy.guest(selected: false, policy: false, elapsed: 30))
    }

    func testProcessNamesWithoutArguments() {
        let data = """
        PID USER PR NI VIRT RES SHR S[%CPU] %MEM TIME+ ARGS
        3056 u0_a207 10 -10 37G 839M 103M S 18.5 42.4 4:01.83 com.test --private
        420 shell 20 0 10G 7M 3M R 1.0 0.1 0:00.01 top
        """
        XCTAssertEqual(Android.processSummary(data), ["com.test 18.5%"])
    }
}
