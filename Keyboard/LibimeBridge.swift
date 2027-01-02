import Darwin
import Foundation

/// Structured candidate from libime (fcitx libime
/// 1.1.18 + kenlm, upstream original; candidate
/// order is upstream order), the one candidate
/// type every lane produces: engine, cloud dict,
/// English, calculator, learned phrase. One
/// currency: logScore in nats. The engine shell
/// exports rank-in-consumed-group on this scale
/// (libime's raw sentence/word lane scores are
/// not comparable across lanes; see
/// ThirdParty/libime/bridge/libime_bridge.cc).
/// `score` is the same quantity in the
/// merge/rerank layer's calibrated points
/// (434 points/nat), derived, never stored.
struct EngineCandidate {
    enum Source {
        case engineExact
        case engineSentence
        case cloudDict
        case english
        case calculator
        case learnedPhrase
        /// Legacy names retained for the merge
        /// layer's older call sites; same lanes.
        static var exact: Source { .engineExact }
        static var beamClean: Source { .engineSentence }
    }
    let text: String
    /// Input letters selecting this candidate
    /// consumes.
    let consumed: Int
    let logScore: Double
    var source: Source = .engineExact
    /// consumed / buffer length; filled by
    /// CandidatePipeline.finalize, the one place
    /// that knows the buffer.
    var coverage: Double = 0
    /// Learning contribution inside logScore, nats;
    /// rerank deducts half of it (points form).
    /// libime history rides inside its own score,
    /// not separable: 0.
    var learnInScore: Double = 0
    /// Picked >= 3 times under its own code; the
    /// merge layer hard-pins it (product rule, not
    /// a score).
    var learnPinned = false
    /// Intended syllable sequence (space-joined):
    /// learning write-back and expand code labels.
    var intendedCode: String = ""
    /// Floor-frequency word, no evidence; rerank's
    /// flip pricing reads it.
    var lowEvidence = false
    /// Cloud dict also returned this exact word;
    /// yellow marker only, order/score stay local.
    var cloudConfirmed = false

    static let pointsPerNat = 434.0
    var score: Int {
        Int((logScore * Self.pointsPerNat).rounded())
    }
    var showsCloudMarker: Bool {
        source == .cloudDict || cloudConfirmed
    }

    init(text: String, consumed: Int,
         logScore: Double,
         source: Source = .engineExact,
         learnInScore: Double = 0,
         learnPinned: Bool = false,
         intendedCode: String = "",
         lowEvidence: Bool = false,
         cloudConfirmed: Bool = false) {
        self.text = text
        self.consumed = consumed
        self.logScore = logScore
        self.source = source
        self.learnInScore = learnInScore
        self.learnPinned = learnPinned
        self.intendedCode = intendedCode
        self.lowEvidence = lowEvidence
        self.cloudConfirmed = cloudConfirmed
    }

    /// Points-form construction for lanes calibrated
    /// in points (English 3500, phrase pin at the
    /// head score). Converts once, here; nothing
    /// stores points.
    init(text: String, consumed: Int, score: Int,
         source: Source = .engineExact,
         cloudConfirmed: Bool = false,
         lowEvidence: Bool = false,
         learnInScore: Int = 0,
         learnPinned: Bool = false) {
        self.init(
            text: text, consumed: consumed,
            logScore: Double(score) / Self.pointsPerNat,
            source: source,
            learnInScore: Double(learnInScore)
                / Self.pointsPerNat,
            learnPinned: learnPinned,
            lowEvidence: lowEvidence,
            cloudConfirmed: cloudConfirmed)
    }
}

/// Every existing lane already speaks `Candidate`;
/// it is this type, not an adapter over it.
typealias Candidate = EngineCandidate

// MARK: - Candidate-query C API
//
// Contract in ThirdParty/libime/bridge/
// libime_bridge.h. Source codes: 0 word,
// 1 multi-component sentence. Fuzzy mask bits in
// Settings.fuzzyPinyin id order: zh_z, ch_c, sh_s,
// an_ang, en_eng, in_ing, l_n, f_h, r_l.
private struct LibimeCandidateC {
    var text: UnsafePointer<CChar>?
    var intendedCode: UnsafePointer<CChar>?
    var consumed: Int32 = 0
    var source: Int32 = 0
    var lowEvidence: Int32 = 0
    var learnPinned: Int32 = 0
    var logScore: Double = 0
    var coverage: Double = 0
    var learnInScore: Double = 0
}

@_silgen_name("libime_configure")
private func libimeConfigure(
    _ dataDir: UnsafePointer<CChar>,
    _ userDir: UnsafePointer<CChar>) -> Int32

@_silgen_name("libime_has_dictionary")
private func libimeHasDictionary() -> Int32

@_silgen_name("libime_data_changed")
private func libimeDataChanged(
    _ dataDir: UnsafePointer<CChar>) -> Int32

@_silgen_name("libime_query_candidates")
private func libimeQueryCandidates(
    _ quanpin: Int32,
    _ input: UnsafePointer<CChar>,
    _ preceding: UnsafePointer<CChar>,
    _ limit: Int32, _ fullSet: Int32,
    _ fuzzyMask: Int32,
    _ out: UnsafeMutablePointer<LibimeCandidateC>,
    _ capacity: Int32) -> Int32

@_silgen_name("libime_free_candidates")
private func libimeFreeCandidates(
    _ out: UnsafeMutablePointer<LibimeCandidateC>,
    _ count: Int32)

@_silgen_name("libime_learn")
private func libimeLearn(
    _ quanpin: Int32,
    _ intendedCode: UnsafePointer<CChar>,
    _ text: UnsafePointer<CChar>,
    _ preceding: UnsafePointer<CChar>)

@_silgen_name("libime_add_user_word")
private func libimeAddUserWord(
    _ intendedCode: UnsafePointer<CChar>,
    _ text: UnsafePointer<CChar>)

@_silgen_name("libime_forget")
private func libimeForget(_ text: UnsafePointer<CChar>)

@_silgen_name("libime_import_learning")
private func libimeImportLearning(
    _ path: UnsafePointer<CChar>) -> Int32

@_silgen_name("libime_flush_learning")
private func libimeFlushLearning()

@_silgen_name("libime_trim_memory")
private func libimeTrimMemory()

@_silgen_name("libime_mapped_bytes")
private func libimeMappedBytes() -> Int64

@_silgen_name("libime_preedit")
private func libimePreedit(
    _ quanpin: Int32,
    _ input: UnsafePointer<CChar>,
    _ out: UnsafeMutablePointer<CChar>,
    _ capacity: Int32) -> Int32

@_silgen_name("libime_sentence_aligns")
private func libimeSentenceAligns(
    _ sentence: UnsafePointer<CChar>,
    _ input: UnsafePointer<CChar>,
    _ quanpin: Int32, _ fuzzyMask: Int32) -> Int32

@_silgen_name("libime_word_exists")
private func libimeWordExists(
    _ word: UnsafePointer<CChar>) -> Int32

@_silgen_name("libime_engine_version")
private func libimeEngineVersion()
    -> UnsafePointer<CChar>?

@_silgen_name("libime_dict_version")
private func libimeDictVersion()
    -> UnsafePointer<CChar>?

/// Swift side of the bridge: mode/fuzzy mapping,
/// candidate conversion, lifecycle. Runs on the
/// existing candidateQueue for queries; the lock
/// covers main-thread learn/preview calls. One
/// engine both modes -- shuangpin codes go to the
/// natural-code profile as typed, no
/// decode-to-pinyin.
final class LibimeBridge {
    static let shared = LibimeBridge()
    private let lock = NSLock()
    private var generationValue = 0
    private var configured = false
    private var migrationChecked = false

    private init() {
        // Pack installs validate through the bridge
        // (EnginePackManager hook): both processes
        // install packs (app dict page, keyboard
        // gear panel), so the hook is set wherever
        // the bridge first materialises.
        EnginePackManager.shared.validateInstall = {
            [weak self] dir in
            self?.validateInstall(dir: dir) ?? false
        }
    }

    static var engineDirectory: URL {
        EnginePackManager.shared.engineDirectory()
    }
    static var userDirectory: URL {
        EnginePackManager.shared.userDirectory()
    }

    /// validateInstall hook: reload against the
    /// pack dir; success = a dictionary loaded.
    func validateInstall(dir: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let ok = configureLocked(dataDir: dir)
        publishStatusLinesLocked()
        if ok { generationValue += 1 }
        return ok
    }

    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    var hasDictionary: Bool {
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        return libimeHasDictionary() != 0
    }

    /// Engine identity for the PerfLog head/owners:
    /// upstream version + dictionary pack version,
    /// read from the engine, never guessed.
    var engineTag: String {
        "libime/\(version)"
    }
    var version: String {
        libimeEngineVersion().map {
            String(cString: $0)
        } ?? "unknown"
    }
    var dictVersion: String {
        libimeDictVersion().map {
            String(cString: $0)
        } ?? "unknown"
    }
    var engineLine: String {
        "engine=libime version=\(version)"
            + " dict=\(dictVersion)"
            + " mode=\(Settings.inputMode)"
    }

    /// Engine + LM identity for the PerfLog head,
    /// refreshed after every configure: .lm
    /// file/size and recorded data version (pack
    /// manager). Configure time only, never per
    /// key. Caller holds lock.
    private func publishStatusLinesLocked() {
        PerfLog.engineLine = engineLine
        let manager = EnginePackManager.shared
        let lm = manager.lmFile()
        PerfLog.lmLine = PerfLog.formatLM(
            loaded: libimeHasDictionary() != 0,
            file: lm?.name, bytes: lm?.bytes,
            version: manager.dataInstalledVersion())
    }

    @discardableResult
    private func configureLocked(
        dataDir: URL = LibimeBridge.engineDirectory
    ) -> Bool {
        // Per-key callers: already configured with a
        // dictionary means no Stamp/stat walk per
        // query. Pack changes arrive via
        // reloadIfDictionaryChanged / validateInstall
        // (explicit dir), never silently here.
        if configured,
           dataDir == Self.engineDirectory,
           libimeHasDictionary() != 0 {
            return true
        }
        let userDir = Self.userDirectory
        try? FileManager.default.createDirectory(
            at: userDir, withIntermediateDirectories: true)
        let ok = dataDir.path.withCString { data in
            userDir.path.withCString { user in
                libimeConfigure(data, user) != 0
            }
        }
        if !configured {
            configured = true
            publishStatusLinesLocked()
            runLearningMigrationLocked()
        }
        return ok
    }

    /// One-time learning import: original tables
    /// -> TSV -> user dictionary + history, only
    /// once a dictionary exists. Marker inside
    /// LearningMigration makes it once; this flag
    /// just avoids re-checking per appear.
    private func runLearningMigrationLocked() {
        guard !migrationChecked,
              libimeHasDictionary() != 0 else { return }
        migrationChecked = true
        let importURL = Self.userDirectory
            .appendingPathComponent(
                "learning-import.tsv")
        let report = LearningMigration.runIfNeeded(
            learningDir:
                SharedContainer.learningDirectory(),
            importURL: importURL)
        if report != nil {
            _ = importURL.path.withCString {
                libimeImportLearning($0)
            }
            libimeFlushLearning()
        }
    }

    /// Dictionary/LM word existence (association
    /// admission gate).
    func wordExists(_ word: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        return word.withCString {
            libimeWordExists($0) != 0
        }
    }

    /// Pick up a data pack installed since last
    /// appear; bumps generation on change so stale
    /// candidate lists invalidate.
    @discardableResult
    func reloadIfDictionaryChanged() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let changed = Self.engineDirectory.path
            .withCString { libimeDataChanged($0) != 0 }
        configureLocked()
        publishStatusLinesLocked()
        guard changed else { return false }
        generationValue += 1
        return true
    }

    private static func fuzzyMask() -> Int32 {
        let fuzzyIDs = ["zh_z", "ch_c", "sh_s",
                        "an_ang", "en_eng", "in_ing",
                        "l_n", "f_h", "r_l"]
        let enabled = Settings.fuzzyPinyin
        var mask: Int32 = 0
        for (bit, id) in fuzzyIDs.enumerated()
        where enabled.contains(id) {
            mask |= 1 << Int32(bit)
        }
        return mask
    }

    func candidates(
        for buffer: String, previousWord: String = "",
        quanpin: Bool, fullSet: Bool,
        nineGrid: Bool = false
    ) -> [EngineCandidate] {
        // Nine-grid buffer is digits plus the
        // apostrophe separator, kept intact: the
        // bridge's consumed counts buffer characters
        // including separators. Letter modes strip
        // the separator as before.
        let buf = nineGrid
            ? buffer
            : buffer.lowercased()
                .replacingOccurrences(of: "'",
                                      with: "")
        guard !buf.isEmpty,
              nineGrid
                ? buf.allSatisfy({
                      ($0 >= "2" && $0 <= "9")
                          || $0 == "'"
                  })
                : buf.allSatisfy({
                      $0.isASCII && $0.isLetter
                  })
        else { return [] }
        // Full set clears the largest single-syllable
        // char set (yi ~1800 rows upstream, capped
        // here at the same 1600 the strip/expand
        // contract always used); strip head never
        // materialises it.
        let capacity = fullSet ? 1600 : 80
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        let rows = UnsafeMutableBufferPointer<
            LibimeCandidateC>.allocate(capacity: capacity)
        defer { rows.deallocate() }
        let count = buf.withCString { input in
            previousWord.withCString { prev in
                libimeQueryCandidates(
                    nineGrid ? 2 : quanpin ? 1 : 0,
                    input, prev,
                    Int32(capacity),
                    fullSet ? 1 : 0, Self.fuzzyMask(),
                    rows.baseAddress!,
                    Int32(capacity))
            }
        }
        let n = max(0, min(Int(count), capacity))
        defer {
            if n > 0 {
                libimeFreeCandidates(rows.baseAddress!,
                                     Int32(n))
            }
        }
        var result: [EngineCandidate] = []
        result.reserveCapacity(n)
        for row in rows.prefix(n) {
            guard let textPtr = row.text else {
                continue
            }
            result.append(EngineCandidate(
                text: String(cString: textPtr),
                consumed: Int(row.consumed),
                logScore: row.logScore,
                source: row.source == 1
                    ? .engineSentence : .engineExact,
                learnInScore: row.learnInScore,
                learnPinned: row.learnPinned != 0,
                intendedCode: row.intendedCode.map {
                    String(cString: $0)
                } ?? "",
                lowEvidence: row.lowEvidence != 0))
            result[result.count - 1].coverage =
                row.coverage
        }
        return result
    }

    /// Composing preview segmentation (ni hao) from
    /// the syllable graph; raw buffer when the graph
    /// has no reading (jianpin initials, typos).
    func preview(for buffer: String,
                 quanpin: Bool,
                 nineGrid: Bool = false) -> String {
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        var out = [CChar](repeating: 0, count: 256)
        let ok = buffer.withCString { input in
            libimePreedit(
                nineGrid ? 2 : quanpin ? 1 : 0,
                input, &out, Int32(out.count))
        }
        guard ok != 0 else { return buffer }
        let text = String(cString: out)
        return text.isEmpty ? buffer : text
    }

    // pinBlockOrder / appendPickCode are pure
    // rerank/pick helpers; they live here
    // because this file is compiled into the
    // host app target, so the unit tests can
    // see them (KeyboardViewController is
    // extension-only), same as ninePattern.

    /// Move pinned texts as one block, keeping their
    /// relative reranked order inside each coverage
    /// tier. Coverage discipline: a partial-coverage
    /// pin never jumps over the best full-coverage
    /// candidate -- typing a whole phrase must not
    /// surface a single char first. The block goes
    /// right after the best full-coverage candidate
    /// when that candidate is not itself pinned;
    /// when it is pinned (so the block already
    /// holds the best full candidate) the block
    /// leads, full-coverage pins first -- searching
    /// for the anchor after removing the block
    /// found nothing and dropped the whole block,
    /// partial pin included, at index 0. Unknown
    /// consumed counts as not full but not
    /// partial, as before.
    static func pinBlockOrder(
        _ order: [String], pinned: [String],
        bufferCount: Int,
        consumed: (String) -> Int?
    ) -> [String] {
        let movable = order.filter {
            pinned.contains($0)
        }
        guard !movable.isEmpty else { return order }
        let fullPins = movable.filter {
            consumed($0) == bufferCount
        }
        let block = fullPins + movable.filter {
            consumed($0) != bufferCount
        }
        var rest = order
        rest.removeAll { pinned.contains($0) }
        let hasPartial = movable.contains {
            (consumed($0) ?? bufferCount) < bufferCount
        }
        let bestFull = order.first {
            consumed($0) == bufferCount
        }
        var target = 0
        if hasPartial, let bestFull,
           !pinned.contains(bestFull),
           let at = rest.firstIndex(of: bestFull) {
            target = at + 1
        }
        rest.insert(contentsOf: block,
                    at: min(target, rest.count))
        return rest
    }

    /// Append one pick's segment to the accumulated
    /// multi-pick code: space-separated when the
    /// segment is syllables (quanpin / nine-grid
    /// intendedCode), plain concatenation for
    /// shuangpin code pairs. An empty segment
    /// (nine-grid pick with no reading) adds
    /// nothing, not even a separator.
    static func appendPickCode(
        _ existing: String, segment: String,
        spaced: Bool
    ) -> String {
        if segment.isEmpty { return existing }
        if existing.isEmpty || !spaced {
            return existing + segment
        }
        return existing + " " + segment
    }

    /// Expand sidebar entries: one per syllable of
    /// the preview segmentation, cumulative consumed.
    /// Digit pattern of one syllable on the
    /// nine-grid keypad (2=abc ... 9=wxyz).
    private static let nineDigitMap: [UInt8] =
        Array("22233344455566677778889999".utf8)

    static func ninePattern(_ syllable: String)
        -> String {
        var out: [UInt8] = []
        out.reserveCapacity(syllable.utf8.count)
        for byte in syllable.utf8 {
            guard byte >= 97, byte <= 122
            else { return "" }
            out.append(nineDigitMap[Int(byte - 97)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Expand sidebar entries for a nine-grid
    /// buffer, from a full-coverage candidate's
    /// syllables: title is the syllable, consumed
    /// the buffer characters (digits + separators)
    /// up to its end. Empty when the syllables do
    /// not spell the buffer's digits.
    static func nineBoundaries(
        intendedCode: String, buffer: String
    ) -> [(title: String, consumed: Int)] {
        let syllables = intendedCode
            .split(separator: " ").map(String.init)
        guard !syllables.isEmpty,
              syllables.map(ninePattern).joined()
                  == buffer.replacingOccurrences(
                      of: "'", with: "")
        else { return [] }
        var out: [(title: String, consumed: Int)] = []
        var digits = 0
        let chars = Array(buffer)
        for syllable in syllables {
            digits += syllable.count
            var seen = 0
            var consumed = chars.count
            for (index, chr) in chars.enumerated() {
                if chr != "'" { seen += 1 }
                if seen == digits {
                    consumed = index + 1
                    break
                }
            }
            out.append((syllable, consumed))
        }
        return out
    }

    /// All syllables that can read each boundary
    /// segment of a nine-grid buffer, from candidate
    /// intended codes: 9264 -> [wang, yang, zang...],
    /// not just the top candidate's wang. Boundary
    /// title first, then candidate order, capped.
    static func nineAlternatives(
        boundaries: [(title: String, consumed: Int)],
        buffer: String,
        intendedCodes: [String]
    ) -> [[String]] {
        let chars = Array(buffer)
        // Split and pattern each code once, up
        // front: the boundary loop used to re-split
        // every code and recompute the same
        // syllable's pattern once per boundary.
        // Only syllables up to the last boundary
        // are ever read.
        let parsed = intendedCodes.map { code in
            code.split(separator: " ")
                .prefix(boundaries.count)
                .map { part -> (String, String) in
                    let syllable = String(part)
                    return (syllable,
                            ninePattern(syllable))
                }
        }
        return boundaries.enumerated().map { index, boundary in
            let start = index == 0
                ? 0 : boundaries[index - 1].consumed
            let segment = String(
                chars[start..<min(boundary.consumed,
                                  chars.count)])
                .replacingOccurrences(of: "'", with: "")
            var out = [boundary.title]
            for syllables in parsed {
                guard syllables.count > index else { continue }
                let (syllable, pattern) = syllables[index]
                guard pattern == segment,
                      !out.contains(syllable)
                else { continue }
                out.append(syllable)
                if out.count >= 16 { break }
            }
            return out
        }
    }

    func segmentBoundaries(
        for buffer: String,
        nineGrid: Bool = false
    ) -> [(title: String, consumed: Int)] {
        if nineGrid {
            let top = candidates(
                for: buffer, quanpin: true,
                fullSet: false, nineGrid: true)
                .first { $0.consumed == buffer.count }
            guard let top else { return [] }
            return Self.nineBoundaries(
                intendedCode: top.intendedCode,
                buffer: buffer)
        }
        let syllables = preview(for: buffer,
                                quanpin: true)
            .split(separator: " ").map(String.init)
        guard syllables.joined() == buffer.lowercased()
            .replacingOccurrences(of: "'", with: "")
        else { return [] }
        var out: [(title: String, consumed: Int)] = []
        var consumed = 0
        for syllable in syllables {
            consumed += syllable.count
            out.append((syllable, consumed))
        }
        return out
    }

    /// Cloud LLM sentence admission: every character
    /// reads as the buffer syllable at its position
    /// (reverse lookup, mode-aware, so shuangpin
    /// codes check as typed).
    func sentenceAligns(_ sentence: String,
                        buffer: String,
                        quanpin: Bool,
                        nineGrid: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        return sentence.withCString { text in
            buffer.withCString { input in
                libimeSentenceAligns(
                    text, input,
                    nineGrid ? 2 : quanpin ? 1 : 0,
                    Self.fuzzyMask()) != 0
            }
        }
    }

    /// Pick write-back under the candidate's own
    /// syllable code, never the raw buffer, so the
    /// user dictionary learns the reading that was
    /// picked. Raw buffer codes (hand-assembled
    /// picks) resolve inside the shell.
    func learn(intendedCode: String, text: String,
               preceding: String = "") {
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        let quanpin = Settings.inputMode == "quanpin"
        intendedCode.withCString { code in
            text.withCString { word in
                preceding.withCString { prev in
                    libimeLearn(quanpin ? 1 : 0, code,
                                word, prev)
                }
            }
        }
    }

    /// Promote personal-learning words into the
    /// user dictionary under their system reading.
    /// Returns the words actually promoted (false
    /// ones stay pending for the next appear).
    @discardableResult
    func promotePersonal(_ words: [String]) -> [String] {
        guard !words.isEmpty, hasDictionary else {
            return []
        }
        var done: [String] = []
        for word in words {
            guard let syllables =
                    PersonalLearning.syllables(for: word)
            else { continue }
            // User dictionary only: no history
            // injection (rare-word lift, see bridge).
            lock.lock()
            configureLocked()
            syllables.joined(separator: " ")
                .withCString { code in
                    word.withCString { text in
                        libimeAddUserWord(code, text)
                    }
                }
            lock.unlock()
            done.append(word)
        }
        if !done.isEmpty { flushLearning() }
        return done
    }

    /// Record one personal-learning event and
    /// promote whatever crossed the threshold.
    func recordPersonal(
        _ text: String, committed: Bool = false
    ) {
        let ready = PersonalLearning.record(
            text, committed: committed)
        if !ready.isEmpty {
            PersonalLearning.markPromoted(
                promotePersonal(ready))
        }
    }

    func resetFrequency(_ word: String) {
        lock.lock()
        defer { lock.unlock() }
        configureLocked()
        word.withCString { libimeForget($0) }
    }

    func clearCaches() {
        lock.lock()
        defer { lock.unlock() }
        libimeTrimMemory()
    }

    func flushLearning() {
        lock.lock()
        defer { lock.unlock() }
        if configured { libimeFlushLearning() }
    }

    func cacheStats() -> String {
        let mappedMB = Double(libimeMappedBytes())
            / 1_048_576
        return " engineGen=\(generation)"
            + " engineDict=\(dictVersion)"
            + String(format: " engineMapped=%.1fMB",
                     mappedMB)
    }

    /// Whole-buffer English admission, both modes:
    /// a repeated unit (uiui) counts only when the
    /// unit is common (okok); whole-list words
    /// count. English lane stays in Swift, priced
    /// by the caller.
    static func admittedEnglish(
        _ buffer: String
    ) -> String? {
        guard let hit = EnglishWordList.shared
            .wholeBufferEnglish(buffer)
        else { return nil }
        if EnglishWordList.shared.lookup(
            buffer.lowercased()) != nil
            || EnglishWordList.commonEnglish
                .contains(buffer) {
            return hit
        }
        for unit in 2...4 where buffer.count > unit
            && buffer.count % unit == 0 {
            let head = String(buffer.prefix(unit))
            if String(repeating: head,
                      count: buffer.count / unit)
                == buffer,
               !EnglishWordList.commonEnglish
                   .contains(head) {
                return nil
            }
        }
        return hit
    }
}
