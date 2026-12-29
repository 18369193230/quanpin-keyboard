#pragma once
// C contract between the Swift bridge and libime
// (fcitx libime 1.1.18 + kenlm, upstream original;
// see ../UPSTREAM.md). Swift owns the out array;
// the shell mallocs text/intended_code, released by
// libime_free_candidates. Source codes: 0 word,
// 1 multi-component sentence. Fuzzy mask bits in
// Settings.fuzzyPinyin id order: zh_z, ch_c, sh_s,
// an_ang, en_eng, in_ing, l_n, f_h, r_l.
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LibimeCandidateC {
    const char *text;
    const char *intended_code;
    int32_t consumed;
    int32_t source;
    int32_t low_evidence;
    int32_t learn_pinned;
    double log_score;
    double coverage;
    double learn_in_score;
} LibimeCandidateC;

// Point the engine at the installed data dir
// (sc.dict/extb.dict/supp.dict/sc.lm/version.txt
// plus packs/*/*.dict) and the user dir (user.dict,
// history.bin). Reloads when the data stamp moved.
// Returns 1 when a dictionary is loaded.
int32_t libime_configure(const char *data_dir,
                         const char *user_dir);
int32_t libime_has_dictionary(void);
// 1 when the data stamp moved since the last
// configure (a pack installed by the other
// process); configure() then reloads.
int32_t libime_data_changed(const char *data_dir);

// Mode (the `quanpin` argument everywhere):
// 0 = shuangpin code, 1 = quanpin letters,
// 2 = nine-grid digits (2-9 keypad patterns,
// apostrophe separators allowed).
int32_t libime_query_candidates(
    int32_t quanpin, const char *input,
    const char *preceding, int32_t limit,
    int32_t full_set, int32_t fuzzy_mask,
    LibimeCandidateC *out, int32_t capacity);
void libime_free_candidates(LibimeCandidateC *out,
                            int32_t count);

// Pick write-back: intended_code is space-joined
// toneless syllables when the candidate carried
// them, else the raw buffer code (quanpin letters
// or shuangpin pairs) which the shell resolves
// against the dictionary before learning.
void libime_learn(int32_t quanpin,
                  const char *intended_code,
                  const char *text,
                  const char *preceding);
// Personal-word promotion: user dictionary only,
// no history injection.
void libime_add_user_word(
    const char *intended_code, const char *text);
void libime_forget(const char *text);
// One-time learning import: TSV lines
// "syllable syllable\ttext\tcommits".
int32_t libime_import_learning(const char *path);
void libime_flush_learning(void);
void libime_trim_memory(void);
// Bytes of dictionary data mmap'd read-only (clean
// pages, not heap); 0 when heap-loaded. PerfLog
// attribution for the resident set.
int64_t libime_mapped_bytes(void);

int32_t libime_preedit(int32_t quanpin,
                       const char *input, char *out,
                       int32_t capacity);
int32_t libime_sentence_aligns(const char *sentence,
                               const char *input,
                               int32_t quanpin,
                               int32_t fuzzy_mask);
// Dictionary/LM word existence (association gate).
int32_t libime_word_exists(const char *word);

const char *libime_engine_version(void);
const char *libime_dict_version(void);

#ifdef __cplusplus
}
#endif
