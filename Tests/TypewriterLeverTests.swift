import XCTest
@testable import Shuangpin

/// Typewriter linkage math (Shared): the 17-rod
/// W-O band mapping, multi-finger reference
/// counts, and the press/release travel curves.
/// The SceneKit scene itself is keyboard-target
/// only; CI compile + device verify that half.
final class TypewriterLeverTests: XCTestCase {

    /// 17 holes, start 1.46 pitch right of Q,
    /// spacing 0.38 pitch (pitch 36 for the test).
    private var holeX: [Double] {
        let start: Double = 18 + 36 * 1.46
        let step: Double = 36 * 0.38
        return (0..<17).map { start + step * Double($0) }
    }

    func testNearestRod_edgeKeysClampToBandEnds() {
        // Q centre and P centre sit outside the
        // W-O band; both map to the nearest end rod.
        XCTAssertEqual(
            TypewriterLeverMath.nearestRodIndex(
                holeX: holeX, x: 18), 0)
        XCTAssertEqual(
            TypewriterLeverMath.nearestRodIndex(
                holeX: holeX, x: 18 + 36 * 9), 16)
    }

    func testNearestRod_centreKeyAndTie() {
        XCTAssertEqual(
            TypewriterLeverMath.nearestRodIndex(
                holeX: holeX, x: holeX[8]), 8)
        // Exactly between two rods: left rod wins.
        let mid = (holeX[3] + holeX[4]) / 2
        XCTAssertEqual(
            TypewriterLeverMath.nearestRodIndex(
                holeX: holeX, x: mid), 3)
        XCTAssertNil(
            TypewriterLeverMath.nearestRodIndex(
                holeX: [], x: 10))
    }

    func testRefCounter_twoKeysOneRod() {
        var counter = LeverRefCounter<Int>()
        XCTAssertTrue(counter.press(4))
        // Second key on the same rod: no new
        // animation, and its release must not
        // drop the rod while the first holds.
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
        // Spring overshoot: dips below rest, but
        // only a little (no wild swing).
        let samples = (0...40).map {
            TypewriterLeverMath.releaseK(
                Double($0) / 40)
        }
        let minK = samples.min() ?? 0
        XCTAssertLessThan(minK, -0.05)
        XCTAssertGreaterThan(minK, -0.25)
    }
}
