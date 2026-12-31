import XCTest
@testable import Shuangpin

/// Typewriter linkage math (Shared): comb placement,
/// nearest-strip mapping, hinged strip
/// shape, shaft rotation, link endpoints,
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

    func testStripPoints_hingedStraightHeadToFoot() {
        let top: Double = 16
        let pivot: Double = 226
        let points = TypewriterLeverMath
            .stripPoints(topY: top, pivotY: pivot)
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(points.first?.y ?? 0, top,
                       accuracy: 0.0001)
        XCTAssertEqual(points.last?.y ?? 0, pivot,
                       accuracy: 0.0001)
        // Straight rigid segments: every point
        // on the strip axis, hinge mid-strip
        // (GH row), rod never bends.
        for point in points {
            XCTAssertEqual(point.x, 0,
                           accuracy: 0.0001)
        }
        XCTAssertEqual(
            points[1].y,
            TypewriterLeverMath.hingeY(
                topY: top, pivotY: pivot),
            accuracy: 0.0001)
        for i in 1..<points.count {
            XCTAssertGreaterThan(
                points[i].y, points[i - 1].y)
        }
        XCTAssertTrue(points.allSatisfy {
            $0.x == 0
        })
    }

    func testPivotRotation_headPressesIntoSlot() {
        XCTAssertEqual(
            TypewriterLeverMath.pivotAngle(k: 0), 0,
            accuracy: 0.0001)
        let angle = TypewriterLeverMath
            .pivotAngle(k: 1)
        XCTAssertLessThan(angle, -0.03)
        XCTAssertGreaterThan(angle, -0.045)
        // Head ~200pt above the shaft presses
        // into the body (negative z), arc drop
        // small.
        let height: Double = 200
        let arc = TypewriterLeverMath.headArc(
            height: height, k: 1)
        XCTAssertLessThan(arc.z, -6)
        XCTAssertGreaterThan(arc.z, -9)
        XCTAssertGreaterThanOrEqual(arc.dy, 0)
        XCTAssertLessThan(arc.dy, 1)
        let rest = TypewriterLeverMath.headArc(
            height: height, k: 0)
        XCTAssertEqual(rest.z, 0, accuracy: 0.0001)
        XCTAssertEqual(rest.dy, 0, accuracy: 0.0001)
    }

    func testShadowEndpoints_physicalProjection() {
        // Fixed light (-70,110,460), back
        // plane z=-18: rest offset is
        // 70/460*18 right, 110/460*18 down.
        let rest = TypewriterLeverMath
            .shadowEndpoints(
                cx: 100, topY: 26, hingeY: 130,
                pivotY: 226, k: 0)
        XCTAssertEqual(rest.top.x, 102.74,
                       accuracy: 0.01)
        XCTAssertEqual(rest.top.y, 30.30,
                       accuracy: 0.01)
        XCTAssertEqual(rest.bottom.x, rest.top.x,
                       accuracy: 0.0001)
        XCTAssertEqual(rest.bottom.y, 230.30,
                       accuracy: 0.01)
        let pressed = TypewriterLeverMath
            .shadowEndpoints(
                cx: 100, topY: 26, hingeY: 130,
                pivotY: 226, k: 1)
        // Head pressed toward the plane:
        // its shadow closes left toward
        // the rod; foot only sinks, so
        // the shadow tilts and lengthens.
        XCTAssertLessThan(pressed.top.x,
                          rest.top.x - 1)
        XCTAssertGreaterThan(pressed.top.x, 100)
        XCTAssertEqual(
            pressed.bottom.y,
            rest.bottom.y
                + TypewriterLeverMath.stripSink,
            accuracy: 0.0001)
        XCTAssertEqual(pressed.bottom.x,
                       rest.bottom.x,
                       accuracy: 0.0001)
        let restLen = rest.bottom.y - rest.top.y
        let pressedLen = pressed.bottom.y
            - pressed.top.y
        XCTAssertGreaterThan(pressedLen, restLen)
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
        XCTAssertGreaterThan(
            pressed.b.y,
            attach.y + TypewriterLeverMath
                .stripSink)
        XCTAssertEqual(pressed.b.x, attach.x,
                       accuracy: 0.0001)
        // Pressed elbow: vertical drop then
        // horizontal run at the attach height
        // exactly -- no tilt at any travel
        // (global diagonal audit 2026-12-31).
        let elbow = TypewriterLeverMath
            .edgeHingeElbow(
                stemEnd: pressed.a,
                attach: (x: pressed.b.x,
                         y: pressed.b.y))
        XCTAssertEqual(elbow.x, pressed.a.x,
                       accuracy: 0.0001)
        XCTAssertEqual(elbow.y, pressed.b.y,
                       accuracy: 0.0001)
    }

    func testEdgeHingeElbow_straightSegments() {
        let elbow = TypewriterLeverMath
            .edgeHingeElbow(
                stemEnd: (x: 20.0, y: 90.0),
                attach: (x: 58.0, y: 130.0))
        // Vertical drop, then straight across:
        // no crooked diagonal.
        XCTAssertEqual(elbow.x, 20, accuracy: 0.0001)
        XCTAssertEqual(elbow.y, 130, accuracy: 0.0001)
    }

    func testKeyRoles_edgeSkipBare() {
        // Q W P / A S L / shift Z M delete
        let frames: [(x: Double, y: Double,
                      w: Double)] = [
            (20, 60, 34), (60, 60, 34),
            (340, 60, 34),
            (30, 113, 34), (70, 113, 34),
            (330, 113, 34),
            (26, 166, 52), (80, 166, 34),
            (280, 166, 34), (340, 166, 52),
            (40, 219, 60), (110, 219, 40),
            (180, 219, 180), (330, 219, 80),
        ]
        let roles = TypewriterLeverMath
            .keyRoles(frames: frames)
        // Every key drives a strip (full-key
        // audit, user 2026-12-31): edge =
        // Q/P, A/L, shift/delete and the
        // whole bottom row (space filtered
        // by width, drives via its hinges).
        XCTAssertEqual(
            roles.edge, [0, 2, 3, 5, 6, 9,
                         10, 11, 13])
        XCTAssertTrue(roles.skip.isEmpty)
        XCTAssertEqual(roles.bare, [7, 8])
    }

    func testEdgeAttachY_inRowGap() {
        // Horizontal edge link runs in the
        // gap below the cap, not across the
        // next row's caps.
        // +5: the pressed run's sink stays
        // inside the visible row gap
        // instead of sliding behind the
        // next row's caps.
        XCTAssertEqual(
            TypewriterLeverMath.edgeAttachY(
                capBottom: 88), 93, accuracy: 0.0001)
    }

    func testStripTilt_cancelsPerspectiveDrift() {
        // Band-end strip, 13 Pro Max
        // geometry: head press-in z=-8.88
        // pulled the screen x ~3.1pt toward
        // centre; tilt about the foot must
        // shift it back out by that amount,
        // mid-band strip stays untilted.
        let tilt = TypewriterLeverMath
            .stripTilt(baseX: -145.9,
                       headZ: -8.88, dist: 405.6,
                       height: 182)
        XCTAssertGreaterThan(tilt, 0)
        XCTAssertEqual(-sin(tilt) * 182,
                       -3.19, accuracy: 0.05)
        let right = TypewriterLeverMath
            .stripTilt(baseX: 148.8,
                       headZ: -8.88, dist: 405.6,
                       height: 182)
        XCTAssertLessThan(right, 0)
        XCTAssertEqual(-sin(right) * 182,
                       3.26, accuracy: 0.05)
        XCTAssertEqual(
            TypewriterLeverMath.stripTilt(
                baseX: 1.4, headZ: -8.88,
                dist: 405.6, height: 182),
            0, accuracy: 0.001)
        XCTAssertEqual(
            TypewriterLeverMath.stripTilt(
                baseX: -145.9, headZ: 0,
                dist: 405.6, height: 182), 0,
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
