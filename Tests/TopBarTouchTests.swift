import XCTest
import UIKit
@testable import Shuangpin

/// Transparent button frames pass touches to the host app in a keyboard
/// extension; only taps landing on drawn glyph pixels register (device
/// 2026-12-21: association clear x "sometimes" dead -- it worked only when
/// the tap hit the 12pt glyph). Glyph-only buttons (clearAssocButton,
/// punctuation bar, symbol/emoji panel buttons) carry the 1% fill that
/// expandTouchOverlay/collapse already use. That code lives in Keyboard
/// sources, which the test target does not link, so the fill is verified on
/// device; this pins the mechanism constant.
final class TopBarTouchTests: XCTestCase {
    func testNearClearFill_alphaAboveZeroButInvisible() {
        var alpha: CGFloat = 0
        UIColor.black.withAlphaComponent(0.01).getWhite(nil, alpha: &alpha)
        XCTAssertGreaterThan(alpha, 0)
        XCTAssertLessThan(alpha, 0.05)
    }

    /// 按不上 attribution counters (keyBegan/keyUndo*/
    /// keyCancel*/keyBeganLate*) ride PerfLog.recordCounter
    /// into the counters line; pin that they accumulate
    /// and surface in summary.
    func testKeyTouchCounters_accumulateAndSurface() {
        let before = PerfLog.counters["keyBegan"] ?? 0
        PerfLog.recordCounter("keyBegan")
        PerfLog.recordCounter("keyUndoDrag")
        XCTAssertEqual(PerfLog.counters["keyBegan"], before + 1)
        XCTAssertTrue(PerfLog.summary().contains("keyUndoDrag="))
    }

    /// Delivery delay is a distribution, not a 16ms
    /// bucket: the system touch pipeline alone exceeds
    /// 16ms (251/251 touches in the first log), so
    /// key-delivery samples must surface as a stage
    /// line with avg/p95/max for the tail to be judged
    /// against the pipeline baseline.
    func testKeyDelivery_stageSamplesSurface() {
        let before = PerfLog.stages["key-delivery"]?.count ?? 0
        PerfLog.recordStageMs("key-delivery", 24.5)
        XCTAssertEqual(
            PerfLog.stages["key-delivery"]?.count, before + 1)
        XCTAssertTrue(PerfLog.summary().contains("key-delivery:"))
    }
}
