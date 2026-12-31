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
                (2...3).contains(mounds.count))
            for mound in mounds {
                XCTAssertGreaterThan(mound.height, 0)
                XCTAssertGreaterThanOrEqual(
                    mound.height, 8.0)
                XCTAssertLessThanOrEqual(
                    mound.height, 12.0)
                XCTAssertTrue(
                    abs(mound.xFrac) <= 0.23)
                XCTAssertGreaterThan(
                    mound.radiusFrac, 0)
                XCTAssertLessThanOrEqual(
                    mound.radiusFrac, 0.21)
                // Never crosses the key edge:
                // neighbours cannot join into
                // a cloud band.
                XCTAssertLessThanOrEqual(
                    abs(mound.xFrac)
                        + mound.radiusFrac, 0.46)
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

    func testMeltDrip_sparseAndBounded() {
        var drips = 0
        for i in 0..<200 {
            let seed = ChristmasMath.seed(
                title: "D\(i)", width: 36)
            for mi in 0..<3 {
                guard let drip = ChristmasMath
                    .meltDrip(
                        seed: seed,
                        moundIndex: mi)
                else { continue }
                drips += 1
                XCTAssertTrue(
                    abs(drip.dxFrac) <= 0.65)
                XCTAssertTrue(
                    (3...7).contains(drip.length))
                XCTAssertTrue(
                    (1.2...2.2).contains(
                        drip.width))
            }
        }
        // Roughly a third of mounds drip,
        // never all of them.
        XCTAssertTrue((120...300).contains(drips))
        // Deterministic per key + mound.
        let seed = ChristmasMath.seed(
            title: "G", width: 36)
        XCTAssertEqual(
            ChristmasMath.meltDrip(
                seed: seed, moundIndex: 0)?
                .length,
            ChristmasMath.meltDrip(
                seed: seed, moundIndex: 0)?
                .length)
    }

    func testBurstParticles_spreadAndLife() {
        let seed = ChristmasMath.seed(
            title: "H", width: 36)
        let specs = ChristmasMath.burstParticles(
            seed: seed, burst: 1, count: 30)
        XCTAssertEqual(specs.count, 30)
        for spec in specs {
            XCTAssertTrue(abs(spec.dx) <= 0.30)
            XCTAssertGreaterThan(spec.vy, 0)
            XCTAssertTrue(
                (0.55...0.85).contains(spec.life))
            XCTAssertTrue(
                (1.5...3.0).contains(spec.radius))
        }
        // A later burst on the same key differs.
        let again = ChristmasMath.burstParticles(
            seed: seed, burst: 2, count: 30)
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

    func testSpill_delayStrengthEnvelope() {
        // Spill delay near-zero: no ring-by-
        // ring bulb switching feel.
        XCTAssertEqual(
            ChristmasMath.spillDelay(distance: 0),
            0, accuracy: 0.001)
        XCTAssertLessThan(
            ChristmasMath.spillDelay(distance: 320),
            0.1)
        // Spill strength: one pitch clearly
        // weaker than the pressed key, two
        // pitches weaker still, far ~zero,
        // no floor.
        let ring = ChristmasMath
            .spillStrength(distance: 40)
        XCTAssertTrue((0.16...0.26).contains(ring))
        XCTAssertLessThan(
            ChristmasMath.spillStrength(
                distance: 80),
            ring)
        XCTAssertLessThan(
            ChristmasMath.spillStrength(
                distance: 900),
            0.01)
        // Wash alpha: pressed peak ~0.55
        // (0.82 too bright/flashy on
        // device), rest dark, spill wash
        // below pressed.
        XCTAssertTrue(
            (0.50...0.60).contains(
                ChristmasMath.glassGlowAlpha(
                    level: 1)))
        XCTAssertEqual(
            ChristmasMath.glassGlowAlpha(level: 0),
            0, accuracy: 0.001)
        XCTAssertLessThan(
            ChristmasMath.glassGlowAlpha(
                level: ring),
            ChristmasMath.glassGlowAlpha(
                level: 1))
        // Point glow contained in the key:
        // radius under key height, wide
        // keys capped (local source).
        let r = ChristmasMath
            .pointGlowRadius(
                width: 36, height: 54)
        XCTAssertTrue((30...38).contains(r))
        XCTAssertLessThan(r, 54)
        XCTAssertEqual(
            ChristmasMath.pointGlowRadius(
                width: 220, height: 54),
            38.88, accuracy: 0.01)
        // Envelope: dark, steep rise (full by
        // 6% of the 1.15s life, ~70ms, so the
        // glow tracks the finger), hold, fade.
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(0),
            0, accuracy: 0.001)
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(0.06),
            1, accuracy: 0.001)
        XCTAssertGreaterThan(
            ChristmasMath.glowEnvelope(0.015), 0.4)
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(0.3),
            1, accuracy: 0.001)
        XCTAssertEqual(
            ChristmasMath.glowEnvelope(1),
            0, accuracy: 0.001)
    }

    func testSnowfall_lanesAndPopulation() {
        let flakes = ChristmasMath.snowfallFlakes()
        XCTAssertEqual(
            flakes.count,
            ChristmasMath.snowfallCount)
        XCTAssertTrue((90...140).contains(flakes.count))
        let lanes = ChristmasMath.flakeLanes
        XCTAssertEqual(lanes.count, 3)
        // Depth gradient: near flakes bigger,
        // faster, more translucent than far.
        XCTAssertGreaterThan(
            lanes[2].diameterLo, lanes[0].diameterHi)
        XCTAssertGreaterThan(
            lanes[2].speedLo, lanes[0].speedHi)
        XCTAssertLessThan(lanes[2].alpha, lanes[0].alpha)
        XCTAssertTrue(
            (10...16).contains(lanes[2].diameterLo))
        XCTAssertTrue(
            (3...6).contains(lanes[0].diameterHi))
        var perLane = [0, 0, 0]
        for flake in flakes {
            perLane[flake.lane] += 1
            let lane = lanes[flake.lane]
            XCTAssertTrue(
                (lane.diameterLo...lane.diameterHi)
                    .contains(flake.diameter))
            XCTAssertTrue(
                (lane.speedLo...lane.speedHi)
                    .contains(flake.speed))
            XCTAssertTrue(
                (0...1).contains(flake.xFrac))
            XCTAssertTrue(
                (0...1).contains(flake.yFrac))
        }
        XCTAssertTrue(perLane.allSatisfy { $0 > 0 })
        XCTAssertGreaterThan(perLane[0], perLane[2])
        // Scaled population keeps the sum exact.
        XCTAssertEqual(
            ChristmasMath.snowfallFlakes(total: 74)
                .count, 74)
        XCTAssertEqual(
            ChristmasMath.snowfallFlakes(total: 0)
                .count, 0)
        // Deterministic: same specs every call.
        let again = ChristmasMath.snowfallFlakes()
        XCTAssertEqual(
            flakes.map(\.diameter),
            again.map(\.diameter))
    }

    func testFlakeState_wrapsAndFlips() {
        let flakes = ChristmasMath.snowfallFlakes()
        for flake in flakes {
            for t in [0.0, 3.7, 41.0, 1000.0] {
                let state = ChristmasMath.flakeState(
                    flake, time: t,
                    width: 390, height: 260)
                // Wrapped inside bounds + margin
                // (sway may push x a little past).
                XCTAssertTrue(
                    state.y >= -24 && state.y <= 284)
                XCTAssertTrue(
                    state.x >= -48 && state.x <= 438)
                XCTAssertTrue(
                    (0.62...1.0)
                        .contains(state.brightness))
            }
            // Falls: later sample lower or wrapped
            // back to the top, never sideways-only.
            let a = ChristmasMath.flakeState(
                flake, time: 10,
                width: 390, height: 260)
            let b = ChristmasMath.flakeState(
                flake, time: 11,
                width: 390, height: 260)
            XCTAssertTrue(
                b.y > a.y || b.y < a.y)
            if b.y > a.y {
                XCTAssertEqual(
                    b.y - a.y, flake.speed,
                    accuracy: 0.001)
            }
        }
    }

    func testSnowfallBudget_neverOverCeiling() {
        for staticCount in [0, 136, 300, 500, 544,
                            618, 700, 768] {
            let budget = ChristmasMath
                .snowfallBudget(
                    staticCount: staticCount,
                    ceiling: 768)
            XCTAssertLessThanOrEqual(
                staticCount + budget.flakes
                    + budget.particlePool,
                768)
            XCTAssertGreaterThanOrEqual(
                budget.flakes, 0)
            XCTAssertGreaterThanOrEqual(
                budget.particlePool, 0)
        }
        // Typical day scene: full population.
        let typical = ChristmasMath.snowfallBudget(
            staticCount: 300, ceiling: 768)
        XCTAssertEqual(
            typical.flakes,
            ChristmasMath.snowfallCount)
        XCTAssertGreaterThanOrEqual(
            typical.particlePool, 150)
    }

    func testPileRecovery_smoothNoPop() {
        XCTAssertEqual(
            ChristmasMath.pileRecovery(0),
            0.28, accuracy: 0.001)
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
