import Foundation

/// Pure lever math for the typewriter mechanism,
/// kept in Shared so the rod mapping, the
/// multi-finger reference counts and the spring
/// curve are unit-testable (the SceneKit scene
/// itself lives in the keyboard target and can
/// only be verified by CI compile + device).
enum TypewriterLeverMath {
    /// Index of the rod nearest to a key centre.
    /// 17 rods sit in the W-O band; edge keys
    /// (Q/P/A/L/Z/M/shift/delete) map to the
    /// nearest end rod. Ties go to the left rod.
    static func nearestRodIndex(
        holeX: [Double], x: Double
    ) -> Int? {
        guard !holeX.isEmpty else { return nil }
        var best = 0
        var bestDist = abs(holeX[0] - x)
        for i in 1..<holeX.count {
            let d = abs(holeX[i] - x)
            if d < bestDist {
                best = i
                bestDist = d
            }
        }
        return best
    }

    /// Press travel k: 0 rest, 1 pressed.
    /// Ease-out cubic over the press duration.
    static func pressK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        return 1 - pow(1 - t, 3)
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
}

/// Reference counts for pressed levers: two keys
/// sharing one rod (or two fingers on one key)
/// must not drop the rod when only one releases.
/// press/release report whether the caller should
/// start the press/release animation (count
/// crossed 0<->1); unbalanced releases floor at 0.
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
