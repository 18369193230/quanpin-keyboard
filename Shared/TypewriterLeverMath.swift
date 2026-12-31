import Foundation

/// Pure linkage math for the typewriter
/// mechanism, kept in Shared so the comb
/// placement, nearest-hairpin mapping, vertical
/// rod segmentation, multi-finger reference
/// counts and press/release curves are
/// unit-testable (the Metal scene itself lives
/// in the keyboard target and can only be
/// verified by CI compile + device).
///
/// Layout (user reference videos, 2026-12-31):
/// every rod is vertical and parallel -- zero
/// diagonals, zero crossings. A comb of thin
/// hairpin rods (inverted U: two legs + small
/// bend) stands in the W-O band and hangs the
/// full height behind the caps; every key owns
/// one vertical rod from under its cap to the
/// bottom strip. Pressing a key sinks its own
/// rod and lifts the nearest hairpin.
enum TypewriterLeverMath {
    /// Hairpin count in the comb (reference:
    /// about 17 across the W-O band).
    static let combCount = 17

    /// Comb hairpin centre x positions: evenly
    /// spaced from bandStart to bandEnd
    /// inclusive (the W and O key centres), so
    /// the comb sits in the middle band exactly
    /// like the reference, never reaching the
    /// edge keys.
    static func combCenters(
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

    /// Index of the hairpin nearest to a key
    /// centre x: the one that lifts when the key
    /// is pressed. Edge keys (Q/P, shift, enter)
    /// clamp to the band-end hairpins; ties go
    /// to the left hairpin so the mapping is
    /// stable. Nil when the comb is empty.
    static func nearestCombIndex(
        x: Double, centers: [Double]
    ) -> Int? {
        guard !centers.isEmpty else { return nil }
        var best = 0
        var bestDist = abs(x - centers[0])
        for i in 1..<centers.count {
            let d = abs(x - centers[i])
            if d < bestDist {
                bestDist = d
                best = i
            }
        }
        return best
    }

    /// Vertical rod segmentation in view points
    /// (y down): split [topY, bottomY] at every
    /// row-gap centre strictly inside, so hinge
    /// joints land in the visible gaps between
    /// cap rows and no segment is an over-long
    /// plank (any piece still longer than 64pt
    /// is halved). Returns (y0, y1) pieces top
    /// to bottom, contiguous: the rod reads as
    /// one line at rest, joints only mark the
    /// segment boundaries.
    static func verticalSegments(
        topY: Double, bottomY: Double,
        gapYs: [Double]
    ) -> [(y0: Double, y1: Double)] {
        guard bottomY > topY else { return [] }
        var cuts: [Double] = [topY]
        for gapY in gapYs.sorted()
        where gapY > topY + 6 && gapY < bottomY - 6 {
            cuts.append(gapY)
        }
        cuts.append(bottomY)
        var pieces: [(y0: Double, y1: Double)] = []
        for i in 1..<cuts.count {
            let start = cuts[i - 1]
            let end = cuts[i]
            let length = end - start
            let count = max(
                1, Int((length / 64).rounded(.up)))
            let step = length / Double(count)
            for j in 0..<count {
                let y0 = start + step * Double(j)
                let y1 = j == count - 1
                    ? end : y0 + step
                pieces.append((y0, y1))
            }
        }
        return pieces
    }

    /// Press travel k: 0 rest, 1 pressed.
    /// Ease-out-back with a slight overshoot
    /// (peak ~1.03) so the hairpin rises,
    /// settles into place, and never snaps
    /// stiffly.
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
    /// the whole rod moving as one plank.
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

/// Reference counts for pressed keys/hairpins:
/// two fingers mapping to one hairpin must not
/// drop it when only one releases. press/release
/// report whether the caller should start the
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
