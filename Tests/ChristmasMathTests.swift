import XCTest
@testable import Shuangpin

/// Christmas 3D decor math (Shared): seeded
/// snow distribution, burst ballistics, bulb
/// identity and the light-wave falloff. The
/// Metal scene itself is keyboard-target only;
/// CI compile + device verify that half.
final class ChristmasMathTests: XCTestCase {

    func testSeed_stableAndKeySpecific() {
        let a = ChristmasMath.seed(
            title: "Q", width: 36)
        XCTAssertEqual(
            a, ChristmasMath.seed(
                title: "Q", width: 36))
        XCTAssertNotEqual(
            a, ChristmasMath.seed(
                title: "W", width: 36))
        XCTAssertNotEqual(
            a, ChristmasMath.seed(
                title: "Q", width: 52))
    }

    func testSnowMounds_densityAndShape() {
        // Density 0: every key bare. Density 1:
        // every key carries 2-4 mounds on the
        // top edge, heights positive.
        for i in 0..<40 {
            let seed = ChristmasMath.seed(
                title: "K\(i)", width: 36)
            XCTAssertTrue(ChristmasMath.snowMounds(
                seed: seed, density: 0,
                thickness: 6).isEmpty)
            let mounds = ChristmasMath.snowMounds(
                seed: seed, density: 1,
                thickness: 6)
            XCTAssertTrue(
                (2...4).contains(mounds.count))
            for mound in mounds {
                XCTAssertGreaterThan(mound.height, 0)
                XCTAssertLessThanOrEqual(
                    mound.height, 7.0)
                XCTAssertTrue(
                    abs(mound.xFrac) <= 0.45)
                XCTAssertGreaterThan(
                    mound.radiusFrac, 0)
            }
        }
        // Shipped density: roughly six in ten
        // keys carry snow, never all of them.
        var carrying = 0
        for i in 0..<200 {
            let seed = ChristmasMath.seed(
                title: "T\(i)", width: 36)
            if !ChristmasMath.snowMounds(
                seed: seed, density: 0.62,
                thickness: 6).isEmpty {
                carrying += 1
            }
        }
        XCTAssertTrue((90...160).contains(carrying))
    }

    func testSnowMounds_deterministic() {
        let seed = ChristmasMath.seed(
            title: "G", width: 36)
        let a = ChristmasMath.snowMounds(
            seed: seed, density: 1, thickness: 6)
        let b = ChristmasMath.snowMounds(
            seed: seed, density: 1, thickness: 6)
        XCTAssertEqual(a.count, b.count)
        for (x, y) in zip(a, b) {
            XCTAssertEqual(x.xFrac, y.xFrac)
            XCTAssertEqual(x.height, y.height)
        }
    }

    func testBurstParticles_spreadAndLife() {
        let seed = ChristmasMath.seed(
            title: "H", width: 36)
        let specs = ChristmasMath.burstParticles(
            seed: seed, burst: 1, count: 14)
        XCTAssertEqual(specs.count, 14)
        for spec in specs {
            XCTAssertTrue(abs(spec.dx) <= 0.36)
            XCTAssertGreaterThan(spec.vy, 0)
            XCTAssertTrue(
                (0.38...0.58).contains(spec.life))
            XCTAssertTrue(
                (0.9...2.3).contains(spec.radius))
        }
        // A later burst on the same key differs.
        let again = ChristmasMath.burstParticles(
            seed: seed, burst: 2, count: 14)
        XCTAssertNotEqual(
            specs.map(\.vx), again.map(\.vx))
    }

    func testParticleState_risesFallsFades() {
        let spec = ChristmasMath.Particle(
            dx: 0, dy: 0, vx: 20, vy: 60, vz: 10,
            radius: 1.5, life: 0.5)
        let birth = ChristmasMath.particleState(
            spec, age: 0)
        XCTAssertEqual(birth.x, 0, accuracy: 0.001)
        XCTAssertEqual(birth.y, 0, accuracy: 0.001)
        XCTAssertEqual(birth.alpha, 1, accuracy: 0.001)
        // Mid-flight: up (negative y), moved out.
        let mid = ChristmasMath.particleState(
            spec, age: 0.15)
        XCTAssertLessThan(mid.y, 0)
        XCTAssertGreaterThan(mid.x, 0)
        XCTAssertGreaterThan(mid.z, 0)
        // End of life: faded out completely.
        let end = ChristmasMath.particleState(
            spec, age: 0.5)
        XCTAssertEqual(end.alpha, 0, accuracy: 0.001)
        let past = ChristmasMath.particleState(
            spec, age: 2)
        XCTAssertEqual(past.alpha, 0, accuracy: 0.001)
    }

    func testBulbHSB_stableHighSaturation() {
        for title in ["Q", "W", "E", "delete"] {
            let seed = ChristmasMath.seed(
                title: title, width: 36)
            let a = ChristmasMath.bulbHSB(seed: seed)
            let b = ChristmasMath.bulbHSB(seed: seed)
            XCTAssertEqual(a.hue, b.hue)
            XCTAssertTrue((0..<1).contains(a.hue))
            XCTAssertTrue(
                (0.72...1).contains(a.saturation))
            XCTAssertTrue(
                (0.88...1).contains(a.brightness))
        }
    }

    func testWave_delayStrengthEnvelope() {
        XCTAssertEqual(
            ChristmasMath.waveDelay(distance: 0),
            0, accuracy: 0.001)
        XCTAssertGreaterThan(
            ChristmasMath.waveDelay(distance: 200),
            ChristmasMath.waveDelay(distance: 40))
        // Pressed key peaks at the shipped
        // middle strength; far keys keep a
        // faint floor, never negative.
        XCTAssertEqual(
            ChristmasMath.waveStrength(distance: 0),
            0.65, accuracy: 0.001)
        XCTAssertLessThan(
            ChristmasMath.waveStrength(distance: 120),
            ChristmasMath.waveStrength(distance: 0))
        XCTAssertEqual(
            ChristmasMath.waveStrength(distance: 900),
            0.08, accuracy: 0.001)
        // Envelope: dark, rise, hold, fade.
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(0),
            0, accuracy: 0.001)
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(0.3),
            1, accuracy: 0.001)
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(1),
            0, accuracy: 0.001)
        XCTAssertTrue(
            ChristmasMath.glowEnvelope(0.7) > 0
                && ChristmasMath.glowEnvelope(0.7) < 1)
    }

    func testPileRecovery_smoothNoPop() {
        XCTAssertEqual(
            ChristmasMath.pileRecovery(0),
            0.45, accuracy: 0.001)
        XCTAssertEqual(
            ChristmasMath.pileRecovery(1),
            1, accuracy: 0.001)
        var previous = 0.0
        for step in 0...20 {
            let u = Double(step) / 20
            let value = ChristmasMath.pileRecovery(u)
            XCTAssertGreaterThanOrEqual(
                value, previous)
            previous = value
        }
    }
}
