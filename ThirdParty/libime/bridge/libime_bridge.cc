// libime bridge shell: the only authored C++ in
// the engine swap. Configuration matches the
// measured prototype exactly (docs/
// ENGINE-LIBIME-PROTOTYPE.md): NBest=2,
// ScoreFilter=1.0, fuzzy Inner+CommonTypo+
// AdvancedTypo+Correction, Qwerty correction
// profile, natural-code shuangpin profile.
// Everything else is upstream libime/kenlm.
#include "libime_bridge.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include "libime/core/historybigram.h"
#include "libime/core/lattice.h"
#include "libime/core/userlanguagemodel.h"
#include "libime/pinyin/pinyincontext.h"
#include "libime/pinyin/pinyincorrectionprofile.h"
#include "libime/pinyin/pinyindictionary.h"
#include "libime/pinyin/pinyinencoder.h"
#include "libime/pinyin/pinyinime.h"
#include "libime/pinyin/shuangpinprofile.h"

namespace fs = std::filesystem;
using namespace libime;

namespace {

std::mutex g_mutex;
std::unique_ptr<PinyinIME> g_ime;
std::string g_data_dir;
std::string g_user_dir;
std::string g_stamp;
std::string g_dict_version = "unknown";
int32_t g_fuzzy_mask = -1;
int32_t g_fuzzy_mode = -1;
bool g_dirty_learning = false;
// Correction profiles, built once and kept alive
// for the process: the shuangpin profile holds a
// raw pointer to the qwerty one, and the IME's
// active profile is switched per query by mode
// (quanpin/shuangpin = qwerty neighbour-key
// correction, nine-grid = T9 digit patterns).
// All bridge entry points hold g_mutex, so the
// switch cannot race a query.
std::shared_ptr<const PinyinCorrectionProfile>
    g_qwerty_profile;
std::shared_ptr<const PinyinCorrectionProfile>
    g_t9_profile;
std::shared_ptr<const PinyinCorrectionProfile>
    g_t9_full_profile;

void ApplyProfileLocked(int32_t mode, bool t9_full = false) {
    if (!g_ime) return;
    if (!g_qwerty_profile) {
        g_qwerty_profile =
            std::make_shared<PinyinCorrectionProfile>(
                BuiltinPinyinCorrectionProfile::Qwerty);
    }
    if (mode == 2 && t9_full) {
        if (!g_t9_full_profile) {
            g_t9_full_profile = std::make_shared<
                PinyinCorrectionProfile>(
                BuiltinPinyinCorrectionProfile::T9Full);
        }
        g_ime->setCorrectionProfile(g_t9_full_profile);
    } else if (mode == 2) {
        if (!g_t9_profile) {
            g_t9_profile = std::make_shared<
                PinyinCorrectionProfile>(
                BuiltinPinyinCorrectionProfile::T9);
        }
        g_ime->setCorrectionProfile(g_t9_profile);
    } else {
        g_ime->setCorrectionProfile(g_qwerty_profile);
    }
}

std::string Join(const std::string &dir,
                 const char *name) {
    return (fs::path(dir) / name).string();
}

bool Exists(const std::string &path) {
    std::error_code ec;
    return fs::is_regular_file(path, ec);
}

// Data stamp: name+size+mtime of every file the
// engine loads. Cheap (a dozen stats) and only
// computed on configure/appear, never per key.
std::vector<std::string> DataFiles(
    const std::string &dir) {
    std::vector<std::string> files;
    for (const char *name :
         {"sc.dict", "extb.dict", "supp.dict",
          "sc.lm", "version.txt"}) {
        std::string path = Join(dir, name);
        if (Exists(path)) files.push_back(path);
    }
    std::error_code ec;
    fs::path packs = fs::path(dir) / "packs";
    if (fs::is_directory(packs, ec)) {
        for (auto &pack :
             fs::directory_iterator(packs, ec)) {
            if (!pack.is_directory(ec)) continue;
            for (auto &file : fs::directory_iterator(
                     pack.path(), ec)) {
                if (file.path().extension() ==
                    ".dict") {
                    files.push_back(
                        file.path().string());
                }
            }
        }
    }
    std::sort(files.begin(), files.end());
    return files;
}

std::string Stamp(const std::string &dir) {
    std::string stamp;
    for (const auto &path : DataFiles(dir)) {
        std::error_code ec;
        auto size = fs::file_size(path, ec);
        auto mtime =
            fs::last_write_time(path, ec)
                .time_since_epoch()
                .count();
        stamp += path + ":" +
                 std::to_string(size) + ":" +
                 std::to_string(
                     static_cast<long long>(mtime)) +
                 ";";
    }
    return stamp;
}

std::string ReadVersion(const std::string &dir) {
    std::ifstream in(Join(dir, "version.txt"));
    std::string line;
    if (in && std::getline(in, line) &&
        !line.empty()) {
        while (!line.empty() &&
               (line.back() == '\r' ||
                line.back() == ' ')) {
            line.pop_back();
        }
        if (!line.empty()) return line;
    }
    return "unknown";
}

void SaveLearningLocked() {
    if (!g_ime || g_user_dir.empty()) return;
    std::error_code ec;
    fs::create_directories(g_user_dir, ec);
    try {
        g_ime->dict()->save(
            PinyinDictionary::UserDict,
            Join(g_user_dir, "user.dict").c_str(),
            PinyinDictFormat::Binary);
        std::ofstream out(
            Join(g_user_dir, "history.bin"),
            std::ios::binary);
        if (out) {
            g_ime->model()->history().save(out);
        }
        g_dirty_learning = false;
    } catch (...) {
        // Learning persistence must never take the
        // keyboard down; the in-memory state stays.
    }
}

// Read-only dictionaries load through a native
// mmap cache under the user dir (transcoded once
// per pack version, then clean file-backed pages
// the OS reclaims; heap-loading every trie plus the
// LM pinned ~90MB in the extension, 1.0.100 log
// mem 134.4). Any cache failure falls back to the
// upstream heap load for that dictionary: memory
// optimisation must never cost the dictionary.
void LoadDictLocked(PinyinIME *ime, size_t idx,
                    const std::string &path,
                    const std::string &cache_dir) {
    std::error_code ec;
    fs::create_directories(cache_dir, ec);
    uint64_t hash = 1469598103934665603ULL;
    for (char c : path) {
        hash ^= static_cast<unsigned char>(c);
        hash *= 1099511628211ULL;
    }
    const std::string cache =
        (fs::path(cache_dir) /
         (std::to_string(hash) + ".raw"))
            .string();
    try {
        ime->dict()->loadMapped(idx, path.c_str(),
                                cache.c_str());
    } catch (...) {
        ime->dict()->load(idx, path.c_str(),
                          PinyinDictFormat::Binary);
    }
}

bool LoadLocked(const std::string &data_dir,
                const std::string &user_dir) {
    const std::string lm = Join(data_dir, "sc.lm");
    const std::string sc = Join(data_dir, "sc.dict");
    if (!Exists(lm) || !Exists(sc)) {
        g_ime.reset();
        return false;
    }
    try {
        auto ime = std::make_unique<PinyinIME>(
            std::make_unique<PinyinDictionary>(),
            std::make_unique<UserLanguageModel>(
                lm.c_str()));
        ime->setNBest(2);
        ime->setScoreFilter(1.0F);
        const std::string cache_dir =
            Join(user_dir, "mmap-cache");
        LoadDictLocked(ime.get(),
                       PinyinDictionary::SystemDict, sc,
                       cache_dir);
        // Extra dictionaries in a fixed order:
        // extb, supp, then pack dicts sorted by
        // path (DataFiles order). UserDict (1) is
        // reserved by libime; extras start at 2,
        // exactly like the prototype.
        size_t idx = 2;
        for (const auto &path : DataFiles(data_dir)) {
            if (path == sc ||
                fs::path(path).extension() !=
                    ".dict") {
                continue;
            }
            ime->dict()->addEmptyDict();
            LoadDictLocked(ime.get(), idx++, path,
                           cache_dir);
        }
        // Persisted user dictionary + history.
        const std::string user_dict =
            Join(user_dir, "user.dict");
        if (Exists(user_dict)) {
            ime->dict()->load(
                PinyinDictionary::UserDict,
                user_dict.c_str(),
                PinyinDictFormat::Binary);
        }
        const std::string history =
            Join(user_dir, "history.bin");
        if (Exists(history)) {
            std::ifstream in(history,
                             std::ios::binary);
            if (in) {
                ime->model()->history().load(in);
            }
        }
        ime->setFuzzyFlags(
            {PinyinFuzzyFlag::Inner,
             PinyinFuzzyFlag::CommonTypo,
             PinyinFuzzyFlag::AdvancedTypo,
             PinyinFuzzyFlag::Correction});
        if (!g_qwerty_profile) {
            g_qwerty_profile = std::make_shared<
                PinyinCorrectionProfile>(
                BuiltinPinyinCorrectionProfile::
                    Qwerty);
        }
        ime->setCorrectionProfile(g_qwerty_profile);
        ime->setShuangpinProfile(
            std::make_shared<ShuangpinProfile>(
                ShuangpinBuiltinProfile::Ziranma,
                g_qwerty_profile.get()));
        g_ime = std::move(ime);
        g_fuzzy_mask = -1;
        g_fuzzy_mode = -1;
        g_dict_version = ReadVersion(data_dir);
        return true;
    } catch (...) {
        g_ime.reset();
        return false;
    }
}

PinyinFuzzyFlags FuzzyFlags(int32_t mask, int32_t mode) {
    // Nine-grid digits are already ambiguous by
    // construction; typo/inner variants only multiply
    // the syllable options per segment. Correction
    // stays on: it is what makes the decoder read
    // the T9 profile's digit-pattern entries.
    PinyinFuzzyFlags flags =
        mode == 2
            ? PinyinFuzzyFlags{PinyinFuzzyFlag::Correction}
            : PinyinFuzzyFlags{
                  PinyinFuzzyFlag::Inner,
                  PinyinFuzzyFlag::CommonTypo,
                  PinyinFuzzyFlag::AdvancedTypo,
                  PinyinFuzzyFlag::Correction};
    // Settings.fuzzyPinyin id order: zh_z, ch_c,
    // sh_s, an_ang, en_eng, in_ing, l_n, f_h, r_l.
    static const PinyinFuzzyFlag kBits[] = {
        PinyinFuzzyFlag::Z_ZH,
        PinyinFuzzyFlag::C_CH,
        PinyinFuzzyFlag::S_SH,
        PinyinFuzzyFlag::AN_ANG,
        PinyinFuzzyFlag::EN_ENG,
        PinyinFuzzyFlag::IN_ING,
        PinyinFuzzyFlag::L_N,
        PinyinFuzzyFlag::F_H,
        PinyinFuzzyFlag::L_R,
    };
    for (int i = 0; i < 9; ++i) {
        if (mask & (1 << i)) flags |= kBits[i];
    }
    return flags;
}

void ApplyFuzzyLocked(int32_t mask, int32_t mode) {
    if (!g_ime || (mask == g_fuzzy_mask
                   && mode == g_fuzzy_mode)) {
        return;
    }
    g_fuzzy_mask = mask;
    g_fuzzy_mode = mode;
    g_ime->setFuzzyFlags(FuzzyFlags(mask, mode));
}

char *Dup(const std::string &s) {
    char *p = static_cast<char *>(
        std::malloc(s.size() + 1));
    if (p) std::memcpy(p, s.c_str(), s.size() + 1);
    return p;
}

std::vector<std::string> SplitSyllables(
    const std::string &code) {
    std::vector<std::string> out;
    std::string cur;
    for (char c : code) {
        if (c == ' ' || c == '\'') {
            if (!cur.empty()) {
                out.push_back(cur);
                cur.clear();
            }
        } else {
            cur += c;
        }
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
}

size_t Utf8Length(const std::string &s) {
    size_t n = 0;
    for (unsigned char c : s) {
        if ((c & 0xC0) != 0x80) ++n;
    }
    return n;
}

std::string JoinSyllables(
    const std::vector<std::string> &syllables,
    char sep) {
    std::string out;
    for (const auto &s : syllables) {
        if (!out.empty()) out += sep;
        out += s;
    }
    return out;
}

// Resolve the intended syllables for a pick whose
// code arrived as raw buffer letters: query the
// buffer and take the reading of the candidate
// whose text matches. Empty when unresolvable
// (abbrev/initials picks keep Swift-side phrase
// learning only).
std::vector<std::string> ResolveCodeLocked(
    bool quanpin, const std::string &buffer,
    const std::string &text) {
    if (!g_ime || buffer.empty()) return {};
    PinyinContext ctx(g_ime.get());
    ctx.setUseShuangpin(!quanpin);
    ctx.type(buffer);
    for (const auto &cand :
         ctx.candidatesToCursor()) {
        if (cand.toString() == text &&
            !cand.sentence().empty() &&
            cand.sentence().back()->to()->index() ==
                buffer.size()) {
            return SplitSyllables(
                ctx.candidateFullPinyin(cand));
        }
    }
    return {};
}

// history=true only for real picks. Personal-word
// promotion and learning import add the word to
// the user dictionary only: an isolated-word
// history injection lifts rare words ~+3.3 log10
// over common homophones (岐视 over 其实,
// 2026-12-29 log), because history score is
// frequency-blind. Dictionary = coverage,
// history = usage (upstream division).
void LearnLocked(
    const std::vector<std::string> &syllables,
    const std::string &text,
    const std::string &preceding,
    bool history = true) {
    if (!g_ime || syllables.empty() ||
        syllables.size() != Utf8Length(text)) {
        return;
    }
    const std::string pinyin =
        JoinSyllables(syllables, '\'');
    try {
        if (!g_ime->dict()->lookupWord(
                PinyinDictionary::UserDict, pinyin,
                text)) {
            g_ime->dict()->addWord(
                PinyinDictionary::UserDict, pinyin,
                text, 0.0F);
        }
        if (!history) {
            g_dirty_learning = true;
            return;
        }
        auto encoded =
            PinyinEncoder::
                encodeFullPinyinWithFlags(
                    pinyin,
                    PinyinFuzzyFlag::VE_UE);
        std::string code(encoded.data(),
                         encoded.size());
        std::vector<HistoryBigram::WordWithCode>
            context;
        if (!preceding.empty()) {
            context.push_back({preceding, ""});
        }
        g_ime->model()->history().addWithContext(
            context, {{text, code}});
        g_dirty_learning = true;
    } catch (...) {
    }
}

}  // namespace

extern "C" {

int32_t libime_configure(const char *data_dir,
                         const char *user_dir) {
    if (!data_dir || !user_dir) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    const std::string stamp = Stamp(data_dir);
    if (g_ime && data_dir == g_data_dir &&
        user_dir == g_user_dir &&
        stamp == g_stamp) {
        return 1;
    }
    if (g_ime && g_dirty_learning) {
        SaveLearningLocked();
    }
    g_data_dir = data_dir;
    g_user_dir = user_dir;
    g_stamp = stamp;
    return LoadLocked(data_dir, user_dir) ? 1 : 0;
}

int32_t libime_has_dictionary(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_ime ? 1 : 0;
}

int32_t libime_data_changed(const char *data_dir) {
    if (!data_dir) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    return Stamp(data_dir) != g_stamp ? 1 : 0;
}

int32_t libime_query_candidates(
    int32_t quanpin, const char *input,
    const char *preceding, int32_t limit,
    int32_t full_set, int32_t fuzzy_mask,
    LibimeCandidateC *out, int32_t capacity) {
    (void)preceding;  // measured config: no
                      // context words (prototype)
    if (!input || !out || capacity <= 0) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return 0;
    ApplyFuzzyLocked(fuzzy_mask, quanpin);
    const std::string buffer = input;
    const int32_t want = std::min(
        {limit, capacity, full_set ? 1600 : 80});

    struct Row {
        std::string text;
        std::string intended;
        int32_t consumed = 0;
        int32_t source = 0;
        int32_t low_evidence = 0;
        double log_score = 0;
    };
    auto collect = [&]() {
        std::vector<Row> rows;
        PinyinContext ctx(g_ime.get());
        ctx.setUseShuangpin(quanpin == 0);
        // Type the whole buffer at once: typeImpl
        // decodes on every call, so per-char typing
        // re-decoded every prefix (compute p95 34ms,
        // 2026-12-29 log). One call, identical
        // candidates, ~5x faster offline.
        ctx.type(buffer);
        std::set<std::string> seen;
        std::map<int32_t, int32_t> rank_in_group;
        for (const auto &cand :
             ctx.candidatesToCursor()) {
            if (static_cast<int32_t>(rows.size()) >= want) {
                break;
            }
            if (cand.sentence().empty()) continue;
            const std::string text = cand.toString();
            if (text.empty()) continue;
            const int32_t consumed =
                static_cast<int32_t>(
                    cand.sentence()
                        .back()
                        ->to()
                        ->index());
            if (consumed <= 0) continue;
            // Nine-grid consumed counts digits; the
            // separator is not a segment character
            // there. Convert to buffer characters so
            // the shell's dropFirst(consumed) leaves
            // the right remainder.
            int32_t consumed_chars = consumed;
            if (quanpin == 2) {
                int32_t digits_seen = 0;
                consumed_chars =
                    static_cast<int32_t>(buffer.size());
                for (size_t i = 0; i < buffer.size();
                     i++) {
                    if (buffer[i] != '\'') digits_seen++;
                    if (digits_seen == consumed) {
                        consumed_chars =
                            static_cast<int32_t>(i) + 1;
                        break;
                    }
                }
            }
            if (!seen.insert(text + '\x01' +
                             std::to_string(consumed_chars))
                     .second) {
                continue;
            }
            Row row;
            row.text = text;
            row.intended =
                ctx.candidateFullPinyin(cand);
            std::replace(row.intended.begin(),
                         row.intended.end(), '\'', ' ');
            row.consumed = consumed_chars;
            const size_t components =
                cand.sentence().size();
            row.source = components > 1 ? 1 : 0;
            // Exported scale (nats): libime's raw
            // scores are not comparable across its own
            // lanes (NBest sentence rows sit ~6 log10
            // below word rows at the same consumed --
            // muzi: 母子 -13.71 vs 木子 -5.93), so
            // exporting them would let score-priced
            // lanes (cloud cap, English insertion,
            // rerank blend) misjudge every row. The
            // list order is the ranking; export rank
            // inside the consumed group on the scale
            // those lanes already price against (head
            // 8.5 nats, cloud floor 3800 points = 8.76,
            // English 3500 points = 8.06, cloud rank
            // step 0.3). Monotone per group, so no
            // ordering changes anywhere.
            row.log_score =
                8.5 - 0.3 * rank_in_group[consumed_chars]++;
            row.low_evidence =
                cand.score() /
                        static_cast<double>(components) <
                    -7.0
                    ? 1
                    : 0;
            rows.push_back(std::move(row));
        }
        return rows;
    };

    std::vector<Row> rows;
    if (quanpin == 2 && !full_set) {
        // Nine-grid two-pass: initial-only matching
        // (jianpin / partial syllable) widens the
        // lattice by an order of magnitude (offline:
        // 64426 4ms full-syllable vs 28ms with
        // initials, desktop dict). When the digits
        // already parse as whole syllables -- top
        // candidate covers the buffer and its
        // syllables' digit pattern is the buffer --
        // the user is typing full pinyin and the
        // fast profile's table stands. Short input
        // (single key / two-key jianpin) and input
        // with no whole-syllable parse pay for the
        // initial profile. The expand grid
        // (full_set) always uses it: completeness
        // there is the point, and it is not per-key.
        const size_t digits = std::count_if(
            buffer.begin(), buffer.end(),
            [](char c) { return c >= '2' && c <= '9'; });
        bool accepted = false;
        if (digits >= 3) {
            ApplyProfileLocked(quanpin, true);
            rows = collect();
            if (!rows.empty()
                && rows[0].consumed
                       == static_cast<int32_t>(
                              buffer.size())) {
                std::string pattern;
                for (char c : rows[0].intended) {
                    if (c == ' ') continue;
                    const char *keys =
                        "22233344455566677778889999";
                    if (c < 'a' || c > 'z') {
                        pattern.clear();
                        break;
                    }
                    pattern.push_back(keys[c - 'a']);
                }
                std::string want_pattern;
                for (char c : buffer) {
                    if (c != '\'') {
                        want_pattern.push_back(c);
                    }
                }
                accepted = pattern == want_pattern;
            }
        }
        if (!accepted) {
            ApplyProfileLocked(quanpin, false);
            rows = collect();
        }
    } else {
        ApplyProfileLocked(quanpin, false);
        rows = collect();
    }

    int32_t count = 0;
    for (const auto &row : rows) {
        LibimeCandidateC out_row{};
        out_row.text = Dup(row.text);
        out_row.intended_code = Dup(row.intended);
        out_row.consumed = row.consumed;
        out_row.coverage =
            buffer.empty()
                ? 0
                : static_cast<double>(row.consumed) /
                      buffer.size();
        out_row.source = row.source;
        out_row.log_score = row.log_score;
        out_row.low_evidence = row.low_evidence;
        out_row.learn_pinned = 0;
        out_row.learn_in_score = 0;
        out[count++] = out_row;
    }
    return count;
}

void libime_free_candidates(LibimeCandidateC *out,
                            int32_t count) {
    if (!out) return;
    for (int32_t i = 0; i < count; ++i) {
        std::free(const_cast<char *>(out[i].text));
        std::free(
            const_cast<char *>(out[i].intended_code));
        out[i].text = nullptr;
        out[i].intended_code = nullptr;
    }
}

void libime_learn(int32_t quanpin,
                  const char *intended_code,
                  const char *text,
                  const char *preceding) {
    if (!intended_code || !text || !*text) return;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return;
    std::vector<std::string> syllables =
        SplitSyllables(intended_code);
    if (syllables.size() != Utf8Length(text)) {
        syllables = ResolveCodeLocked(
            quanpin != 0, intended_code, text);
    }
    LearnLocked(syllables, text,
                preceding ? preceding : "");
}

void libime_add_user_word(
    const char *intended_code,
    const char *text) {
    if (!intended_code || !text || !*text) return;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return;
    LearnLocked(SplitSyllables(intended_code),
                text, "", /*history=*/false);
}

void libime_forget(const char *text) {
    if (!text || !*text) return;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return;
    try {
        g_ime->model()->history().forget(text);
        g_dirty_learning = true;
    } catch (...) {
    }
}

int32_t libime_import_learning(const char *path) {
    if (!path) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return 0;
    std::ifstream in(path);
    if (!in) return 0;
    int32_t imported = 0;
    std::string line;
    while (std::getline(in, line)) {
        const size_t tab1 = line.find('\t');
        if (tab1 == std::string::npos) continue;
        const size_t tab2 =
            line.find('\t', tab1 + 1);
        const std::string code =
            line.substr(0, tab1);
        const std::string text = line.substr(
            tab1 + 1,
            tab2 == std::string::npos
                ? std::string::npos
                : tab2 - tab1 - 1);
        int commits = 1;
        if (tab2 != std::string::npos) {
            commits = std::max(
                1, std::atoi(line.c_str() + tab2 + 1));
        }
        auto syllables = SplitSyllables(code);
        if (syllables.size() != Utf8Length(text)) {
            continue;
        }
        (void)commits;
        // User dictionary only, no history
        // injection (see LearnLocked).
        LearnLocked(syllables, text, "",
                    /*history=*/false);
        ++imported;
    }
    SaveLearningLocked();
    return imported;
}

void libime_flush_learning(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_dirty_learning) SaveLearningLocked();
}

void libime_trim_memory(void) {
    // Pressure path: flush learning so a jetsam kill
    // after this loses nothing, then hand the mapped
    // dictionary pages back (clean file-backed pages
    // refault on next use; the engine and its heap
    // state stay, so no reload cost beyond page-ins).
    libime_flush_learning();
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return;
    for (size_t i = 0; i < g_ime->dict()->dictSize();
         ++i) {
        if (const auto *trie = g_ime->dict()->trie(i)) {
            trie->dropMappedPages();
        }
    }
}

int64_t libime_mapped_bytes(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return 0;
    int64_t total = 0;
    for (size_t i = 0; i < g_ime->dict()->dictSize();
         ++i) {
        if (const auto *trie = g_ime->dict()->trie(i)) {
            total += static_cast<int64_t>(
                trie->mappedBytes());
        }
    }
    return total;
}

int32_t libime_preedit(int32_t quanpin,
                       const char *input, char *out,
                       int32_t capacity) {
    if (!input || !out || capacity <= 0) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return 0;
    ApplyProfileLocked(quanpin);
    PinyinContext ctx(g_ime.get());
    ctx.setUseShuangpin(quanpin == 0);
    ctx.type(input);
    const std::string preedit = ctx.preedit();
    if (preedit.empty()) return 0;
    std::snprintf(out, capacity, "%s",
                  preedit.c_str());
    return 1;
}

int32_t libime_sentence_aligns(const char *sentence,
                               const char *input,
                               int32_t quanpin,
                               int32_t fuzzy_mask) {
    if (!sentence || !input || !*sentence) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return 0;
    ApplyFuzzyLocked(fuzzy_mask, quanpin);
    ApplyProfileLocked(quanpin);
    const std::string text = sentence;
    const std::string buffer = input;
    // Whole-sentence candidate with this exact
    // text at full coverage is the fast path.
    {
        PinyinContext ctx(g_ime.get());
        ctx.setUseShuangpin(quanpin == 0);
        ctx.type(buffer);
        for (const auto &cand :
             ctx.candidatesToCursor()) {
            if (cand.toString() == text &&
                !cand.sentence().empty() &&
                cand.sentence()
                        .back()
                        ->to()
                        ->index() == buffer.size()) {
                return 1;
            }
        }
    }
    // Per-character reading check: segment the
    // buffer (quanpin syllables from preedit,
    // shuangpin code pairs), then each character
    // must be a candidate under its own segment.
    std::vector<std::string> segments;
    if (quanpin != 0) {
        PinyinContext ctx(g_ime.get());
        ctx.type(buffer);
        segments = SplitSyllables(ctx.preedit());
        std::string joined;
        for (const auto &s : segments) joined += s;
        if (joined != buffer) return 0;
    } else {
        if (buffer.size() % 2 != 0) return 0;
        for (size_t i = 0; i < buffer.size();
             i += 2) {
            segments.push_back(buffer.substr(i, 2));
        }
    }
    // Split text into UTF-8 characters.
    std::vector<std::string> chars;
    for (size_t i = 0; i < text.size();) {
        size_t len = 1;
        unsigned char c = text[i];
        if ((c & 0xF8) == 0xF0) len = 4;
        else if ((c & 0xF0) == 0xE0) len = 3;
        else if ((c & 0xE0) == 0xC0) len = 2;
        chars.push_back(text.substr(i, len));
        i += len;
    }
    if (chars.size() != segments.size()) return 0;
    for (size_t i = 0; i < chars.size(); ++i) {
        PinyinContext ctx(g_ime.get());
        ctx.setUseShuangpin(quanpin == 0);
        ctx.type(segments[i]);
        bool found = false;
        for (const auto &cand :
             ctx.candidatesToCursor()) {
            if (cand.toString() == chars[i] &&
                !cand.sentence().empty() &&
                cand.sentence()
                        .back()
                        ->to()
                        ->index() ==
                    segments[i].size()) {
                found = true;
                break;
            }
        }
        if (!found) return 0;
    }
    return 1;
}

int32_t libime_word_exists(const char *word) {
    if (!word || !*word) return 0;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ime) return 0;
    try {
        auto *model = g_ime->model();
        return model->isUnknown(model->index(word),
                                word)
                   ? 0
                   : 1;
    } catch (...) {
        return 0;
    }
}

const char *libime_engine_version(void) {
    return "1.1.18";
}

const char *libime_dict_version(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_dict_version.c_str();
}

}  // extern "C"
