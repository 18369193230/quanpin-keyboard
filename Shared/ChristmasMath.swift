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
    /// uneven mounds along the top edge; amount
    /// rolls per key so some are a dusting and
    /// some a thick pile. Empty = bare key.
    static func snowMounds(
        seed: UInt64, density: Double,
        thickness: Double
    ) -> [Mound] {
        var rng = RNG(state: seed | 1)
        guard rng.next() < density else { return [] }
        let amount = rng.range(0.35, 1)
        let count = 2 + Int(rng.next() * 3)
        var mounds: [Mound] = []
        for i in 0..<count {
            let slot = count > 1
                ? Double(i) / Double(count - 1)
                : 0.5
            let x = -0.36 + slot * 0.72
                + rng.range(-0.07, 0.07)
            let radius = rng.range(0.16, 0.30)
                * (0.7 + amount * 0.5)
            let height = thickness * amount
                * rng.range(0.55, 1.15)
            mounds.append(Mound(
                xFrac: x, radiusFrac: radius,
                height: max(height, 1.2)))
        }
        return mounds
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
            let dx = rng.range(-0.36, 0.36)
            let side = dx >= 0 ? 1.0 : -1.0
            out.append(Particle(
                dx: dx,
                dy: rng.range(-2, 3),
                vx: side * rng.range(14, 52),
                vy: rng.range(38, 86),
                vz: rng.range(6, 30),
                radius: rng.range(0.9, 2.3),
                life: rng.range(0.38, 0.58)))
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

    /// Keyboard-wide light wave (user
    /// 2026-12-30): neighbours light ring by
    /// ring, delay and peak both from distance.
    /// Same numbers the 2D wave shipped with
    /// (middle strength: readable, not a wash).
    static func waveDelay(distance: Double)
        -> Double {
        max(distance, 0) / 700
    }

    static func waveStrength(distance: Double)
        -> Double {
        let fall = max(distance, 0) / 520
        return max(0.08, 0.65 - fall)
    }

    /// Glow envelope over the wave's life:
    /// rise 0-20%, hold to 38%, fade out by
    /// 100% (0.85s total in the scene). u is
    /// normalised age after the ring delay.
    static func glowEnvelope(_ u: Double)
        -> Double {
        let t = min(max(u, 0), 1)
        if t < 0.2 { return t / 0.2 }
        if t < 0.38 { return 1 }
        return 1 - (t - 0.38) / 0.62
    }

    /// Snow pile recovery after a press: the
    /// pile sinks on press and re-accumulates
    /// smoothly (ease-out, no pop). u is
    /// normalised time since release; returns
    /// the pile height scale 0.45 -> 1.
    static func pileRecovery(_ u: Double)
        -> Double {
        let t = min(max(u, 0), 1)
        let eased = 1 - (1 - t) * (1 - t)
        return 0.45 + 0.55 * eased
    }
}
