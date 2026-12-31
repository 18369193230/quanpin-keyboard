import XCTest
@testable import Shuangpin

/// Typewriter linkage math (Shared): comb placement,
/// nearest-strip mapping, S-bend
/// strip shape, shaft rotation, link endpoints,
/// multi-finger reference counts, and the
/// press/release travel curves. The Metal
/// scene itself is keyboard-target only; CI
/// compile + device verify that half.
final class TypewriterLeverTests: XCTestCase {

    func testCombCenters_evenAcrossBand() {
        // 17 flat strips across the W-O band
        // (7 pitches of 36): pitch ~15.75pt.
        let start: Double = 56
        let end: Double = 56 + 7 * 36
        let centers = TypewriterLeverMath
            .combCenters(
                count: TypewriterLeverMath.combCount,
                bandStart: start, bandEnd: end)
        XCTAssertEqual(centers.count, 17)
        XCTAssertEqual(centers.first ?? 0, start,
                       accuracy: 0.0001)
        XCTAssertEqual(centers.last ?? 0, end,
                       accuracy: 0.0001)
        for i in 1..<centers.count {
            XCTAssertGreaterThan(
                centers[i], centers[i - 1])
            let step: Double =
                centers[i] - centers[i - 1]
            XCTAssertEqual(step, 252.0 / 16.0,
                           accuracy: 0.001)
        }
        XCTAssertTrue(TypewriterLeverMath
            .combCenters(
                count: 0, bandStart: 0,
                bandEnd: 10).isEmpty)
    }

    func testNearestCombIndex_edgesClamp() {
        let centers = TypewriterLeverMath
            .combCenters(
                count: 17, bandStart: 56,
                bandEnd: 56 + 7 * 36)
        // Q (left of the band) and P (right of
        // it) clamp to the band-end strips.
        XCTAssertEqual(
            TypewriterLeverMath.nearestCombIndex(
                x: 20, centers: centers), 0)
        XCTAssertEqual(
            TypewriterLeverMath.nearestCombIndex(
                x: 344, centers: centers), 16)
        XCTAssertEqual(
            TypewriterLeverMath.nearestCombIndex(
                x: 56, centers: centers), 0)
        XCTAssertEqual(
            TypewriterLeverMath.nearestCombIndex(
                x: 308, centers: centers), 16)
        XCTAssertEqual(
            TypewriterLeverMath.nearestCombIndex(
                x: 182, centers: centers), 8)
        var previous = 0
        for step in 0...40 {
            let x: Double = Double(step) * 9
            let index = TypewriterLeverMath
                .nearestCombIndex(
                    x: x, centers: centers) ?? -1
            XCTAssertGreaterThanOrEqual(
                index, previous)
            previous = index
        }
        XCTAssertNil(
            TypewriterLeverMath.nearestCombIndex(
                x: 100, centers: []))
    }

    func testStripPoints_sBendHeadToFoot() {
        let top: Double = 16
        let pivot: Double = 226
        let points = TypewriterLeverMath
            .stripPoints(topY: top, pivotY: pivot)
        XCTAssertEqual(points.count, 6)
        XCTAssertEqual(points.first?.y ?? 0, top,
                       accuracy: 0.0001)
        XCTAssertEqual(points.last?.y ?? 0, pivot,
                       accuracy: 0.0001)
        // Head and foot on the strip axis, mid
        // body offset by the subtle S bend.
        XCTAssertEqual(points.first?.x ?? 1, 0,
                       accuracy: 0.0001)
        XCTAssertEqual(points.last?.x ?? 1, 0,
                       accuracy: 0.0001)
        let maxOffset = points.map { $0.x }.max() ?? 0
        XCTAssertGreaterThan(maxOffset, 1.5)
        XCTAssertLessThan(maxOffset, 3)
        for i in 1..<points.count {
            XCTAssertGreaterThan(
                points[i].y, points[i - 1].y)
        }
        // Offset lookup: axis at head/foot, bend
        // offset mid-body, clamped outside.
        XCTAssertEqual(
            TypewriterLeverMath.stripOffsetX(
                atY: top, topY: top, pivotY: pivot),
            0, accuracy: 0.0001)
        let midY: Double = top + (pivot - top) * 0.62
        XCTAssertEqual(
            TypewriterLeverMath.stripOffsetX(
                atY: midY, topY: top, pivotY: pivot),
            maxOffset, accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.stripOffsetX(
                atY: pivot + 40, topY: top,
                pivotY: pivot),
            0, accuracy: 0.0001)
    }

    func testPivotRotation_headPressesIntoSlot() {
        XCTAssertEqual(
            TypewriterLeverMath.pivotAngle(k: 0), 0,
            accuracy: 0.0001)
        let angle = TypewriterLeverMath
            .pivotAngle(k: 1)
        XCTAssertLessThan(angle, -0.03)
        XCTAssertGreaterThan(angle, -0.09)
        // Head ~200pt above the shaft presses
        // into the body (negative z), arc drop
        // small.
        let height: Double = 200
        let arc = TypewriterLeverMath.headArc(
            height: height, k: 1)
        XCTAssertLessThan(arc.z, -7)
        XCTAssertGreaterThan(arc.z, -16)
        XCTAssertGreaterThanOrEqual(arc.dy, 0)
        XCTAssertLessThan(arc.dy, 3)
        let rest = TypewriterLeverMath.headArc(
            height: height, k: 0)
        XCTAssertEqual(rest.z, 0, accuracy: 0.0001)
        XCTAssertEqual(rest.dy, 0, accuracy: 0.0001)
    }

    func testLinkEndpoints_followBothEnds() {
        let stemEnd = (x: 100.0, y: 120.0)
        let attach = (x: 108.0, y: 150.0)
        let pivot: Double = 226
        let rest = TypewriterLeverMath
            .linkEndpoints(
                stemEnd: stemEnd, attach: attach,
                pivotY: pivot, keyK: 0, stripK: 0)
        XCTAssertEqual(rest.a.y, stemEnd.y,
                       accuracy: 0.0001)
        XCTAssertEqual(rest.b.y, attach.y,
                       accuracy: 0.0001)
        XCTAssertEqual(rest.b.z, 0, accuracy: 0.0001)
        let pressed = TypewriterLeverMath
            .linkEndpoints(
                stemEnd: stemEnd, attach: attach,
                pivotY: pivot, keyK: 1, stripK: 1)
        // Stem end sinks with the key; attach
        // point rides into the body.
        XCTAssertEqual(pressed.a.y, stemEnd.y + 3,
                       accuracy: 0.0001)
        XCTAssertLessThan(pressed.b.z, -2)
        XCTAssertEqual(pressed.b.x, attach.x,
                       accuracy: 0.0001)
    }

    func testRefCounter_twoKeysOneStrip() {
        var counter = LeverRefCounter<Int>()
        XCTAssertTrue(counter.press(4))
        XCTAssertFalse(counter.press(4))
        XCTAssertFalse(counter.release(4))
        XCTAssertEqual(counter.count(4), 1)
        XCTAssertTrue(counter.release(4))
        XCTAssertEqual(counter.count(4), 0)
    }

    func testRefCounter_unbalancedReleaseFloors() {
        var counter = LeverRefCounter<Int>()
        XCTAssertTrue(counter.release(2))
        XCTAssertEqual(counter.count(2), 0)
        XCTAssertTrue(counter.press(2))
        counter.reset()
        XCTAssertEqual(counter.count(2), 0)
    }

    func testTravelCurves_endpointsAndOvershoot() {
        XCTAssertEqual(
            TypewriterLeverMath.pressK(0), 0,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.pressK(1), 1,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.releaseK(0), 1,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.releaseK(1), 0,
            accuracy: 0.0001)
        // Press: slight overshoot past 1, never
        // wild, and already most of the way by
        // mid-animation (soft, not stiff).
        let pressSamples = (0...40).map {
            TypewriterLeverMath.pressK(
                Double($0) / 40)
        }
        let pressMax = pressSamples.max() ?? 0
        XCTAssertGreaterThan(pressMax, 1.01)
        XCTAssertLessThan(pressMax, 1.08)
        XCTAssertGreaterThan(
            TypewriterLeverMath.pressK(0.5), 0.8)
        // Release spring overshoot below rest.
        let samples = (0...40).map {
            TypewriterLeverMath.releaseK(
                Double($0) / 40)
        }
        let minK = samples.min() ?? 0
        XCTAssertLessThan(minK, -0.05)
        XCTAssertGreaterThan(minK, -0.25)
    }
}
