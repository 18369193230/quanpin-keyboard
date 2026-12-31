import XCTest
@testable import Shuangpin

/// Typewriter linkage math (Shared): type-basket
/// hole assignment, segmented lever geometry,
/// multi-finger reference counts, and the
/// press/release travel curves. The Metal
/// scene itself is keyboard-target only; CI
/// compile + device verify that half.
final class TypewriterLeverTests: XCTestCase {

    func testHolePositions_monotonicBandEnds() {
        // 28 levers fanned into a 7-pitch band
        // (pitch 36): spacing ~9.33pt.
        let start: Double = 56
        let end: Double = 56 + 7 * 36
        let holes = TypewriterLeverMath
            .holePositions(
                count: 28, bandStart: start,
                bandEnd: end)
        XCTAssertEqual(holes.count, 28)
        XCTAssertEqual(holes.first ?? 0, start,
                       accuracy: 0.0001)
        XCTAssertEqual(holes.last ?? 0, end,
                       accuracy: 0.0001)
        for i in 1..<holes.count {
            XCTAssertGreaterThan(holes[i], holes[i - 1])
            let step: Double = holes[i] - holes[i - 1]
            XCTAssertEqual(step, 252.0 / 27.0,
                           accuracy: 0.001)
        }
        XCTAssertTrue(TypewriterLeverMath
            .holePositions(
                count: 0, bandStart: 0,
                bandEnd: 10).isEmpty)
    }

    func testLeverPoints_endpointsHingesSegments() {
        // Bottom-row letter (Z): foot below the
        // key, hinges at the two row gaps above,
        // head in its hole; no segment over-long.
        let gaps: [Double] = [82.5, 135.5, 188.5]
        let points = TypewriterLeverMath
            .leverPoints(
                footX: 74, footY: 190,
                holeX: 100, holeY: 15, gapYs: gaps)
        XCTAssertEqual(points.first?.x ?? 0, 74,
                       accuracy: 0.0001)
        XCTAssertEqual(points.first?.y ?? 0, 190,
                       accuracy: 0.0001)
        XCTAssertEqual(points.last?.x ?? 0, 100,
                       accuracy: 0.0001)
        XCTAssertEqual(points.last?.y ?? 0, 15,
                       accuracy: 0.0001)
        // At least two hinges on a long lever.
        XCTAssertGreaterThanOrEqual(points.count, 4)
        for i in 1..<points.count {
            XCTAssertLessThan(points[i].y,
                              points[i - 1].y)
            let dx: Double = points[i].x
                - points[i - 1].x
            let dy: Double = points[i].y
                - points[i - 1].y
            let len: Double = (dx * dx + dy * dy)
                .squareRoot()
            XCTAssertLessThanOrEqual(len, 58.001)
        }
        // Top-row edge key (Q): short lever still
        // gets a hinge via midpoint split, and
        // fans inward toward the band-end hole.
        let q = TypewriterLeverMath.leverPoints(
            footX: 20, footY: 84,
            holeX: 56, holeY: 15, gapYs: gaps)
        XCTAssertGreaterThanOrEqual(q.count, 3)
        XCTAssertGreaterThan(q[1].x, 20)
        XCTAssertLessThan(q[1].x, 56)
    }

    func testSegmentPhase_lagMonotonicEndpoints() {
        let count = 4
        for segment in 0..<count {
            XCTAssertEqual(
                TypewriterLeverMath.segmentPhase(
                    0, segment: segment,
                    count: count),
                0, accuracy: 0.0001)
            XCTAssertEqual(
                TypewriterLeverMath.segmentPhase(
                    1, segment: segment,
                    count: count),
                1, accuracy: 0.0001)
        }
        // Mid-animation the foot segment leads and
        // each higher segment lags behind it.
        let u: Double = 0.5
        var previous: Double = 2
        for segment in 0..<count {
            let phase = TypewriterLeverMath
                .segmentPhase(
                    u, segment: segment,
                    count: count)
            XCTAssertLessThan(phase, previous)
            previous = phase
        }
        // Monotonic in u for every segment.
        for segment in 0..<count {
            var last: Double = -1
            for step in 0...20 {
                let phase = TypewriterLeverMath
                    .segmentPhase(
                        Double(step) / 20,
                        segment: segment,
                        count: count)
                XCTAssertGreaterThanOrEqual(phase, last)
                last = phase
            }
        }
        // Angle shares: foot-heavy, sum to 1.
        let weights = TypewriterLeverMath
            .segmentWeights(count: count)
        XCTAssertEqual(weights.reduce(0, +), 1,
                       accuracy: 0.0001)
        XCTAssertGreaterThan(weights[0],
                             weights[count - 1])
    }

    func testRefCounter_twoFingersOneKey() {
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
