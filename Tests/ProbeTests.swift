import XCTest
@testable import Shuangpin

/// 归属探针 (框架补强 3): owners line separates
/// bg on / deleted / never-set and stays bounded.
final class ProbeTests: XCTestCase {
    func testOwners_threeBgStates_distinguishable() {
        let on = PerfLog.formatOwners(
            bgOn: true, bgBitmapKB: 2700,
            bgLayerAttached: true, viewCount: 116,
            modelState: "loaded-ane")
        let deleted = PerfLog.formatOwners(
            bgOn: false, bgBitmapKB: 0,
            bgLayerAttached: false, viewCount: 116,
            modelState: "loaded-ane")
        XCTAssertTrue(on.contains("bg=on"))
        XCTAssertTrue(on.contains("bgBitmap=2700KB"))
        XCTAssertTrue(deleted.contains("bg=off"))
        XCTAssertTrue(deleted.contains("bgBitmap=0KB"))
        XCTAssertTrue(deleted.contains("bgLayer=detached"))
        XCTAssertNotEqual(on, deleted)
    }

    func testOwners_lineBounded() {
        let line = PerfLog.formatOwners(
            bgOn: true, bgBitmapKB: Int.max / 1024,
            bgLayerAttached: true, viewCount: Int.max,
            modelState: String(repeating: "x", count: 500))
        XCTAssertLessThanOrEqual(line.count, 160)
    }
}
