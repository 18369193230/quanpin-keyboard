import Foundation

/// Final-order coverage discipline: see disciplined.
/// Extracted from KeyboardViewController so the rule is
/// unit-testable; the three display call sites (engine
/// list, expand full set, rerank order) all pass
/// through this one implementation.
enum CoverageDiscipline {
    /// Final-order coverage discipline, the one place
    /// both modes' display order passes through
    /// (engine list, expand full set, rerank order).
    /// Whole words before partial coverage, as a stable
    /// two-tier partition (order inside a tier is the
    /// ranked order, untouched):
    ///   tier 0 -- full-coverage rows with dictionary /
    ///     deliberate evidence: every exact whole word,
    ///     correction whole words (correction reaching
    ///     the head must not regress behind singles),
    ///     cloud whole words, raw/mixed English and
    ///     learned pins (their deliberate second-place /
    ///     pin placement is preserved by stability), and
    ///     the anchor -- the best exact / clean-beam
    ///     whole candidate -- so a clean composition
    ///     with no exact dictionary row (colloquial
    ///     phrase) is never behind a single char either.
    ///   tier 1 -- partial coverage (single chars,
    ///     prefix words, completions past the buffer)
    ///     and non-anchor clean-beam compositions, in
    ///     ranked order: segment-commit picks sit after
    ///     every exact whole word, invented
    ///     segmentations gain nothing from the partition
    ///     (never promoted over a single), and a beam
    ///     sentence the ranking already placed ahead of
    ///     the singles is not demoted behind them.
    /// Lane-local rules were not enough -- device order
    /// surfaced a row of single chars between the best
    /// whole word and the remaining exact whole words
    /// through learning boost and rerank slot
    /// reordering, neither of which a pin/merge rule
    /// can see.
    static func disciplined<T>(
        _ list: [T], bufferCount: Int,
        candidate: (T) -> Candidate?
    ) -> [T] {
        let anchorAt = list.firstIndex { item in
            guard let c = candidate(item) else {
                return false
            }
            return c.consumed == bufferCount
                && (c.source == .exact
                    || c.source == .beamClean)
                && c.score < 100_000
                && !c.text.contains(where: {
                    $0.isASCII && $0.isLetter
                })
        }
        func tier(_ index: Int) -> Int {
            guard let c = candidate(list[index]),
                  c.consumed == bufferCount else {
                return 1
            }
            switch c.source {
            case .exact, .fuzzy, .corrected, .cloudDict:
                return 0
            case .beamClean:
                return index == anchorAt ? 0 : 1
            }
        }
        var tiers: [[T]] = [[], []]
        for index in list.indices {
            tiers[tier(index)].append(list[index])
        }
        return tiers[0] + tiers[1]
    }

}
