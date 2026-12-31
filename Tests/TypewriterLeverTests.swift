import XCTest
@testable import Shuangpin

/// Typewriter mechanism math (Shared): the
/// per-key assembly motion (stem drop, spring
/// compression, fork/hammer angles, pull-link
/// endpoints) and press/release travel
/// curves. The Metal scene itself is
/// keyboard-target only; CI compile + device
/// verify that half.
final class TypewriterLeverTests: XCTestCase {

    func testStemDrop_restAndPressed() {
        XCTAssertEqual(
            TypewriterLeverMath.stemDrop(k: 0), 0,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.stemDrop(k: 1), 3.2,
            accuracy: 0.0001)
        XCTAssertLessThan(
            TypewriterLeverMath.stemDrop(k: 0.5),
            TypewriterLeverMath.stemDrop(k: 1))
    }

    func testSpring_compressesNeverFlat() {
        XCTAssertEqual(
            TypewriterLeverMath.springScaleY(k: 0),
            1, accuracy: 0.0001)
        let pressed = TypewriterLeverMath
            .springScaleY(k: 1)
        XCTAssertEqual(pressed, 0.58, accuracy: 0.0001)
        XCTAssertGreaterThan(pressed, 0.4)
        // Release overshoot stretches past rest.
        XCTAssertGreaterThan(
            TypewriterLeverMath.springScaleY(k: -0.14),
            1)
        // Monotonic in press travel.
        XCTAssertGreaterThan(
            TypewriterLeverMath.springScaleY(k: 0.3),
            TypewriterLeverMath.springScaleY(k: 0.8))
    }

    func testForkAndHammerAngles() {
        XCTAssertEqual(
            TypewriterLeverMath.forkAngle(k: 0), 0,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.forkAngle(k: 1),
            0.30, accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.hammerAngle(k: 0),
            0, accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.hammerAngle(k: 1),
            0.42, accuracy: 0.0001)
    }

    func testLinkEndpoints_restGeometry() {
        let rest = TypewriterLeverMath
            .linkEndpoints(k: 0)
        XCTAssertEqual(rest.a.x, 5.5, accuracy: 0.0001)
        XCTAssertEqual(rest.a.y, 7, accuracy: 0.0001)
        // Hammer attach rests at (2, 13).
        XCTAssertEqual(rest.b.x, 2, accuracy: 0.0001)
        XCTAssertEqual(rest.b.y, 13, accuracy: 0.0001)
    }

    func testLinkEndpoints_pressSinksAndLifts() {
        let rest = TypewriterLeverMath
            .linkEndpoints(k: 0)
        let pressed = TypewriterLeverMath
            .linkEndpoints(k: 1)
        // Fork end sinks with the stem.
        XCTAssertEqual(
            pressed.a.y - rest.a.y, 3.2,
            accuracy: 0.0001)
        // Hammer attach lifts (y down shrinks).
        XCTAssertLessThan(pressed.b.y, rest.b.y)
        // Both ends stay inside the key column.
        for end in [pressed.a, pressed.b] {
            XCTAssertLessThan(abs(end.x), 18)
        }
    }

    func testPressCurve_endpointsAndOvershoot() {
        XCTAssertEqual(
            TypewriterLeverMath.pressK(0), 0,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.pressK(1), 1,
            accuracy: 0.0001)
        // Finger-tracking (2026-12-31): press
        // lands in ~0.09s and the first frame
        // already carries visible travel.
        XCTAssertLessThanOrEqual(
            TypewriterLeverMath.pressDuration, 0.1)
        XCTAssertLessThanOrEqual(
            TypewriterLeverMath.releaseDuration, 0.3)
        let firstFrame = TypewriterLeverMath.pressK(
            (1 / 120)
                / TypewriterLeverMath.pressDuration)
        XCTAssertGreaterThan(firstFrame, 0.25)
        // Slight ease-out-back overshoot.
        var peak = 0.0
        for i in 0...20 {
            peak = max(peak, TypewriterLeverMath
                .pressK(Double(i) / 20))
        }
        XCTAssertGreaterThan(peak, 1)
        XCTAssertLessThan(peak, 1.1)
        // Clamped outside 0...1.
        XCTAssertEqual(
            TypewriterLeverMath.pressK(-1), 0,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.pressK(2), 1,
            accuracy: 0.0001)
    }

    func testReleaseCurve_endpointsAndBounce() {
        XCTAssertEqual(
            TypewriterLeverMath.releaseK(0), 1,
            accuracy: 0.0001)
        XCTAssertEqual(
            TypewriterLeverMath.releaseK(1), 0,
            accuracy: 0.0001)
        // Spring overshoot below rest.
        var trough = 1.0
        for i in 0...40 {
            trough = min(trough, TypewriterLeverMath
                .releaseK(Double(i) / 40))
        }
        XCTAssertLessThan(trough, 0)
        XCTAssertGreaterThan(trough, -0.25)
    }
}
