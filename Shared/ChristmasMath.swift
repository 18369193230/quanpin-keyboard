import Foundation

/// Pure math for the Christmas 3D decor
/// (snow mounds, burst particles, bulb wave),
/// kept in Shared so the seeded distribution,
/// particle ballistics and glow falloff are
/// unit-testable. The Metal scene itself lives
/// in the keyboard target (ChristmasMetal.swift)
/// and can only be verified by CI compile +
/// device. All randomness is seeded per key:
/// same key, same snow and same bulb colour
/// every redraw, matching the 2D decor seeds.
enum ChristmasMath {
    /// Same FNV seed the 2D decor uses
    /// (KeyDecorLayers.refresh): title bytes plus
    /// a width bucket, so a key's 3D snow/bulb
    /// matches its 2D fallback identity.
    static func seed(title: String,
                     width: Double) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        for byte in title.utf8 {
            hash = (hash ^ UInt64(byte))
                &* 1099511628211
        }
        let bucket = UInt64(max(width.rounded(), 0))
        hash ^= bucket &* 2654435761
        return hash
    }

    /// Deterministic stream from a seed. Same
    /// LCG shape as the 2D decor renderer.
    struct RNG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005
                &+ 1442695040888963407
            return Double(state >> 33)
                / Double(1 << 31)
        }
        mutating func range(
            _ lo: Double, _ hi: Double
        ) -> Double { lo + next() * (hi - lo) }
    }

    /// One snow mound on a keycap top edge.
    /// xFrac/radiusFrac are fractions of the
    /// (capped) key width, height in points.
    struct Mound {
        var xFrac: Double
        var radiusFrac: Double
        var height: Double
    }

    /// Snow load for one key: `density` is the
    /// share of keys carrying snow at all (the
    /// rest stay bare, sparse not uniform --
    /// user 2026-12-30). Carrying keys get 2-4
    /// uneven mounds on the cap face; amount
    /// rolls per key so some are a dusting and
    /// some a thick pile. Empty = bare key.
    static func snowMounds(
        seed: UInt64, density: Double,
        thickness: Double
    ) -> [Mound] {
        var rng = RNG(state: seed | 1)
        guard rng.next() < density else { return [] }
        let amount = rng.range(0.7, 1.1)
        let count = 2 + Int(rng.next() * 2)
        var mounds: [Mound] = []
        for i in 0..<count {
            let slot = count > 1
                ? Double(i) / Double(count - 1)
                : 0.5
            // Strictly inside one key (user
            // 2026-12-31 device verdict: mounds
            // crossed keys and joined into a
            // cloud band): centre within
            // +/-0.22 of key width, radius at
            // most ~1/5 key width, and centre
            // + radius never past 0.46, so
            // neighbours can never merge.
            let x = -0.20 + slot * 0.40
                + rng.range(-0.03, 0.03)
            let wanted = rng.range(0.13, 0.19)
                * (0.8 + amount * 0.3)
            let radius = min(
                wanted, 0.46 - abs(x))
            // Thick pile with real volume
            // (user 2026-12-31: flat cloud
            // sticker): 8-12pt tall at
            // shipped thickness 6, amount
            // still varies per key.
            let base = thickness * 1.75
            let height = base * amount
                * rng.range(0.88, 1.08)
            mounds.append(Mound(
                xFrac: x, radiusFrac: radius,
                height: min(max(height, 8), 12)))
        }
        return mounds
    }

    /// Semi-melted drip hanging off one
    /// mound's edge (user 2026-12-31: snow
    /// piled on the cap, half-melted look).
    /// dxFrac is relative to the mound
    /// radius; length/width in points.
    struct MeltDrip {
        var dxFrac: Double
        var length: Double
        var width: Double
    }

    /// About a third of mounds carry one
    /// melt drip; seeded per key + mound so
    /// the same keys drip every redraw.
    static func meltDrip(
        seed: UInt64, moundIndex: Int
    ) -> MeltDrip? {
        var rng = RNG(
            state: seed
                ^ (UInt64(max(moundIndex, 0) + 1)
                    &* 0xA24BAED4963EE407))
        guard rng.next() < 0.35 else {
            return nil
        }
        return MeltDrip(
            dxFrac: rng.range(-0.65, 0.65),
            length: rng.range(3, 7),
            width: rng.range(1.2, 2.2))
    }

    /// One burst particle's launch spec, in
    /// view points / seconds. The scene pools
    /// a fixed number of these per burst and
    /// integrates gravity itself; specs are
    /// pure so the spread is testable.
    struct Particle {
        var dx: Double
        var dy: Double
        var vx: Double
        var vy: Double
        var vz: Double
        var radius: Double
        var life: Double
    }

    /// Snow shatter burst: particles start
    /// spread along the pile, fly outward and
    /// up, then gravity takes them. `burst`
    /// reseeds so repeated presses on the same
    /// key do not replay the identical burst.
    static func burstParticles(
        seed: UInt64, burst: Int, count: Int
    ) -> [Particle] {
        var rng = RNG(
            state: seed
                ^ (UInt64(max(burst, 0) + 1)
                    &* 0x9E3779B97F4A7C15))
        var out: [Particle] = []
        for _ in 0..<max(count, 0) {
            let dx = rng.range(-0.30, 0.30)
            let side = dx >= 0 ? 1.0 : -1.0
            out.append(Particle(
                dx: dx,
                dy: rng.range(-4, 3),
                vx: side * rng.range(20, 78),
                vy: rng.range(60, 128),
                vz: rng.range(10, 48),
                radius: rng.range(1.5, 3.0),
                life: rng.range(0.55, 0.85)))
        }
        return out
    }

    /// Particle position at age t (seconds),
    /// y down in view points: launch up (-y),
    /// gravity pulls back down. Returns the
    /// offset from the launch point and the
    /// remaining alpha (1 at birth, 0 at end
    /// of life, held then faded).
    static func particleState(
        _ p: Particle, age: Double
    ) -> (x: Double, y: Double, z: Double,
          alpha: Double) {
        let t = max(age, 0)
        let gravity = 340.0
        let x = p.vx * t
        let y = -p.vy * t
            + 0.5 * gravity * t * t
        let z = p.vz * t
        let u = p.life > 0 ? t / p.life : 1
        let alpha = u >= 1 ? 0
            : u < 0.6 ? 1 : 1 - (u - 0.6) / 0.4
        return (x, y, z, alpha)
    }

    /// Bulb colour identity: full-wheel hue,
    /// high saturation/brightness, stable per
    /// key (user 2026-12-31). Same seeded stream
    /// as the 2D bulb so fallback and 3D agree.
    static func bulbHSB(
        seed: UInt64
    ) -> (hue: Double, saturation: Double,
          brightness: Double) {
        var rng = RNG(
            state: seed ^ 0x9E3779B97F4A7C15)
        let hue = rng.next()
        let saturation = rng.range(0.72, 1)
        let brightness = rng.range(0.88, 1)
        return (hue, saturation, brightness)
    }

    /// Night light semantics (user
    /// 2026-12-31): only the pressed key
    /// lights its own bulb; light spills
    /// through the glass onto neighbours
    /// with natural distance falloff --
    /// neighbours do NOT light their own
    /// bulbs. Spill delay is near-zero
    /// (max ~0.08s across the board) so
    /// it reads as one light source
    /// brightening, not ring-by-ring
    /// bulbs switching on. Spill strength
    /// at one pitch (~40pt) is a fraction
    /// of the pressed key, less at two
    /// pitches, near zero far away, no
    /// floor. Toned down 2026-12-31
    /// (whole board washed pink-brown on
    /// device): one pitch ~0.21, two
    /// pitches ~0.13.
    static func spillDelay(distance: Double)
        -> Double {
        max(distance, 0) / 4000
    }

    static func spillStrength(
        distance: Double
    ) -> Double {
        let d = max(distance, 0)
        return 0.35 * exp(-d / 80)
    }

    /// Whole-key glass wash alpha for a
    /// wave level: pressed key peaks at
    /// 0.55 (light through glass; 0.82
    /// read too bright/flashy on device
    /// 2026-12-31), neighbours scale
    /// down with their strength.
    static func glassGlowAlpha(
        level: Double
    ) -> Double {
        0.55 * min(max(level, 0), 1)
    }

    /// Point-source glow radius for a key:
    /// centred on the bulb, emitting
    /// outward past the cap but contained
    /// (user 2026-12-31: light does spill
    /// out, but restrained -- source
    /// bright, fast clean falloff, limited
    /// range, never a uniform fog washing
    /// the board). Steep shader falloff
    /// kills it well inside this radius;
    /// wide keys cap so the light stays a
    /// local source at the bulb end.
    static func pointGlowRadius(
        width: Double, height: Double
    ) -> Double {
        min(width * 0.95, height * 0.72, 42)
    }

    /// Glow envelope over the wave's life
    /// (1.15s in the scene): steep sqrt rise
    /// to full by 6% (~70ms; the old linear
    /// 15% rise took ~172ms and read as lag,
    /// user 2026-12-31), hold to 45%, fade
    /// out by 100%. u is normalised age after
    /// the spill delay.
    static func glowEnvelope(_ u: Double)
        -> Double {
        let t = min(max(u, 0), 1)
        if t < 0.06 { return (t / 0.06).squareRoot() }
        if t < 0.45 { return 1 }
        return 1 - (t - 0.45) / 0.55
    }

    /// Snow pile recovery after a press: the
    /// pile sinks on press and re-accumulates
    /// smoothly (ease-out, no pop). u is
    /// normalised time since release; returns
    /// the pile height scale 0.28 -> 1.
    static func pileRecovery(_ u: Double)
        -> Double {
        let t = min(max(u, 0), 1)
        let eased = 1 - (1 - t) * (1 - t)
        return 0.28 + 0.72 * eased
    }

    // MARK: - Falling snowfall (3D)

    /// One depth lane of the falling snowfall
    /// (user 2026-12-31: redraw the falling
    /// snow in the 3D engine). Far flakes are
    /// small and solid, near flakes large and
    /// translucent -- the size/alpha/speed
    /// gradient across lanes is the depth cue,
    /// z only separates them from the caps.
    struct FlakeLane {
        var share: Double
        var diameterLo: Double
        var diameterHi: Double
        var alpha: Double
        var speedLo: Double
        var speedHi: Double
        var sway: Double
        var z: Double
    }

    /// Far / mid / near lanes. Diameters in
    /// points, speeds in points per second,
    /// sway amplitude in points.
    static let flakeLanes: [FlakeLane] = [
        FlakeLane(
            share: 0.47, diameterLo: 3,
            diameterHi: 6, alpha: 0.95,
            speedLo: 22, speedHi: 34,
            sway: 6, z: 14),
        FlakeLane(
            share: 0.34, diameterLo: 6,
            diameterHi: 10, alpha: 0.8,
            speedLo: 36, speedHi: 52,
            sway: 10, z: 24),
        FlakeLane(
            share: 0.19, diameterLo: 10,
            diameterHi: 16, alpha: 0.5,
            speedLo: 55, speedHi: 80,
            sway: 16, z: 38),
    ]

    /// Default flake population. The scene may
    /// ask for fewer when the static decor
    /// instance count leaves less headroom
    /// under the renderer's instance ceiling.
    static let snowfallCount = 118

    /// One falling flake's seeded spec.
    /// Positions are fractions of the keyboard
    /// bounds; motion is a pure function of
    /// time (flakeState), so flakes recycle by
    /// wrapping, never by respawn allocation.
    struct Flake {
        var lane: Int
        var xFrac: Double
        var yFrac: Double
        var diameter: Double
        var speed: Double
        var swayAmp: Double
        var swayFreq: Double
        var phase: Double
        var flipSpeed: Double
        var spin: Double
        var shaded: Bool
    }

    /// Seeded flake population, lane counts
    /// scaled from `total` by lane share
    /// (rounding keeps the sum exact).
    static func snowfallFlakes(
        total: Int = snowfallCount
    ) -> [Flake] {
        let wanted = max(total, 0)
        var counts: [Int] = []
        var assigned = 0
        for (index, lane) in flakeLanes.enumerated() {
            let count: Int
            if index == flakeLanes.count - 1 {
                count = wanted - assigned
            } else {
                let raw = Double(wanted) * lane.share
                count = Int(raw.rounded())
            }
            counts.append(max(count, 0))
            assigned += max(count, 0)
        }
        var rng = RNG(state: 0x534E4F57464C414B)
        var flakes: [Flake] = []
        for (laneIndex, lane) in flakeLanes.enumerated() {
            for _ in 0..<counts[laneIndex] {
                let diameter = rng.range(
                    lane.diameterLo, lane.diameterHi)
                let speed = rng.range(
                    lane.speedLo, lane.speedHi)
                let swayAmp = lane.sway
                    * rng.range(0.6, 1.15)
                flakes.append(Flake(
                    lane: laneIndex,
                    xFrac: rng.next(),
                    yFrac: rng.next(),
                    diameter: diameter,
                    speed: speed,
                    swayAmp: swayAmp,
                    swayFreq: rng.range(0.5, 1.1),
                    phase: rng.range(0, 6.283185307),
                    flipSpeed: rng.range(0.7, 2.0)
                        * (rng.next() < 0.5 ? -1 : 1),
                    spin: rng.range(-0.6, 0.6),
                    shaded: rng.next() < 0.35))
            }
        }
        return flakes
    }

    /// Flake position/appearance at time `t`
    /// (seconds, any epoch) inside bounds of
    /// the given size, y down in view points.
    /// Falls at lane speed, wraps past the
    /// bottom back to the top, sways sideways
    /// on its own sine phase, and flips about
    /// its horizontal axis: brightness follows
    /// |cos(flip)| so a flake dims edge-on and
    /// flashes face-on, like real snow.
    static func flakeState(
        _ flake: Flake, time t: Double,
        width: Double, height: Double
    ) -> (x: Double, y: Double, flip: Double,
          spinAngle: Double, brightness: Double) {
        let margin = 24.0
        let spanY = max(height, 1) + margin * 2
        var y = flake.yFrac * spanY
            + flake.speed * t
        y = y.truncatingRemainder(dividingBy: spanY)
        if y < 0 { y += spanY }
        y -= margin
        let sway = sin(t * flake.swayFreq
            + flake.phase) * flake.swayAmp
        // Slow shared drift so the whole fall
        // leans, wrapped across the width.
        let spanX = max(width, 1) + margin * 2
        var x = flake.xFrac * spanX + t * 5
        x = x.truncatingRemainder(dividingBy: spanX)
        if x < 0 { x += spanX }
        x -= margin
        x += sway
        let flip = flake.phase + t * flake.flipSpeed
        let face = abs(cos(flip))
        let brightness = 0.62 + 0.38 * face
        let spinAngle = flake.phase + t * flake.spin
        return (x, y, flip, spinAngle, brightness)
    }

    /// Instance budget split under the
    /// renderer's ceiling: static decor is
    /// already placed, burst particles keep a
    /// reserve, flakes take what remains up
    /// to the default population. Guarantees
    /// static + flakes + pool <= ceiling.
    static func snowfallBudget(
        staticCount: Int, ceiling: Int
    ) -> (flakes: Int, particlePool: Int) {
        let reserve = 150
        let room = ceiling - max(staticCount, 0)
        let flakes = min(
            snowfallCount,
            max(room - reserve, 0))
        let pool = max(room - flakes, 0)
        return (flakes, min(pool, 360))
    }
}
