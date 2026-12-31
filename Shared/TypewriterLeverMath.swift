import Foundation

/// Pure linkage math for the typewriter
/// mechanism, kept in Shared so the strip
/// placement, hinged straight shape, nearest-strip
/// mapping, shaft rotation, link endpoints,
/// multi-finger reference counts and
/// press/release curves are unit-testable
/// (the Metal scene itself lives in the
/// keyboard target and can only be verified
/// by CI compile + device).
///
/// Structure (user-corrected 2026-12-31):
/// 17 flat metal strips stand vertical and
/// parallel in the W-O band, heads resting in
/// front of dark slot holes, feet riding one
/// common transverse shaft hidden behind the
/// space row. Each key stem drives the
/// nearest strip through a short middle link;
/// the strip rotates rigidly about the shaft
/// and its head arcs out of the slot toward
/// the viewer. No hairpins, no fan, no
/// segmented hinges.
enum TypewriterLeverMath {
    /// Flat strip count in the band (reference:
    /// about 17 across W-O).
    static let combCount = 17

    /// Follow-the-finger timing (user
    /// 2026-12-31): press lands in 0.09s,
    /// release springs back in 0.28s.
    static let pressDuration = 0.09
    static let releaseDuration = 0.28

    /// Strip centre x positions: evenly spaced
    /// from bandStart to bandEnd inclusive (the
    /// W and O key centres), so the strips sit
    /// in the middle band exactly like the
    /// reference, never reaching the edge keys.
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

    /// Index of the strip nearest to a key
    /// centre x: the one its link drives. Edge
    /// keys (Q/P, shift, enter) clamp to the
    /// band-end strips; ties go to the left
    /// strip so the mapping is stable. Nil when
    /// the band is empty.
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

    /// Hinge height (view y) when no row
    /// geometry is known: mid strip, about the
    /// GH home row between slot and shaft.
    static func hingeY(
        topY: Double, pivotY: Double
    ) -> Double {
        topY + max(pivotY - topY, 1) * 0.50
    }

    /// Centreline of one flat strip in view
    /// points (y down), head to foot: two
    /// straight rigid segments joined at the
    /// GH-row hinge, all on the strip axis --
    /// the hinge does the flexing, the rod
    /// itself never bends (user 2026-12-31).
    static func stripPoints(
        topY: Double, pivotY: Double,
        hingeY: Double? = nil
    ) -> [(x: Double, y: Double)] {
        let hy = min(max(
            hingeY ?? Self.hingeY(
                topY: topY, pivotY: pivotY),
            topY + 20), pivotY - 20)
        return [
            (x: 0, y: topY),
            (x: 0, y: hy),
            (x: 0, y: pivotY),
        ]
    }

    /// Strip centreline x offset at a view y
    /// (zero: straight hinged segments), so a
    /// link attach point lands on the strip
    /// body wherever it joins.
    static func stripOffsetX(
        atY y: Double, topY: Double,
        pivotY: Double
    ) -> Double {
        let points = stripPoints(
            topY: topY, pivotY: pivotY)
        guard let first = points.first,
              let last = points.last
        else { return 0 }
        if y <= first.y { return first.x }
        if y >= last.y { return last.x }
        for i in 1..<points.count {
            let a = points[i - 1]
            let b = points[i]
            if y <= b.y {
                let span = b.y - a.y
                guard span > 0 else { return b.x }
                let t = (y - a.y) / span
                return a.x + (b.x - a.x) * t
            }
        }
        return last.x
    }

    /// Shaft rotation for press travel k
    /// (0 rest, 1 pressed): rigid strip about
    /// the horizontal shaft axis. Negative:
    /// pressing drives the head INTO the body
    /// toward its slot (user 2026-12-31,
    /// reversing the earlier lift-out). ~0.055
    /// rad puts a head ~200pt above the shaft
    /// ~11pt into the body -- a restrained
    /// press-in, not a plank slide.
    static func pivotAngle(k: Double) -> Double {
        let maxAngle: Double = -0.055
        return maxAngle * k
    }

    /// Head arc for a point `height` above the
    /// shaft at press travel k: z toward the
    /// viewer (negative under press: into the
    /// body) and dy downward in view points
    /// (the arc's own drop; the scene adds a
    /// touch of sink so the head settles in).
    static func headArc(
        height: Double, k: Double
    ) -> (z: Double, dy: Double) {
        let angle = pivotAngle(k: k)
        let z = height * sin(angle)
        let dy = height * (1 - cos(angle))
        return (z: z, dy: dy)
    }

    /// Middle-link endpoints under press: a is
    /// the key-stem end (sinks 3pt with the
    /// key), b is the strip attach point riding
    /// the shaft rotation (y drops on the arc,
    /// z goes into the body -- the link pulls
    /// the strip's mid-lower body in, pressing
    /// the head toward its slot). View points,
    /// y down; b.z is toward the viewer.
    static func linkEndpoints(
        stemEnd: (x: Double, y: Double),
        attach: (x: Double, y: Double),
        pivotY: Double,
        keyK: Double, stripK: Double
    ) -> (a: (x: Double, y: Double),
          b: (x: Double, y: Double, z: Double)) {
        let a = (x: stemEnd.x,
                 y: stemEnd.y + 3 * keyK)
        let height = pivotY - attach.y
        let arc = headArc(height: height, k: stripK)
        let b = (x: attach.x,
                 y: attach.y + arc.dy + 1.5 * stripK,
                 z: arc.z)
        return (a: a, b: b)
    }

    /// Edge-key (Q/A, P/L) hinge elbow: the
    /// link runs straight down from the stem
    /// end, hinges, then runs straight across
    /// to the strip attach -- two rigid
    /// segments, never one crooked diagonal
    /// (user 2026-12-31).
    static func edgeHingeElbow(
        stemEnd: (x: Double, y: Double),
        attach: (x: Double, y: Double)
    ) -> (x: Double, y: Double) {
        (x: stemEnd.x, y: attach.y)
    }

    /// Press travel k: 0 rest, 1 pressed.
    /// Ease-out-back with a slight overshoot
    /// (peak ~1.03) so the strip head presses
    /// in, settles, and never snaps stiffly.
    static func pressK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        let c1 = 0.9
        let d = t - 1
        return 1 + (c1 + 1) * d * d * d
            + c1 * d * d
    }

    /// Release travel k from 1 back to 0 with a
    /// small spring overshoot below 0 (the head
    /// springs a touch past rest outward, then
    /// settles). Damped cosine: k(0)=1,
    /// k(1)=0, min ~-0.14.
    static func releaseK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        return cos(t * Double.pi * 1.15)
            * pow(1 - t, 1.5)
    }
}

/// Reference counts for pressed keys/strips:
/// two fingers mapping to one strip must not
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
