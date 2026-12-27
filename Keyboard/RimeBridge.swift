import Darwin
import Foundation

/// Structured candidate from the librime fork
/// (ENGINE-DESIGN §3), the one candidate type every
/// lane produces: engine, cloud dict, English,
/// calculator, learned phrase. One currency:
/// logScore in nats (word prior + grammar + learning
/// + code-channel credibility, correction priced
/// inside). `score` is the same quantity in the
/// merge/rerank layer's calibrated points
/// (434 points/nat, rerank model weight 200
/// points/nat = 0.46 nat), derived, never stored,
/// so no second scale can drift from the first.
struct EngineCandidate {
    enum Source {
        case rimeExact
        case rimeSentence
        case rimeCorrection
        case cloudDict
        case english
        case calculator
        case learnedPhrase
        var isCorrection: Bool {
            self == .rimeCorrection
        }
        /// Legacy names: the archived old engine
        /// (files retained until the backup batch)
        /// and its tests still construct candidates
        /// with these; they are the same lanes.
        static var exact: Source { .rimeExact }
        static var beamClean: Source { .rimeSentence }
        static var fuzzy: Source { .rimeCorrection }
        static var corrected: Source { .rimeCorrection }
    }
    enum EditKind {
        case neighbor, omission, extra
        case transpose, confusion
    }
    let text: String
    /// Input letters selecting this candidate
    /// consumes (extra-key skips included).
    let consumed: Int
    let logScore: Double
    var source: Source = .rimeExact
    var editKind: EditKind?
    /// Nats, already inside logScore; exported for
    /// logs/rerank attribution.
    var editCost: Double = 0
    /// consumed / buffer length; filled by
    /// CandidatePipeline.finalize, the one place
    /// that knows the buffer.
    var coverage: Double = 0
    /// Learning contribution inside logScore, nats;
    /// rerank deducts half of it (points form).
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
    var wordCount: Int { text.count }
    var showsCloudMarker: Bool {
        source == .cloudDict || cloudConfirmed
    }

    init(text: String, consumed: Int,
         logScore: Double,
         source: Source = .rimeExact,
         editKind: EditKind? = nil,
         editCost: Double = 0,
         learnInScore: Double = 0,
         learnPinned: Bool = false,
         intendedCode: String = "",
         lowEvidence: Bool = false,
         cloudConfirmed: Bool = false) {
        self.text = text
        self.consumed = consumed
        self.logScore = logScore
        self.source = source
        self.editKind = editKind
        self.editCost = editCost
        self.learnInScore = learnInScore
        self.learnPinned = learnPinned
        self.intendedCode = intendedCode
        self.lowEvidence = lowEvidence
        self.cloudConfirmed = cloudConfirmed
    }

    /// Points-form construction for lanes calibrated
    /// in points (English 3500, phrase pin at the
    /// head score) and the retained old-engine
    /// files. Converts once, here; nothing stores
    /// points.
    init(text: String, consumed: Int, score: Int,
         source: Source = .rimeExact,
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

// MARK: - Fork C API (ENGINE-DESIGN §2-3)
//
// Contract the ThirdParty/librime fork implements;
// Swift owns the out array, the fork fills up to
// `capacity` rows and mallocs text/intended_code,
// released by rime_free_candidates. Source codes:
// 0 exact, 1 sentence, 2 correction. Edit codes:
// 0 none, 1 neighbor, 2 omission, 3 extra,
// 4 transpose, 5 confusion. Fuzzy mask bits in
// Settings.fuzzyPinyin id order: zh_z, ch_c, sh_s,
// an_ang, en_eng, in_ing, l_n, f_h, r_l.
// learn_pinned: userdb commits >= 3 (only surfaces
// for user-dict-only words; the merge layer's pin
// judgement reads the retained learning tables,
// ENGINE-DESIGN §5, and stamps over this).
private struct RimeCandidateC {
    var text: UnsafePointer<CChar>?
    var intendedCode: UnsafePointer<CChar>?
    var consumed: Int32 = 0
    var source: Int32 = 0
    var editKind: Int32 = 0
    var lowEvidence: Int32 = 0
    var learnPinned: Int32 = 0
    var logScore: Double = 0
    var editCost: Double = 0
    var coverage: Double = 0
    var learnInScore: Double = 0
}

@_silgen_name("rime_query_candidates")
private func rimeQueryCandidates(
    _ schema: UnsafePointer<CChar>,
    _ input: UnsafePointer<CChar>,
    _ preceding: UnsafePointer<CChar>,
    _ limit: Int32, _ fullSet: Int32,
    _ fuzzyMask: Int32,
    _ out: UnsafeMutablePointer<RimeCandidateC>,
    _ capacity: Int32) -> Int32

@_silgen_name("rime_free_candidates")
private func rimeFreeCandidates(
    _ out: UnsafeMutablePointer<RimeCandidateC>,
    _ count: Int32)

@_silgen_name("rime_learn")
private func rimeLearn(
    _ schema: UnsafePointer<CChar>,
    _ intendedCode: UnsafePointer<CChar>,
    _ text: UnsafePointer<CChar>,
    _ preceding: UnsafePointer<CChar>)

@_silgen_name("rime_resolve_reading")
private func rimeResolveReading(
    _ word: UnsafePointer<CChar>,
    _ toneless: UnsafePointer<CChar>,
    _ out: UnsafeMutablePointer<CChar>,
    _ capacity: Int32) -> Int32

@_silgen_name("rime_forget")
private func rimeForget(_ text: UnsafePointer<CChar>)

@_silgen_name("rime_trim_memory")
private func rimeTrimMemory()

@_silgen_name("rime_sync_userdb")
private func rimeSyncUserdb()

@_silgen_name("rime_deploy")
private func rimeDeploy() -> Int32

@_silgen_name("rime_has_dictionary")
private func rimeHasDictionary() -> Int32

@_silgen_name("rime_preedit")
private func rimePreedit(
    _ schema: UnsafePointer<CChar>,
    _ input: UnsafePointer<CChar>,
    _ out: UnsafeMutablePointer<CChar>,
    _ capacity: Int32) -> Int32

@_silgen_name("rime_sentence_aligns")
private func rimeSentenceAligns(
    _ schema: UnsafePointer<CChar>,
    _ sentence: UnsafePointer<CChar>,
    _ input: UnsafePointer<CChar>) -> Int32

@_silgen_name("rime_engine_version")
private func rimeEngineVersion()
    -> UnsafePointer<CChar>?

@_silgen_name("rime_dict_version")
private func rimeDictVersion()
    -> UnsafePointer<CChar>?

@_silgen_name("rime_grammar_registered")
private func rimeGrammarRegistered() -> Int32

/// Swift side of the fork: schema selection, fuzzy
/// mask, candidate conversion, lifecycle. Runs on
/// the existing candidateQueue for queries; the lock
/// covers main-thread learn/preview calls. One
/// engine both modes -- shuangpin codes go to the
/// ziranma schema as typed (correction is key-level
/// in the syllable graph), no decode-to-pinyin.
final class RimeBridge {
    static let shared = RimeBridge()
    private let lock = NSLock()
    private var generationValue = 0
    private var deployed = false
    private var migrationChecked = false

    private init() {
        // Pack installs compile prism through the
        // bridge deploy (RimePackManager hook, C路):
        // both processes install packs (app dict page,
        // keyboard gear panel), so the hook is set
        // wherever the bridge first materialises.
        RimePackManager.shared.compilePrism = {
            [weak self] dir in
            self?.compilePrism(dir: dir) ?? false
        }
    }

    /// Rime user data dir in the shared container;
    /// the fork reads it from RIME_USER_DIR (the C
    /// contract carries no path).
    static var rimeDirectory: URL {
        RimePackManager.shared.rimeDirectory()
    }

    private func publishDirectory(_ dir: URL) {
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("build"),
            withIntermediateDirectories: true)
        setenv("RIME_USER_DIR", dir.path, 1)
    }

    /// compilePrism hook: deploy against the pack
    /// dir (prism rebuilds when schema algebra or
    /// tables moved); success = deploy ran and at
    /// least one schema prism exists afterwards.
    func compilePrism(dir: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        publishDirectory(dir)
        _ = rimeDeploy()
        deployed = true
        publishStatusLinesLocked()
        let fm = FileManager.default
        return ["wanxiang_qp.prism.bin",
                "wanxiang_sp.prism.bin"].contains {
            fm.fileExists(atPath: dir
                .appendingPathComponent("build")
                .appendingPathComponent($0).path)
        }
    }

    static func schema(quanpin: Bool) -> String {
        quanpin ? "wanxiang_quanpin"
            : "wanxiang_ziranma"
    }

    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    var hasDictionary: Bool {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        return rimeHasDictionary() != 0
    }

    /// Engine identity for the PerfLog head/owners
    /// (§3.1): fork version + dictionary pack
    /// version, read from the fork, never guessed.
    var engineTag: String {
        "librime-fork/\(version)"
    }
    var version: String {
        rimeEngineVersion().map {
            String(cString: $0)
        } ?? "unknown"
    }
    var dictVersion: String {
        rimeDictVersion().map {
            String(cString: $0)
        } ?? "unknown"
    }
    var engineLine: String {
        "engine=librime-fork version=\(version)"
            + " dict=\(dictVersion)"
            + " schema=\(Self.schema(quanpin: Settings.inputMode == "quanpin"))"
    }

    /// Engine + grammar identity for the PerfLog
    /// head, refreshed after every deploy: module
    /// loaded (fork registry), .gram file/size and
    /// recorded pack version (pack manager). Deploy
    /// time only, never per key; the rime/ listing
    /// is a few dozen names. Caller holds lock.
    private func publishStatusLinesLocked() {
        PerfLog.engineLine = engineLine
        let manager = RimePackManager.shared
        let gram = manager.grammarFile()
        PerfLog.gramLine = PerfLog.formatGram(
            registered: rimeGrammarRegistered() != 0,
            file: gram?.name, bytes: gram?.bytes,
            version: manager.grammarInstalledVersion())
    }

    private func deployLocked() {
        guard !deployed else { return }
        deployed = true
        publishDirectory(Self.rimeDirectory)
        // Fuzzy switches live in schema text; a
        // settings change since last launch must
        // reach the prism before first query.
        RimePackManager.shared.regenerateFuzzySchemas()
        _ = rimeDeploy()
        publishStatusLinesLocked()
        runLearningMigrationLocked()
    }

    /// One-time learning import (ENGINE-DESIGN §5):
    /// snapshot write + userdb restore, only once a
    /// dictionary exists to resolve readings against.
    /// Marker inside LearningMigration makes it once;
    /// this flag just avoids re-checking per appear.
    private func runLearningMigrationLocked() {
        guard !migrationChecked,
              rimeHasDictionary() != 0 else { return }
        migrationChecked = true
        let report = LearningMigration.runIfNeeded(
            learningDir:
                SharedContainer.learningDirectory(),
            rimeDir: Self.rimeDirectory,
            resolve: { [weak self] word, toneless in
                self?.resolveReadingLocked(
                    word: word,
                    toneless: toneless?.joined(
                        separator: " "))
            })
        if report != nil {
            rimeSyncUserdb()
        }
    }

    /// Tonal syllables for a word (migration resolver
    /// + association word-existence gate).
    func resolveReading(
        word: String, toneless: String?
    ) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        return resolveReadingLocked(
            word: word, toneless: toneless)
    }

    private func resolveReadingLocked(
        word: String, toneless: String?
    ) -> [String]? {
        var out = [CChar](repeating: 0, count: 512)
        let ok = word.withCString { wordPtr in
            (toneless ?? "").withCString { tonePtr in
                rimeResolveReading(
                    wordPtr, tonePtr, &out,
                    Int32(out.count))
            }
        }
        guard ok != 0 else { return nil }
        let text = String(cString: out)
        return text.isEmpty
            ? nil
            : text.split(separator: " ").map(String.init)
    }

    /// Pick up a dictionary pack installed since
    /// last appear; bumps generation on change so
    /// stale candidate lists invalidate.
    @discardableResult
    func reloadIfDictionaryChanged() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        RimePackManager.shared.regenerateFuzzySchemas()
        let changed = rimeDeploy() != 0
        // Publish even when the stamp is unchanged:
        // a grammar pack installed by the app since
        // last appear must show in the gram line on
        // this appear, not the next deploy.
        publishStatusLinesLocked()
        guard changed else { return false }
        generationValue += 1
        return true
    }

    func candidates(
        for buffer: String, previousWord: String = "",
        quanpin: Bool, fullSet: Bool
    ) -> [EngineCandidate] {
        let buf = buffer.lowercased()
            .replacingOccurrences(of: "'", with: "")
        guard !buf.isEmpty,
              buf.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return [] }
        // Full set clears the largest single-syllable
        // char set (yi 876) plus sentence rows;
        // strip head never materialises it.
        let capacity = fullSet ? 1600 : 80
        let fuzzyIDs = ["zh_z", "ch_c", "sh_s",
                        "an_ang", "en_eng", "in_ing",
                        "l_n", "f_h", "r_l"]
        let enabled = Settings.fuzzyPinyin
        var mask: Int32 = 0
        for (bit, id) in fuzzyIDs.enumerated()
        where enabled.contains(id) {
            mask |= 1 << Int32(bit)
        }
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        let rows = UnsafeMutableBufferPointer<
            RimeCandidateC>.allocate(capacity: capacity)
        defer { rows.deallocate() }
        let count = Self.schema(quanpin: quanpin)
            .withCString { schema in
                buf.withCString { input in
                    previousWord.withCString { prev in
                        rimeQueryCandidates(
                            schema, input, prev,
                            Int32(capacity),
                            fullSet ? 1 : 0, mask,
                            rows.baseAddress!,
                            Int32(capacity))
                    }
                }
            }
        let n = max(0, min(Int(count), capacity))
        defer {
            if n > 0 {
                rimeFreeCandidates(rows.baseAddress!,
                                   Int32(n))
            }
        }
        var result: [EngineCandidate] = []
        result.reserveCapacity(n)
        for row in rows.prefix(n) {
            guard let textPtr = row.text else {
                continue
            }
            let source: EngineCandidate.Source =
                switch row.source {
                case 1: .rimeSentence
                case 2: .rimeCorrection
                default: .rimeExact
                }
            let editKind: EngineCandidate.EditKind? =
                switch row.editKind {
                case 1: .neighbor
                case 2: .omission
                case 3: .extra
                case 4: .transpose
                case 5: .confusion
                default: nil
                }
            result.append(EngineCandidate(
                text: String(cString: textPtr),
                consumed: Int(row.consumed),
                logScore: row.logScore,
                source: source,
                editKind: editKind,
                editCost: row.editCost,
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
                 quanpin: Bool) -> String {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        var out = [CChar](repeating: 0, count: 256)
        let ok = Self.schema(quanpin: quanpin)
            .withCString { schema in
                buffer.withCString { input in
                    rimePreedit(schema, input, &out,
                                Int32(out.count))
                }
            }
        guard ok != 0 else { return buffer }
        let text = String(cString: out)
        return text.isEmpty ? buffer : text
    }

    /// Expand sidebar entries: one per syllable of
    /// the preview segmentation, cumulative consumed.
    func segmentBoundaries(
        for buffer: String
    ) -> [(title: String, consumed: Int)] {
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
    /// (fork reverse lookup, schema-aware, so
    /// shuangpin codes check as typed).
    func sentenceAligns(_ sentence: String,
                        buffer: String,
                        quanpin: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        return Self.schema(quanpin: quanpin)
            .withCString { schema in
                sentence.withCString { text in
                    buffer.withCString { input in
                        rimeSentenceAligns(
                            schema, text, input) != 0
                    }
                }
            }
    }

    /// Pick write-back: intended code (corrected
    /// syllables), never the mistyped buffer, so
    /// userdb does not learn the typo.
    func learn(intendedCode: String, text: String,
               preceding: String = "") {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        let schema = Self.schema(
            quanpin: Settings.inputMode == "quanpin")
        schema.withCString { schemaPtr in
            intendedCode.withCString { code in
                text.withCString { word in
                    preceding.withCString { prev in
                        rimeLearn(schemaPtr, code, word,
                                  prev)
                    }
                }
            }
        }
    }

    func resetFrequency(_ word: String) {
        lock.lock()
        defer { lock.unlock() }
        deployLocked()
        word.withCString { rimeForget($0) }
    }

    func clearCaches() {
        lock.lock()
        defer { lock.unlock() }
        rimeTrimMemory()
    }

    func trimCaches() {
        // Hide trim must not destroy the sessions:
        // recreating them reloads table/prism and the
        // first keystroke after appear pays it. The
        // engine's resident set is mmap pages the OS
        // reclaims itself; full pressure goes through
        // clearCaches.
    }

    func flushLearning() {
        lock.lock()
        defer { lock.unlock() }
        if deployed { rimeSyncUserdb() }
    }

    func cacheStats() -> String {
        " rimeGen=\(generation)"
            + " rimeDict=\(dictVersion)"
    }

    /// Whole-buffer English admission, both modes:
    /// a repeated unit (uiui) counts only when the
    /// unit is common (okok); whole-list words
    /// count. English lane stays in Swift
    /// (ENGINE-DESIGN §3), priced by the caller.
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
