import Foundation

/// Final-order coverage discipline: see disciplined.
/// Extracted from KeyboardViewController so the rule is
/// unit-testable; every display list passes through
/// this one implementation (engine strip list, expand
/// full set, rerank order, cloud-dict merge result,
/// rerank-order application leftovers).
enum CoverageDiscipline {
    /// The invariant, stated once: no full-coverage
    /// candidate ever sits behind a partial-coverage
    /// one. Full coverage is consumed == bufferCount,
    /// whatever the source -- exact, clean-beam
    /// composition, fuzzy, corrected, cloud, raw/mixed
    /// English, learned pin. Partial is everything
    /// else (single chars, prefix words, completions
    /// past the buffer, unknown rows). Stable two-tier
    /// partition: ranked order inside a tier is
    /// untouched, so deliberate placements (English
    /// second, learned pin, correction at the head)
    /// survive; singles stay in the list after every
    /// whole word, fully reachable in the expand grid.
    ///
    /// Why source does not matter: the previous rule
    /// promoted only exact rows (plus one beam anchor),
    /// so a row of singles still sat between the best
    /// whole word and the remaining beam whole words
    /// on device (kai'men: 开门, then 开/凯/慨/铠/楷/恺,
    /// then 开们/开闷). Learning boost and rerank slot
    /// reordering both rank singles by first-syllable
    /// evidence; no lane-local rule can see the final
    /// order, so the partition keys on coverage alone.
    /// Beam compositions are not demoted either: a
    /// three-tier variant that pushed non-anchor beam
    /// below singles cost parity top5 207 -> 184
    /// offline; promoting every full-coverage row is
    /// the direction that keeps whole phrases visible.
    static func disciplined<T>(
        _ list: [T], bufferCount: Int,
        candidate: (T) -> Candidate?
    ) -> [T] {
        var full: [T] = []
        var partial: [T] = []
        full.reserveCapacity(list.count)
        for item in list {
            // Gated cloud-dict words keep the head slot
            // the merge gave them even when partial:
            // they are segment words for a longer
            // buffer, and sinking them below every
            // full-coverage row buried them at rank 13+
            // where the strip never shows them
            // (2026-12-18: cloudMerged=16, no yellow
            // visible). The gate already decided the
            // word earned visibility; coverage order
            // for every other lane is unchanged.
            if let cand = candidate(item),
               cand.consumed == bufferCount
                   || (cand.source == .cloudDict
                       && CandidatePipeline
                           .cloudHoldsHeadSlot(
                               consumed: cand.consumed,
                               bufferCount: bufferCount)) {
                full.append(item)
            } else {
                partial.append(item)
            }
        }
        return full + partial
    }
}
