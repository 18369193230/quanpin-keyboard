import Foundation

/// Base-27 syllable packing for the quanpin DP probes,
/// extracted so the length guard is unit-testable.
/// pack() overflows Int at length 14 (27^14 > Int64.max);
/// isValidSpan is the load-bearing guard every probe
/// must pass first (syllables are at most 6 letters).
enum SyllablePack {
    static func isValidSpan(
        pos: Int, length: Int, count: Int
    ) -> Bool {
        length >= 1 && length <= 6
            && pos >= 0 && pos + length <= count
    }

    static func pack(
        _ chars: [Character], _ pos: Int = 0,
        _ length: Int? = nil
    ) -> Int {
        var packed = length ?? chars.count
        for i in pos..<(pos + (length ?? chars.count)) {
            packed = packed * 27
                + Int(chars[i].asciiValue ?? 96) - 96
        }
        return packed
    }
}

/// Cold-start model-prewarm gate decision, extracted
/// for unit tests: wait while the dictionary substrate
/// build runs (its decode transient must not stack
/// with MLModel specialization), load once ready, and
/// load anyway after the attempt cap so a wedged
/// substrate cannot defer the model forever. Lazy
/// load on first rerank is unaffected either way.
enum PrewarmGate {
    enum Decision { case load, wait }
    static let maxAttempts = 40
    static func decision(
        substrateReady: Bool, attempt: Int
    ) -> Decision {
        if !substrateReady, attempt < maxAttempts {
            return .wait
        }
        return .load
    }
}
