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

    func testOwners_skeletonIndexThreads_shown() {
        let line = PerfLog.formatOwners(
            bgOn: false, bgBitmapKB: 0,
            bgLayerAttached: false, viewCount: 182,
            modelState: "loaded-ane", treesBuilt: 1,
            poolButtons: 38, stripButtons: 0,
            skeletonVCs: 12, dictIndex: "covering",
            rerankThreads: 7)
        XCTAssertTrue(line.contains("skel=12"))
        XCTAssertTrue(line.contains("dictIdx=covering"))
        XCTAssertTrue(line.contains("rrThreads=7"))
    }

    func testOwners_lineBounded() {
        let line = PerfLog.formatOwners(
            bgOn: true, bgBitmapKB: Int.max / 1024,
            bgLayerAttached: true, viewCount: Int.max,
            modelState: String(repeating: "x", count: 500))
        XCTAssertLessThanOrEqual(line.count, 200)
    }

    /// 2026-12-17 device cold-start log had no
    /// owners line at all (the installed 1.0.19 IPA
    /// predated the probe). summary() must always
    /// emit the line: n/a before the gear panel
    /// publishes, the published line after.
    func testSummary_alwaysContainsOwnersLine() {
        let saved = PerfLog.ownersLine
        defer { PerfLog.ownersLine = saved }
        PerfLog.ownersLine = ""
        XCTAssertTrue(
            PerfLog.summary()
                .split(separator: "\n")
                .contains("owners: n/a"),
            "empty state must still emit owners line")
        PerfLog.ownersLine = PerfLog.formatOwners(
            bgOn: false, bgBitmapKB: 0,
            bgLayerAttached: false, viewCount: 42,
            modelState: "unloaded")
        let lines = PerfLog.summary()
            .split(separator: "\n")
        XCTAssertTrue(
            lines.contains(
                "owners: engine=libime bg=off bgBitmap=0KB"
                    + " bgLayer=detached views=42"
                    + " model=unloaded trees=-1"
                    + " pool=-1 strip=-1 skel=-1"
                    + " dictIdx=? rrThreads=-1"),
            "published owners line missing: \(lines)")
    }
}
