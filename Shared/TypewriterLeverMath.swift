import Foundation

/// Pure lever math for the typewriter mechanism,
/// kept in Shared so the hole assignment, the
/// segmented-rod geometry, the multi-finger
/// reference counts and the press/release curves
/// are unit-testable (the Metal scene itself
/// lives in the keyboard target and can only be
/// verified by CI compile + device).
enum TypewriterLeverMath {
    /// Hole x positions for `count` levers fanned
    /// into the W-O band: evenly spaced from
    /// bandStart to bandEnd inclusive, so hole
    /// order matches key left-to-right order and
    /// rod projections never cross. Edge keys
    /// (Q/P) take the band-end holes.
    static func holePositions(
        count: Int, bandStart: Double,
        bandEnd: Double
    ) -> [Double] {
        guard count > 0 else { return [] }
        guard count > 1 else {
            return [(bandStart + bandEnd) / 2]
        }
        let step = (bandEnd - bandStart)
            / Double(count - 1)
        return (0..<count).map {
            bandStart + step * Double($0)
        }
    }

    /// Rest polyline of one lever, foot to head,
    /// in view points (y down): foot joint below
    /// the key, hinge points where the rod crosses
    /// each row gap above the key (x interpolated
    /// toward the hole, so edge levers fan inward
    /// and centre levers stay near vertical), head
    /// in its hole. Any segment longer than 58pt
    /// is split at its midpoint, so every lever
    /// has at least one hinge and no segment is
    /// an over-long plank.
    static func leverPoints(
        footX: Double, footY: Double,
        holeX: Double, holeY: Double,
        gapYs: [Double]
    ) -> [(x: Double, y: Double)] {
        var points: [(x: Double, y: Double)] =
            [(footX, footY)]
        let span = footY - holeY
        for gapY in gapYs.sorted(by: >)
        where gapY < footY - 12 && gapY > holeY + 8 {
            let t = span > 0
                ? (footY - gapY) / span : 0
            points.append(
                (footX + (holeX - footX) * t, gapY))
        }
        points.append((holeX, holeY))
        var split = true
        while split {
            split = false
            for i in 1..<points.count {
                let dx = points[i].x - points[i - 1].x
                let dy = points[i].y - points[i - 1].y
                if (dx * dx + dy * dy).squareRoot() > 58 {
                    let mid = (
                        x: (points[i].x
                            + points[i - 1].x) / 2,
                        y: (points[i].y
                            + points[i - 1].y) / 2)
                    points.insert(mid, at: i)
                    split = true
                    break
                }
            }
        }
        return points
    }

    /// Press travel k: 0 rest, 1 pressed.
    /// Ease-out-back with a slight overshoot
    /// (peak ~1.03) so the head rises, settles
    /// into place, and never snaps stiffly.
    static func pressK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        let c1 = 0.9
        let d = t - 1
        return 1 + (c1 + 1) * d * d * d
            + c1 * d * d
    }

    /// Release travel k from 1 back to 0 with a
    /// small spring overshoot below 0 (the rod
    /// dips a touch past rest, then settles).
    /// Damped cosine: k(0)=1, k(1)=0, min ~-0.14.
    static func releaseK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        return cos(t * Double.pi * 1.15)
            * pow(1 - t, 1.5)
    }

    /// Phase lag per segment: segment 0 (foot)
    /// leads, each higher segment starts 7% of
    /// the animation later, and the top segment
    /// still finishes exactly at u=1. The press
    /// travels up the rod as a wave instead of
    /// the whole rod rotating as one plank.
    static func segmentPhase(
        _ u: Double, segment: Int, count: Int
    ) -> Double {
        guard count > 1 else {
            return min(max(u, 0), 1)
        }
        let lagPer = 0.07
        let lag = lagPer * Double(segment)
        let total = lagPer * Double(count - 1)
        let v = (u - lag) / (1 - total)
        return min(max(v, 0), 1)
    }

    /// Angle share per segment, foot-heavy: the
    /// lower segments flex most, the top segment
    /// least, shares sum to 1.
    static func segmentWeights(
        count: Int
    ) -> [Double] {
        guard count > 0 else { return [] }
        guard count > 1 else { return [1] }
        var raw: [Double] = []
        for i in 0..<count {
            let f = Double(i) / Double(count - 1)
            raw.append(1 - 0.45 * f)
        }
        let sum = raw.reduce(0, +)
        return raw.map { $0 / sum }
    }
}

/// Reference counts for pressed levers: two
/// fingers on one key must not drop the lever
/// when only one releases. press/release report
/// whether the caller should start the
/// press/release animation (count crossed
/// 0<->1); unbalanced releases floor at 0.
struct LeverRefCounter<Key: Hashable> {
    private var counts: [Key: Int] = [:]

    mutating func press(_ key: Key) -> Bool {
        let n = (counts[key] ?? 0) + 1
        counts[key] = n
        return n == 1
    }

    mutating func release(_ key: Key) -> Bool {
        let n = max((counts[key] ?? 0) - 1, 0)
        if n == 0 {
            counts.removeValue(forKey: key)
        } else {
            counts[key] = n
        }
        return n == 0
    }

    func count(_ key: Key) -> Int {
        counts[key] ?? 0
    }

    mutating func reset() {
        counts.removeAll()
    }
}
