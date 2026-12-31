import XCTest
@testable import Shuangpin

/// Typewriter linkage math (Shared): comb placement,
/// nearest-hairpin mapping, vertical rod
/// segmentation,
/// multi-finger reference counts, and the
/// press/release travel curves. The Metal
/// scene itself is keyboard-target only; CI
/// compile + device verify that half.
final class TypewriterLeverTests: XCTestCase {

    func testCombCenters_evenAcrossBand() {
        // 17 hairpins across the W-O band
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
        // it) clamp to the band-end hairpins.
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

    func testVerticalSegments_gapsAndContiguity() {
        let gaps: [Double] = [82.5, 135.5, 188.5]
        let pieces = TypewriterLeverMath
            .verticalSegments(
                topY: 16, bottomY: 238, gapYs: gaps)
        XCTAssertEqual(pieces.first?.y0 ?? 0, 16,
                       accuracy: 0.0001)
        XCTAssertEqual(pieces.last?.y1 ?? 0, 238,
                       accuracy: 0.0001)
        // 16->82.5 is 66.5 long, over the 64 cap,
        // so it splits in two: 5 pieces total.
        XCTAssertEqual(pieces.count, 5)
        for i in 1..<pieces.count {
            XCTAssertEqual(
                pieces[i].y0, pieces[i - 1].y1,
                accuracy: 0.0001)
        }
        for piece in pieces {
            XCTAssertLessThanOrEqual(
                piece.y1 - piece.y0, 64.001)
        }
        let stem = TypewriterLeverMath
            .verticalSegments(
                topY: 228, bottomY: 238, gapYs: gaps)
        XCTAssertEqual(stem.count, 1)
        let long = TypewriterLeverMath
            .verticalSegments(
                topY: 0, bottomY: 200, gapYs: [])
        XCTAssertGreaterThanOrEqual(long.count, 4)
        for piece in long {
            XCTAssertLessThanOrEqual(
                piece.y1 - piece.y0, 64.001)
        }
        XCTAssertTrue(TypewriterLeverMath
            .verticalSegments(
                topY: 100, bottomY: 100,
                gapYs: gaps).isEmpty)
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

    func testRefCounter_twoKeysOneHairpin() {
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
