import Foundation

/// Pure mechanism math for the typewriter
/// theme, kept in Shared so the per-key
/// assembly motion and press/release curves
/// are unit-testable (the Metal scene itself
/// lives in the keyboard target and can only
/// be verified by CI compile + device).
///
/// Structure (user-decided 2026-12-31, new
/// scheme replacing the reference-video comb):
/// every key carries its own assembly in its
/// own column -- round cap, cap clip, key
/// stem, U-fork hinge on a pivot pin, return
/// spring, pull link, hammer arm + head, base
/// bracket. Pressing sinks the stem, the
/// spring compresses, the fork turns on its
/// pin, and the pull link lifts the hammer
/// arm; release springs everything back.
/// Nothing crosses into a neighbouring
/// column, no diagonals across keys.
enum TypewriterLeverMath {
    /// Stem travel under press k (0 rest,
    /// 1 pressed), view points downward.
    static func stemDrop(k: Double) -> Double {
        3.2 * k
    }

    /// Return-spring height factor: compresses
    /// to ~58% at full press, never flat, and
    /// the release overshoot (k < 0) stretches
    /// it a touch past rest.
    static func springScaleY(k: Double) -> Double {
        max(1 - 0.42 * k, 0.4)
    }

    /// U-fork rotation about its pivot pin
    /// (radians, scene eulerZ): the fork mouth
    /// tips toward the pull link as the stem
    /// drives it down.
    static func forkAngle(k: Double) -> Double {
        0.30 * k
    }

    /// Hammer-arm lift about its base pivot
    /// (radians, scene eulerZ; head sits right
    /// of the pivot, positive angle raises it
    /// toward the viewer plane gap).
    static func hammerAngle(k: Double) -> Double {
        0.42 * k
    }

    /// Pull-link endpoints under press, view
    /// points (y down) relative to the key
    /// centre x and cap bottom: a is the fork
    /// pin end (sinks with the stem), b is the
    /// hammer-arm attach point riding the
    /// hammer rotation about its pivot.
    static func linkEndpoints(
        k: Double
    ) -> (a: (x: Double, y: Double),
          b: (x: Double, y: Double)) {
        let a = (x: 8.0, y: 10 + stemDrop(k: k))
        // Hammer pivot at (-10, 33); attach
        // rests at (6, 20), i.e. (16, -13)
        // from pivot (mid-arm). Rotating by
        // hammerAngle in view coords (y down)
        // lifts the attach point.
        let angle = hammerAngle(k: k)
        let dx = 16.0
        let dy = -13.0
        let rx = dx * cos(angle) + dy * sin(angle)
        let ry = -dx * sin(angle) + dy * cos(angle)
        let b = (x: -10 + rx, y: 33 + ry)
        return (a: a, b: b)
    }

    /// Press/release durations (seconds).
    /// Press lands in ~0.09s: at 0.17s the
    /// mechanism visibly trailed the finger
    /// even though the curve's start slope is
    /// steep (user 2026-12-31). First frame
    /// already carries ~1/3 travel at 120Hz,
    /// ~1/2 at 60Hz. Release keeps the spring
    /// shape, compressed to 0.28s so it does
    /// not drag.
    static let pressDuration = 0.09
    static let releaseDuration = 0.28

    /// Press travel k: 0 rest, 1 pressed.
    /// Ease-out-back with a slight overshoot
    /// (peak ~1.03) so the mechanism settles
    /// and never snaps stiffly.
    static func pressK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        let c1 = 0.9
        let d = t - 1
        return 1 + (c1 + 1) * d * d * d
            + c1 * d * d
    }

    /// Release travel k from 1 back to 0 with a
    /// small spring overshoot below 0 (the
    /// return spring bounces a touch past
    /// rest, then settles). Damped cosine:
    /// k(0)=1, k(1)=0, min ~-0.14.
    static func releaseK(_ u: Double) -> Double {
        let t = min(max(u, 0), 1)
        return cos(t * Double.pi * 1.15)
            * pow(1 - t, 1.5)
    }
}
