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
/// the viewer. No hairpins, no fan. The
/// mid-strip hinge is the same style as
/// the Q/A elbow hinge (user 2026-12-31).
enum TypewriterLeverMath {
    /// Flat strip count in the band (reference:
    /// about 17 across W-O).
    static let combCount = 17

    /// Follow-the-finger timing (user
    /// 2026-12-31): press lands in 0.09s,
    /// release springs back in 0.28s.
    static let pressDuration = 0.09
    static let releaseDuration = 0.28
    /// Root sink under press (pt). 4
    /// clipped (user 2026-12-31) but
    /// halving to 2 killed the motion
    /// day AND night (Q/P top rods
    /// showed no sink at all): 3.5 is
    /// the visible middle -- head sinks
    /// in its slot, slot plane sits
    /// behind the press-in arc so no
    ///穿模.
    static let stripSink = 3.5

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
    /// GH-row hinge (Q/A-style hinge, user
    /// 2026-12-31), all on the strip axis.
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

    /// Shaft rotation for press travel k
    /// (0 rest, 1 pressed): rigid strip about
    /// the horizontal shaft axis. Negative:
    /// pressing drives the head INTO the body
    /// toward its slot (user 2026-12-31,
    /// reversing the earlier lift-out).
    /// ~0.038 rad puts a head ~200pt above
    /// the shaft ~7.6pt into the body
    /// (plus upper-hinge extra ~2.6pt,
    /// still short of the slot plane at
    /// z=-12): visible press-in without
    /// clipping (0.055穿模, 0.028
    /// invisible, user 2026-12-31).
    static func pivotAngle(k: Double) -> Double {
        let maxAngle: Double = -0.038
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

    /// Upper-segment extra rotation at the
    /// GH hinge under press travel k.
    static func upperHingeAngle(
        k: Double
    ) -> Double {
        -0.024 * k
    }

    /// Back plane the strip shadows fall on.
    static let shadowPlaneZ = -18.0

    /// Strip shadow endpoints by physical
    /// projection (user 2026-12-31: shadow
    /// moves by physics, not by darkening).
    /// Fixed key light, same direction the
    /// renderer shades with (MetalScene
    /// lightDir toward the light
    /// (-70, 110, 460): upper-left, front).
    /// A point at depth z casts onto the
    /// back plane along the light ray:
    /// drop = z - planeZ, shadow offset
    /// (+70/460 * drop right,
    /// +110/460 * drop down in view pts).
    /// Head point rides the press-in arc
    /// plus the upper-hinge extra and the
    /// root sink; foot point only sinks.
    /// As the head presses in (z toward
    /// the plane) its shadow closes toward
    /// the rod and rises against the sink;
    /// alpha never changes.
    static func shadowEndpoints(
        cx: Double, topY: Double,
        hingeY: Double, pivotY: Double,
        k: Double
    ) -> (top: (x: Double, y: Double),
          bottom: (x: Double, y: Double)) {
        let height = pivotY - topY
        let arc = headArc(height: height, k: k)
        let upperH = hingeY - topY
        let ua = upperHingeAngle(k: k)
        let headZ = arc.z + upperH * sin(ua)
        let headY = topY + arc.dy
            + upperH * (1 - cos(ua))
            + stripSink * k
        let footY = pivotY + stripSink * k
        func project(
            y: Double, z: Double
        ) -> (x: Double, y: Double) {
            let drop = z - shadowPlaneZ
            return (x: cx + 70.0 / 460.0 * drop,
                    y: y + 110.0 / 460.0 * drop)
        }
        return (top: project(y: headY, z: headZ),
                bottom: project(y: footY, z: 0))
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
                 y: attach.y + arc.dy + stripSink * stripK,
                 z: arc.z)
        return (a: a, b: b)
    }

    /// Edge-key (Q/A, P/L) hinge elbow: the
    /// link runs straight down from the stem
    /// end, hinges, then runs straight across
    /// to the strip attach -- two rigid
    /// segments, never one crooked diagonal
    /// (user 2026-12-31).
    /// Edge-key link heights: stem end and
    /// horizontal run sit in the 8pt gap
    /// below the cap, NOT across the next
    /// row's caps -- at stemEnd+16 the
    /// horizontal segment hid behind the
    /// row below and Q/P showed no rod
    /// motion by day (user 2026-12-31).
    /// +5, not +7: at +7 the pressed run
    /// (sink 3.5 + arc) slid behind the
    /// next row's caps and the linkage
    /// read as vanishing instead of
    /// sinking (Q still showed no linkage,
    /// user 2026-12-31); at +5 the whole
    /// sink stays inside the visible gap.
    /// Non-edge link attach height on the
    /// strip (3D + 2D shared formula).
    static func attachY(
        stemEndY: Double, stripTopY: Double,
        pivotY: Double
    ) -> Double {
        min(max(stemEndY + 16, stripTopY + 60),
            pivotY - 24)
    }
    static func edgeAttachY(
        capBottom: Double
    ) -> Double { capBottom + 5 }

    /// Screen-plane tilt cancelling the
    /// perspective shrink of a pressing
    /// strip head: press-in moves the head
    /// to z=headZ (<0), so projection pulls
    /// its screen x toward centre by
    /// baseX*headZ/(dist-headZ) -- ~3.1pt
    /// on the band-end strips, zero mid
    /// band, which read as the side rods
    /// running sideways instead of sinking
    /// (user 2026-12-31). Tilting the strip
    /// about its foot by this angle shifts
    /// the head back out by exactly that
    /// amount; foot stays put, hinge
    /// residual <0.4pt. Sign: strip left of
    /// centre (baseX<0) tilts positive so
    /// the head moves left (node matrix
    /// maps +Y to (-sin, cos) in x/y).
    static func stripTilt(
        baseX: Double, headZ: Double,
        dist: Double, height: Double
    ) -> Double {
        guard dist > 0, height > 0 else { return 0 }
        return -baseX * (-headZ) / (dist * height)
    }

    /// Key roles by geometry, shared by the
    /// 3D scene and 2D fallback (was copied
    /// in both): edge = Q/P, A/L, shift/
    /// delete and the whole bottom row
    /// (123/comma/mode/return), hinged
    /// elbow links -- every key drives a
    /// visible top rod (user 2026-12-31:
    /// comma key had no rod press; full-key
    /// audit, bottom-row skip abolished).
    /// skip is now always empty, kept in
    /// the tuple so callers do not churn.
    /// bare = Z/M (next in, no visible
    /// stem/link, press still drives its
    /// strip). Indices into `frames`
    /// (midX, midY, width).
    static func keyRoles(
        frames: [(x: Double, y: Double, w: Double)]
    ) -> (edge: Set<Int>, skip: Set<Int>,
          bare: Set<Int>) {
        let letters = frames.enumerated()
            .filter { $0.element.w <= 110 }
            .sorted { $0.element.y < $1.element.y }
        var rowMids: [Double] = []
        for key in letters where !rowMids.contains(
            where: { abs($0 - key.element.y) < 10 }) {
            rowMids.append(key.element.y)
        }
        func row(_ mid: Double)
            -> [(offset: Int, element:
                 (x: Double, y: Double, w: Double))] {
            letters.filter {
                abs($0.element.y - mid) < 10
            }.sorted { $0.element.x < $1.element.x }
        }
        var edge: Set<Int> = []
        for mid in rowMids.prefix(2) {
            let r = row(mid)
            if let first = r.first {
                edge.insert(first.offset)
            }
            if let last = r.last {
                edge.insert(last.offset)
            }
        }
        let skip: Set<Int> = []
        var bare: Set<Int> = []
        if rowMids.count > 2 {
            let r = row(rowMids[2])
            if let first = r.first {
                edge.insert(first.offset)
            }
            if let last = r.last {
                edge.insert(last.offset)
            }
            if r.count > 3 {
                bare.insert(r[1].offset)
                bare.insert(r[r.count - 2].offset)
            }
        }
        for mid in rowMids.dropFirst(3) {
            for key in row(mid) {
                edge.insert(key.offset)
            }
        }
        return (edge, skip, bare)
    }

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
