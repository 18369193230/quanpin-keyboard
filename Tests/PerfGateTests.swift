import XCTest
@testable import Shuangpin

/// 验收线进 CI (框架补强 5): compute p95 gate over
/// the fixture dictionary. Device acceptance line is
/// compute-sp<=8 p95 <= 18ms (13 Pro Max); the CI
/// simulator + fixture subset is a different machine
/// and a smaller dictionary, so this gate is a
/// regression tripwire, not the device line: it
/// prints the measured p95 and fails only on a
/// blow-up past the tripwire. Tighten from CI log
/// data, never from a guess.
final class PerfGateTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        EngineInvariantTests.setUp()
    }

    func testCompute_fixtureBuffers_p95Tripwire() {
        let buffers = [
            "kaimen", "shenme", "nihao", "pengyou",
            "laoshi", "xuexi", "zhongguo", "jintian",
            "zhongguoren", "womenshi", "daxuesheng",
            "jiejuefangan", "zhongguolishi",
            "jingjifazhan", "womendajia",
        ]
        // Warm caches, then time cold-ish rotations:
        // candidate cache hits would measure nothing,
        // so clear caches between rounds.
        for b in buffers {
            _ = QuanpinEngine.shared.candidates(for: b)
        }
        var samples: [Double] = []
        for _ in 0..<10 {
            QuanpinEngine.shared.clearCaches()
            for b in buffers {
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = QuanpinEngine.shared.candidates(for: b)
                samples.append(
                    (CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }
        }
        let sorted = samples.sorted()
        let p95 = sorted[min(sorted.count - 1,
                             Int(Double(sorted.count) * 0.95))]
        NSLog("PERF-GATE compute fixture p95=\(p95)ms "
              + "max=\(sorted.last ?? 0)ms n=\(sorted.count)")
        XCTAssertLessThanOrEqual(p95, 80.0,
                                 "compute p95=\(p95)ms tripwire")
    }
}
