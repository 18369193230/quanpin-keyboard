//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2011-7-12 Zou xu <zouivex@gmail.com>
//

#ifndef RIME_SYLLABIFIER_H_
#define RIME_SYLLABIFIER_H_

#include <stdint.h>
#include <rime_api.h>
#include <rime/common.h>
#include "spelling.h"

namespace rime {

class Prism;
class Corrector;

using SyllableId = int32_t;

// Correction-edge kinds (fork prototype, ENGINE-DESIGN §2.2).  Edits are
// priced in nat and deducted from credibility, so exact / fuzzy / abbrev /
// correction edges compete on one log scale.
enum EditKind {
  kEditNone = 0,
  kEditConfusion,
  kEditNeighbor,
  kEditTranspose,
  kEditOmission,  // user dropped a key; intended spelling has one more char
  kEditExtra,     // user typed an extra key; input span has one more char
};

struct EdgeProperties : SpellingProperties {
  EdgeProperties(SpellingProperties sup) : SpellingProperties(sup) {};
  EdgeProperties() = default;
  // 切分歧義編碼段的起始位置
  set<size_t> ambiguous_source_positions;
  // Correction metadata; defaults describe a non-correction edge.
  EditKind edit_kind = kEditNone;
  double edit_cost = 0.0;  // nat, already deducted from credibility
  // Packed (kind, typed char, intended char); identifies a systematic
  // repeat of the same edit for the discounted second occurrence.
  int edit_sig = 0;
  // Cross-syllable transposition: pending_out is the intended first char
  // of the next syllable, typed early and consumed by this edge's span;
  // the next edge must carry pending_in == that char.  A pending_in edge
  // does not count as a new edit (edit_counts == false, cost already paid
  // by the pending_out edge).
  char pending_in = 0;
  char pending_out = 0;
  bool edit_counts = false;
};

// Cost of a systematic second occurrence of the same edit (nat).
double CorrectionSystematicCost();
// Whole-string edit budget enforced by dictionary/user-dict traversal.
const int kMaxCorrectionEdits = 2;

using SpellingMap = map<SyllableId, EdgeProperties>;
using VertexMap = map<size_t, SpellingType>;
using EndVertexMap = map<size_t, SpellingMap>;
using EdgeMap = map<size_t, EndVertexMap>;

using SpellingPropertiesList = vector<const EdgeProperties*>;
using SpellingIndex = map<SyllableId, SpellingPropertiesList>;
using SpellingIndices = map<size_t, SpellingIndex>;

struct SyllableGraph {
  size_t input_length = 0;
  size_t interpreted_length = 0;
  VertexMap vertices;
  EdgeMap edges;
  SpellingIndices indices;
  // Correction expansion counters (per BuildSyllableGraph call).
  size_t corr_states = 0;
  size_t corr_edges = 0;       // correction edges surviving pruning
  size_t corr_dfs_visits = 0;
  bool corr_truncated = false;
  size_t corr_kind_edges[6] = {};
};

// Correction-edge gate pricing (nat), per schema via
// translator/correction_gate_* config keys; see syllabifier.cc.
// neighbor/confusion/transpose: extra cost when a normal/fuzzy parse of
// the whole input already exists; len_slope/transpose_slope: gate growth
// per log2(len/4); abbrev: extra cost for an edge manufacturing a
// >=3-char syllable when only an abbrev parse exists; abbrev_delta:
// credibility refund on abbrev edges (jianpin pricing, quanpin only).
struct CorrectionGate {
  double neighbor = 0.0;
  double confusion = 0.0;
  double transpose = 0.0;
  double abbrev = 0.0;
  double len_slope = 0.0;
  double transpose_slope = 0.0;
  double abbrev_delta = 0.0;
};

class Syllabifier {
 public:
  Syllabifier() = default;
  explicit Syllabifier(const string& delimiters,
                       bool enable_completion = false,
                       bool strict_spelling = false)
      : delimiters_(delimiters),
        enable_completion_(enable_completion),
        strict_spelling_(strict_spelling) {}

  RIME_DLL int BuildSyllableGraph(const string& input,
                                  Prism& prism,
                                  SyllableGraph* graph);
  RIME_DLL void EnableCorrection(Corrector* corrector);
  void SetCorrectionGate(const CorrectionGate& gate) {
    gate_ = gate;
    gate_set_ = true;
  }

 protected:
  void CheckOverlappedSpellings(SyllableGraph* graph, size_t start, size_t end);
  void Transpose(SyllableGraph* graph);

  string delimiters_;
  bool enable_completion_ = false;
  bool strict_spelling_ = false;
  Corrector* corrector_ = nullptr;
  CorrectionGate gate_;
  bool gate_set_ = false;
};

}  // namespace rime

#endif  // RIME_SYLLABIFIER_H_
