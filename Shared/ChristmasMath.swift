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
    /// share of keys carrying snow at all.
    /// Carrying keys get one broad flat sheet
    /// over the key top; thickness/coverage
    /// roll per key. Empty = bare key.
    static func snowMounds(
        seed: UInt64, density: Double,
        thickness: Double
    ) -> [Mound] {
        var rng = RNG(state: seed | 1)
        guard rng.next() < density else { return [] }
        // One broad flat sheet of accumulated
        // snow spread over the key top (user
        // 2026-12-31: big sheet, flat on the
        // key top, accumulated-snow feel --
        // not small mounds): covers 85-95%
        // of key width, 4-7pt thick, centre
        // near key centre, seeded per key.
        // Irregular snow cap (user
        // 2026-12-31: one sheet read as a
        // pancake): 5-7 small mounds of
        // uneven height overlapping into
        // one broad cover, wavy drooping
        // edge, never one ellipse disc.
        let count = 5 + Int(rng.next() * 3)
        var out: [Mound] = []
        for i in 0..<count {
            let t = Double(i) / Double(count - 1)
            let radius = rng.range(0.13, 0.22)
            let x = -0.36 + 0.72 * t
                + rng.range(-0.035, 0.035)
            let clamped = min(max(x,
                -0.48 + radius), 0.48 - radius)
            let amount = rng.range(0.55, 1.25)
            let height = min(max(
                thickness * amount, 3), 7.5)
            out.append(Mound(
                xFrac: clamped,
                radiusFrac: radius,
                height: height))
        }
        return out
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

    /// Wet-snow breathing (user 2026-12-31:
    /// use the engine for the melting feel):
    /// the cap very slowly slumps -- height
    /// dips a few percent while the base
    /// spreads -- then recovers, per-key
    /// phase/period seeded so the board
    /// never pulses in unison. Pure function
    /// of time; height/spread are scales.
    static func meltBreath(
        seed: UInt64, time: Double
    ) -> (height: Double, spread: Double) {
        var rng = RNG(
            state: seed ^ 0x4D454C5442524541)
        let period = rng.range(5.5, 9)
        let phase = rng.range(0, 6.283185307)
        let wave = 0.5 + 0.5 * sin(
            time * 6.283185307 / period + phase)
        // Slump is slow-in: square the wave
        // so the cap rests high most of the
        // cycle and settles briefly.
        let slump = wave * wave
        return (1 - 0.055 * slump,
                1 + 0.03 * slump)
    }

    /// Melt drip cycle (user 2026-12-31):
    /// a droplet forms under the cap edge,
    /// hangs stretching thinner, detaches
    /// and falls a short way fading, then
    /// the spot rests before the next one.
    /// Seeded period/phase per key; pure
    /// function of time. length/width are
    /// scales of the drip's full size, drop
    /// is points fallen after detach.
    static func meltDripCycle(
        seed: UInt64, time: Double
    ) -> (length: Double, width: Double,
          drop: Double, alpha: Double) {
        var rng = RNG(
            state: seed ^ 0x4D454C5444524950)
        let period = rng.range(4.5, 8)
        let phase = rng.next()
        var u = time / period + phase
        u -= floor(u)
        if u < 0.45 {
            // Forming: bead swells downward.
            let t = u / 0.45
            let eased = t * t * (3 - 2 * t)
            return (0.25 + 0.75 * eased,
                    0.7 + 0.3 * eased, 0,
                    0.25 + 0.6 * eased)
        }
        if u < 0.62 {
            // Hanging: stretches, neck thins.
            let t = (u - 0.45) / 0.17
            return (1 + 0.45 * t,
                    1 - 0.35 * t, 0, 0.85)
        }
        if u < 0.78 {
            // Detached: falls, rounds back
            // up, fades before the key face.
            let t = (u - 0.62) / 0.16
            return (1.2 - 0.35 * t,
                    0.65 + 0.25 * t,
                    13 * t * t,
                    0.85 * (1 - t))
        }
        // Resting: wet spot only.
        return (0.18, 0.6, 0, 0.18)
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

    /// Cap a burst particle's upward speed so
    /// its apex (vy^2 / 2g) stays below the
    /// scene top edge: first-row bursts used
    /// to fly past the top and get flat-cut
    /// (user 2026-12-31). `headroom` is the
    /// launch centre's distance to the top
    /// edge; rows with room keep full speed.
    static func burstCappedVy(
        _ vy: Double, headroom: Double,
        radius: Double
    ) -> Double {
        let rise = max(headroom - radius - 1, 0)
        let cap = (2 * 340 * rise).squareRoot()
        return min(vy, cap)
    }

    /// Safety alpha near the top edge: 0
    /// while any part of the particle would
    /// be clipped, easing to 1 over 10pt.
    static func burstTopFade(
        y: Double, radius: Double
    ) -> Double {
        let t = min(max((y - radius) / 10, 0), 1)
        return t * t * (3 - 2 * t)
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

    /// One music-box flake (user
    /// 2026-12-31: press a key and snow
    /// drifts inside it, snow-globe style).
    /// Fractions of the key frame so the
    /// flurry stays inside the key on any
    /// key size, first row included.
    struct Flurry {
        var xFrac: Double
        var sway: Double
        var phase: Double
        var radius: Double
        var life: Double
        var delay: Double
    }

    static func flurryFlakes(
        seed: UInt64, burst: Int, count: Int
    ) -> [Flurry] {
        var rng = RNG(
            state: seed
                ^ (UInt64(max(burst, 0) + 1)
                    &* 0xD1B54A32D192ED03))
        var out: [Flurry] = []
        for _ in 0..<max(count, 0) {
            let xFrac = rng.range(-0.78, 0.78)
            _ = rng.range(0.55, 0.88)  // stream
            out.append(Flurry(
                xFrac: xFrac,
                sway: rng.range(2, 5),
                phase: rng.range(0, 6.283185307),
                radius: rng.range(0.7, 1.8),
                life: rng.range(1.4, 2.2),
                delay: rng.range(0, 0.35)))
        }
        return out
    }

    /// Flake offset at age t: stirred up
    /// fast (first quarter, ease-out),
    /// then drifts down swaying to the
    /// key bottom, fading at both ends.
    /// x from key centre, y up from key
    /// bottom, both points, clamped
    /// inside the key frame.
    static func flurryState(
        _ f: Flurry, age: Double,
        width: Double, height: Double
    ) -> (x: Double, y: Double,
          alpha: Double, flip: Double) {
        let t = age - f.delay
        guard t > 0, f.life > 0 else {
            return (0, 0, 0, 0)
        }
        let u = t / f.life
        guard u < 1 else { return (0, 0, 0, 0) }
        // Fine flakes fall FROM the key top
        // (user 2026-12-31: not sprayed /
        // stirred up): start just under the
        // top edge, drift down swaying to
        // the bottom, fade out there.
        // Callers place the centre at
        // maxY - 3 - y, so y = height - 6
        // puts it 3pt below the top edge --
        // the same margin x keeps, enough
        // for the largest flake radius.
        let top = max(height - 6, 3)
        let fall = u * u * (3 - 2 * u)
        let y = top + (3 - top) * fall
        let sway = sin(f.phase + t * 3.2)
            * f.sway
        let x = min(max(
            f.xFrac * width / 2 + sway,
            -width / 2 + 3), width / 2 - 3)
        let fadeIn = min(u / 0.08, 1)
        let fadeOut = u < 0.75
            ? 1 : 1 - (u - 0.75) / 0.25
        let flip = f.phase + t * 2.4
        let bright = 0.7 + 0.3 * abs(cos(flip))
        return (x, max(y, 2),
                fadeIn * fadeOut * bright, flip)
    }

    /// Bulb colour identity: full-wheel hue,
    /// high saturation/brightness, stable per
    /// key (user 2026-12-31). Same seeded stream
    /// as the 2D bulb so fallback and 3D agree.
    /// Wide bottom keys spread bulbs
    /// across the width (user
    /// 2026-12-31): space/mode keys three,
    /// return two (middle one removed,
    /// sides stay put); 123 keeps one --
    /// it switches panels on press and
    /// its bulb never lights, so one is
    /// enough. Every other key keeps the
    /// single top-right bulb. Title-based
    /// so 3D and 2D agree; return titles
    /// follow the host's returnKeyType.
    static func bulbCount(title: String) -> Int {
        let triple: Set<String> = [
            "双拼", "拼音", "English", "空格",
        ]
        let pair: Set<String> = [
            "换行", "发送", "前往", "搜索",
            "完成", "下一项", "加入", "路线",
            "继续",
        ]
        return triple.contains(title) ? 3
            : pair.contains(title) ? 2 : 1
    }

    /// Bulb centre fractions across the
    /// key width: three divide it in
    /// thirds (1/6, 1/2, 5/6); return's
    /// two keep the old side spots (1/6,
    /// 5/6), not re-spread; single keys
    /// anchor at the top-right corner.
    static func bulbFractions(
        count: Int
    ) -> [Double] {
        count == 3
            ? [1.0 / 6, 0.5, 5.0 / 6]
            : count == 2 ? [1.0 / 6, 5.0 / 6] : []
    }

    /// Bulb centre x: multi-bulb keys
    /// divide the width, single keys
    /// top-right. One formula for 3D
    /// scene + 2D fallback.
    static func bulbCenterX(
        minX: Double, width: Double,
        count: Int, slot: Int
    ) -> Double {
        count >= 2
            ? minX + width
                * bulbFractions(count: count)[slot]
            : minX + width - 9
    }

    /// Dark unlit bulb glass tint from the
    /// lit colour (3D + 2D shared).
    static func darkGlass(
        _ r: Double, _ g: Double, _ b: Double
    ) -> (r: Double, g: Double, b: Double) {
        (r * 0.38 + 0.09, g * 0.38 + 0.09,
         b * 0.38 + 0.11)
    }

    static func bulbHSB(
        seed: UInt64, slot: Int = 0
    ) -> (hue: Double, saturation: Double,
          brightness: Double) {
        var rng = RNG(
            state: seed ^ 0x9E3779B97F4A7C15)
        // Multi-bulb keys: hue stepped by
        // slot so the colours differ.
        let hue = (rng.next()
            + Double(slot) / 3)
            .truncatingRemainder(dividingBy: 1)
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
    /// floor. One pitch ~0.25, two
    /// pitches ~0.19 (brighter one notch
    /// 2026-12-31, night light too weak;
    /// still far below own-key level).
    static func spillDelay(distance: Double)
        -> Double {
        max(distance, 0) / 4000
    }

    static func spillStrength(
        distance: Double
    ) -> Double {
        let d = max(distance, 0)
        return 0.52 * exp(-d / 80)
    }

    /// Whole-key glass wash alpha for a
    /// wave level: pressed key peaks at
    /// 0.96 -- the bulb now sits UNDER
    /// the glass cap (user 2026-12-31:
    /// put the lights under the keys,
    /// brighter than the 0.55 over-cap
    /// cut), so the cap tint eats part
    /// of it and the rest reads as light
    /// through glass, still contained.
    static func glassGlowAlpha(
        level: Double
    ) -> Double {
        0.96 * min(max(level, 0), 1)
    }

    /// Point-source glow radius for a key:
    /// contained emission (user
    /// 2026-12-31: first-row light was
    /// cut flat at the board's top edge
    /// -- do not expand the scene, pull
    /// the light itself in). Radius is
    /// small and the disc centre sits
    /// below the bulb, so with the steep
    /// shader falloff the glow is dead
    /// before the key's top edge on
    /// every row; brightness unchanged.
    static func pointGlowRadius(
        width: Double, height: Double
    ) -> Double {
        min(width * 0.82, height * 0.58, 30)
    }

    /// Glow envelope over the wave's life
    /// (1.15s in the scene): smoothstep rise
    /// to full by 10% (~115ms, no flash
    /// pulse -- user 2026-12-31: brighter
    /// but not eye-shaking), hold to 50%,
    /// smoothstep fade out by 100%. Zero
    /// slope at both ends and at the hold,
    /// so no kink flicker. u is normalised
    /// age after the spill delay.
    static func glowEnvelope(_ u: Double)
        -> Double {
        let t = min(max(u, 0), 1)
        if t < 0.10 {
            let x = t / 0.10
            return x * x * (3 - 2 * x)
        }
        if t < 0.50 { return 1 }
        let x = (t - 0.50) / 0.50
        return 1 - x * x * (3 - 2 * x)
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
