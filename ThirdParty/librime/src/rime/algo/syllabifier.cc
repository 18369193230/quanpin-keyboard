//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2011-07-12 Zou Xu <zouivex@gmail.com>
// 2012-02-11 GONG Chen <chen.sst@gmail.com>
//
#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <queue>
#include <tuple>
#include <unordered_map>
#include <boost/range/adaptor/reversed.hpp>
#include <rime/algo/syllabifier.h>
#include <rime/dict/corrector.h>
#include <rime/dict/prism.h>
#include "syllabifier.h"

namespace rime {
using namespace corrector;

using Vertex = pair<size_t, SpellingType>;
using VertexQueue =
    std::priority_queue<Vertex, vector<Vertex>, std::greater<Vertex>>;

// 權重階梯：
// 1. 全拼：用戶完整輸入了所有編碼。Penalty = 0
// 2. 簡拼：用戶輸入了縮寫，明確希望匹配某個字。Penalty ≈ -2.3
// 3. 補全 (Completion)：用戶還沒打完，算法瞎猜的。Penalty ≈ -3.0
const double kCompletionPenalty = -2.995732273553991;  // log(0.05)

// ---------------------------------------------------------------------------
// Correction edges (fork prototype, ENGINE-DESIGN §2).  Instead of the
// upstream corrector (sym-delete prism + flat log(0.01) credibility, which
// cannot price neighbour/confusion/transpose/extra-key edits and gives
// them the wrong span), we walk the prism trie from each normally-reached
// vertex with at most one key-level edit per syllable:
//   confusion / neighbour substitution, omission (dropped key),
//   extra key (skipped typed char), adjacent transposition (including
//   cross-syllable, carried by EdgeProperties::pending_in/out).
// Only normal spellings are expanded (no edit stacked on abbrev/fuzzy).
// Edge credibility = spelling credibility - edit cost (nat), one log
// scale with exact/fuzzy/abbrev.  Whole-string budget (<=2 edits, second
// only systematic or in long input) is enforced during dictionary
// traversal, where the path is known; generation here is bounded by
// hard caps below, never by timeouts.
// ---------------------------------------------------------------------------
struct CorrCosts {
  // Fitted on the injection set against clean/merge guards
  // (initial values were 1.8/2.2/1.6/2.4/2.4/0.8).
  double confusion = 2.0;
  double neighbor = 3.2;
  double transpose = 1.6;
  double omission = 2.0;
  double extra = 1.5;
  double systematic = 0.8;
  // Gate penalties (nat) added to a correction edge when the typed input
  // already parses end-to-end without correction: gate_exact when a
  // normal/fuzzy parse exists (clean sentence: an edit must beat a real
  // parse, so it pays more), gate_abbrev when only an abbrev parse exists
  // and the edge manufactures a full-length (>=3 char) syllable from
  // initials (abbrev intent: extra-key skipping the initial, or omission
  // completing it, must not undercut the abbrev price).  Two-key
  // shuangpin codes are exempt from gate_abbrev: there the abbrev parse
  // of a dropped/extra key is garbage and the edit is the recovery path.
  // When no full parse exists the gate is open (costs as fitted).
  double gate_exact = 0.0;
  double gate_abbrev = 0.0;
  double gate_transpose = 0.0;  // exact-parse gate for transposition
  double gate_confusion = 0.0;  // exact-parse gate for confusion pairs
  // Length slope: exact-parse gate grows with log2(len/4).  A long clean
  // sentence offers O(len) alternative one-edit parses and the best of
  // them overfits the grammar (multiple comparisons); a 2-syllable word
  // offers few, and there the typo prior dominates.  Applies to the
  // neighbour gate and (separately) the transpose gate.
  double gate_len_slope = 0.0;
  double gate_transpose_slope = 0.0;
  // Credibility delta added to abbrev edges at graph build (nat).
  // Upstream calculus bakes log(0.5) per abbrev syllable into the prism;
  // a positive delta refunds part of it, favouring multi-syllable abbrev
  // parses (jianpin words) over single-syllable ones.
  double abbrev_delta = 0.0;
};

const CorrCosts& GetCorrCosts() {
  static const CorrCosts costs = [] {
    CorrCosts c;
    // Prototype fitting knob: RIME_CORR_COSTS=conf,nei,trans,omit,extra,sys
    if (const char* env = std::getenv("RIME_CORR_GATE")) {
      double v[6] = {0, 0, 0, 0, 0, 0};
      int n = std::sscanf(env, "%lf,%lf,%lf,%lf,%lf,%lf", &v[0], &v[1],
                          &v[2], &v[3], &v[4], &v[5]);
      if (n >= 2) {
        c.gate_exact = v[0];
        c.gate_abbrev = v[1];
        c.gate_transpose = n >= 3 ? v[2] : v[0];
        c.gate_confusion = n >= 4 ? v[3] : v[0];
        c.gate_len_slope = n >= 5 ? v[4] : 0.0;
        c.gate_transpose_slope = n >= 6 ? v[5] : 0.0;
      }
    }
    if (const char* env = std::getenv("RIME_CORR_ABBREV_DELTA")) {
      c.abbrev_delta = std::atof(env);
    }
    if (const char* env = std::getenv("RIME_CORR_COSTS")) {
      double v[6];
      if (std::sscanf(env, "%lf,%lf,%lf,%lf,%lf,%lf", &v[0], &v[1], &v[2],
                      &v[3], &v[4], &v[5]) == 6) {
        c = CorrCosts{v[0], v[1], v[2], v[3], v[4], v[5]};
      }
    }
    return c;
  }();
  return costs;
}

bool CorrectionEdgesEnabled() {
  static const bool enabled = !std::getenv("RIME_CORR_OFF");
  return enabled;
}

const char* NeighborKeys(char c) {
  // QWERTY adjacency including diagonals (same table the injection-set
  // generator used, so generation and evaluation agree on "neighbour").
  switch (c) {
    case 'q': return "wa";
    case 'w': return "qeas";
    case 'e': return "wrsd";
    case 'r': return "etdf";
    case 't': return "ryfg";
    case 'y': return "tugh";
    case 'u': return "yijh";
    case 'i': return "uojk";
    case 'o': return "ipkl";
    case 'p': return "ol";
    case 'a': return "qwsz";
    case 's': return "awedxz";
    case 'd': return "serfcx";
    case 'f': return "drtgcv";
    case 'g': return "ftyhvb";
    case 'h': return "gyujnb";
    case 'j': return "huiknm";
    case 'k': return "jiolm";
    case 'l': return "kop";
    case 'z': return "asx";
    case 'x': return "zsdc";
    case 'c': return "xdfv";
    case 'v': return "cfgb";
    case 'b': return "vghn";
    case 'n': return "bhjm";
    case 'm': return "njk";
    default: return "";
  }
}

bool IsConfusionPair(char typed, char intended) {
  // Phonetic confusion pairs in key space (shuangpin initials zh/ch/sh
  // are v/i/u); same set as the injection generator.
  static const char* pairs[] = {"td", "bp", "gk", "vz",
                                "ic", "us", "ln", "fh"};
  for (const char* p : pairs) {
    if ((typed == p[0] && intended == p[1]) ||
        (typed == p[1] && intended == p[0]))
      return true;
  }
  return false;
}

int EditSig(EditKind kind, char typed, char intended) {
  return (static_cast<int>(kind) << 16) |
         (static_cast<unsigned char>(typed) << 8) |
         static_cast<unsigned char>(intended);
}

const size_t kMaxCorrStates = 4096;
const size_t kMaxCorrStatesPerPos = 256;
const size_t kMaxCorrEdges = 4096;
const size_t kMaxCorrDfsVisits = 60000;
const int kMaxIntendedSpelling = 8;

struct CorrCandidate {
  size_t end_pos;
  int spelling_id;
  EditKind kind;
  double cost;
  int sig;
  char pending_out;
  int intended_len = 0;
};

using CorrCandidateMap =
    map<std::tuple<size_t, int, char>, CorrCandidate>;
using ChildCache = std::unordered_map<size_t, vector<Prism::Child>>;

class CorrEnumerator {
 public:
  CorrEnumerator(const string& input,
                 const string& delimiters,
                 Prism& prism,
                 size_t begin,
                 char pending_in,
                 bool allow_length_change,
                 ChildCache* child_cache,
                 size_t* visits,
                 bool* truncated)
      : input_(input),
        delimiters_(delimiters),
        prism_(prism),
        begin_(begin),
        pending_in_(pending_in),
        allow_length_change_(allow_length_change),
        child_cache_(child_cache),
        visits_(visits),
        truncated_(truncated) {}

  void Run(CorrCandidateMap* out) {
    out_ = out;
    if (pending_in_) {
      // The pending char is the intended first char of this syllable;
      // it was typed (and consumed) by the previous edge's span.
      for (const auto& child : Children(0)) {
        if (child.ch == pending_in_) {
          Dfs(child.node_pos, child.value, 0, 1, kEditTranspose, 0.0, 0,
              false);
          break;
        }
      }
    } else {
      Dfs(0, -1, 0, 0, kEditNone, 0.0, 0, false);
    }
  }

 private:
  const vector<Prism::Child>& Children(size_t node) {
    auto it = child_cache_->find(node);
    if (it == child_cache_->end()) {
      vector<Prism::Child> children;
      prism_.Children(node, &children);
      it = child_cache_->emplace(node, std::move(children)).first;
    }
    return it->second;
  }

  void Emit(size_t end_pos, int spelling_id, EditKind kind, double cost,
            int sig, char pending_out, int intended_len = 0) {
    auto key = std::make_tuple(end_pos, spelling_id, pending_out);
    auto it = out_->find(key);
    if (it == out_->end() || cost < it->second.cost) {
      (*out_)[key] = CorrCandidate{end_pos, spelling_id, kind, cost, sig,
                                   pending_out, intended_len};
    }
  }

  // node/value: prism trie state; k: typed chars consumed from begin_;
  // intended: intended spelling length so far; kind/cost/sig: the one
  // edit used in this syllable (kEditNone while unused).
  // need_exact: an omission/extra edit must be followed by an exact
  // typed char in the same syllable.  A trailing omission is just an
  // abbreviation (already priced as abbrev) and a trailing extra key
  // is the next syllable's leading extra; generating either would
  // reopen the abbrev back door at correction prices and multiply
  // alternative parses in clean input.
  void Dfs(size_t node, int value, size_t k, int intended, EditKind kind,
           double cost, int sig, bool need_exact) {
    if (++*visits_ > kMaxCorrDfsVisits) {
      *truncated_ = true;
      return;
    }
    const CorrCosts& costs = GetCorrCosts();
    size_t rem = input_.length() - begin_;
    if (value >= 0 && kind != kEditNone && intended >= 2 && k >= 1 &&
        !need_exact) {
      size_t end_pos = begin_ + k;
      while (end_pos < input_.length() &&
             delimiters_.find(input_[end_pos]) != string::npos)
        ++end_pos;
      Emit(end_pos, value, kind, cost, sig, 0, intended);
    }
    if (intended >= kMaxIntendedSpelling)
      return;
    // Extra key: skip one typed char without advancing the trie.
    if (allow_length_change_ && kind == kEditNone && k < rem &&
        std::isalpha(static_cast<unsigned char>(input_[begin_ + k]))) {
      char typed = input_[begin_ + k];
      Dfs(node, value, k + 1, intended, kEditExtra, costs.extra,
          EditSig(kEditExtra, typed, 0), true);
    }
    for (const auto& child : Children(node)) {
      char c = child.ch;
      // Exact char.
      if (k < rem && c == input_[begin_ + k]) {
        Dfs(child.node_pos, child.value, k + 1, intended + 1, kind, cost,
            sig, false);
      }
      if (kind != kEditNone)
        continue;  // at most one edit per syllable
      bool c_alpha = std::isalpha(static_cast<unsigned char>(c));
      // Substitution: confusion pair (cheaper) or QWERTY neighbour only;
      // arbitrary substitution is not generated.
      if (k < rem && c_alpha) {
        char typed = input_[begin_ + k];
        if (typed != c &&
            std::isalpha(static_cast<unsigned char>(typed))) {
          // Confusion pairs are initial phonetics (g/k, zh/z, l/n...):
          // in shuangpin the second key is a final, where k=ao vs g=eng
          // share nothing.  libime defines fuzzy/correction on syllable
          // initial/final, never raw key position (pinyindata.cpp).
          if (intended == 0 && IsConfusionPair(typed, c)) {
            Dfs(child.node_pos, child.value, k + 1, intended + 1,
                kEditConfusion, costs.confusion,
                EditSig(kEditConfusion, typed, c), false);
          } else if (std::strchr(NeighborKeys(typed), c)) {
            Dfs(child.node_pos, child.value, k + 1, intended + 1,
                kEditNeighbor, costs.neighbor,
                EditSig(kEditNeighbor, typed, c), false);
          }
        }
      }
      // Omission: intended char the user dropped; consume no input.
      if (allow_length_change_ && c_alpha) {
        Dfs(child.node_pos, child.value, k, intended + 1, kEditOmission,
            costs.omission, EditSig(kEditOmission, 0, c), true);
      }
      // Adjacent transposition: typed x y, intended y x.  If y completes
      // this syllable, x is the next syllable's first intended char
      // (pending_out); otherwise x continues this syllable.
      if (k + 1 < rem && c_alpha && c == input_[begin_ + k + 1]) {
        char typed = input_[begin_ + k];
        if (typed != c &&
            std::isalpha(static_cast<unsigned char>(typed))) {
          int tsig = EditSig(kEditTranspose, typed, c);
          if (child.value >= 0 && intended + 1 >= 2) {
            Emit(begin_ + k + 2, child.value, kEditTranspose,
                 costs.transpose, tsig, typed, intended + 1);
          }
          for (const auto& grand : Children(child.node_pos)) {
            if (grand.ch == typed) {
              Dfs(grand.node_pos, grand.value, k + 2, intended + 2,
                  kEditTranspose, costs.transpose, tsig, false);
              break;
            }
          }
        }
      }
    }
  }

  const string& input_;
  const string& delimiters_;
  Prism& prism_;
  size_t begin_;
  char pending_in_;
  bool allow_length_change_;
  ChildCache* child_cache_;
  size_t* visits_;
  bool* truncated_;
  CorrCandidateMap* out_ = nullptr;
};

struct CorrState {
  int edits;
  double cost;
  size_t pos;
  char pending;
  int sig;
  bool operator>(const CorrState& other) const {
    if (edits != other.edits)
      return edits > other.edits;
    if (cost != other.cost)
      return cost > other.cost;
    return pos > other.pos;
  }
};


int Syllabifier::BuildSyllableGraph(const string& input,
                                    Prism& prism,
                                    SyllableGraph* graph) {
  if (input.empty())
    return 0;
  // Schema config wins; env knobs are the prototype fitting fallback.
  CorrectionGate gate_params = gate_;
  if (!gate_set_) {
    const CorrCosts& c = GetCorrCosts();
    gate_params = CorrectionGate{c.gate_exact, c.gate_confusion, c.gate_transpose,
                          c.gate_abbrev, c.gate_len_slope,
                          c.gate_transpose_slope, c.abbrev_delta};
  }

  size_t farthest = 0;
  VertexQueue queue;
  queue.push(Vertex{0, kNormalSpelling});  // start

  while (!queue.empty()) {
    Vertex vertex(queue.top());
    queue.pop();
    size_t current_pos = vertex.first;

    // record a visit to the vertex
    if (graph->vertices.find(current_pos) == graph->vertices.end()) {
      graph->vertices.insert(vertex);  // preferred spelling type comes first
    } else {
      //      graph->vertices[current_pos] =
      //          std::min(vertex.second, graph->vertices[current_pos]);
      continue;  // discard worse spelling types
    }

    if (current_pos > farthest)
      farthest = current_pos;

    // consume leading delimiters
    size_t begin_pos = current_pos;
    while (begin_pos < input.length() &&
           delimiters_.find(input[begin_pos]) != string::npos)
      ++begin_pos;
    DLOG(INFO) << "current_pos: " << current_pos
               << ", begin_pos: " << begin_pos;

    // see where we can go by advancing a syllable
    vector<Prism::Match> matches;
    auto current_input = input.substr(begin_pos);
    prism.CommonPrefixSearch(current_input, &matches);

    size_t leading_gap = begin_pos - current_pos;
    if (!matches.empty()) {
      auto& end_vertices(graph->edges[current_pos]);
      for (const auto& m : matches) {
        if (m.length == 0)
          continue;
        size_t end_pos = current_pos + leading_gap + m.length;
        // consume trailing delimiters
        while (end_pos < input.length() &&
               delimiters_.find(input[end_pos]) != string::npos)
          ++end_pos;
        DLOG(INFO) << "end_pos: " << end_pos;
        bool matches_input = (current_pos == 0 && end_pos == input.length());
        SpellingMap& spellings(end_vertices[end_pos]);
        SpellingType end_vertex_type = kInvalidSpelling;
        // when spelling algebra is enabled,
        // a spelling evaluates to a set of syllables;
        // otherwise, it resembles exactly the syllable itself.
        SpellingAccessor accessor(prism.QuerySpelling(m.value));
        while (!accessor.exhausted()) {
          SyllableId syllable_id = accessor.syllable_id();
          EdgeProperties props(accessor.properties());
          if (strict_spelling_ && matches_input &&
              props.type != kNormalSpelling) {
            // disqualify fuzzy spelling or abbreviation as single word
          } else {
            props.end_pos = end_pos;
            if (props.type == kAbbreviation)
              props.credibility += gate_params.abbrev_delta;
            // add a syllable with properties to the edge's
            // spelling-to-syllable map
            auto it = spellings.find(syllable_id);
            if (it == spellings.end()) {
              spellings.insert({syllable_id, props});
            } else {
              it->second.type = (std::min)(it->second.type, props.type);
            }
            // let end_vertex_type be the best (smaller) type of spelling
            // that ends at the vertex
            if (end_vertex_type > props.type && !props.is_correction) {
              end_vertex_type = props.type;
            }
          }
          accessor.Next();
        }
        if (spellings.empty()) {
          DLOG(INFO) << "not spelled.";
          end_vertices.erase(end_pos);
          continue;
        }
        // find the best common type in a path up to the end vertex
        // eg. pinyin "shurfa" has vertex type kNormalSpelling at position 3,
        // kAbbreviation at position 4 and kAbbreviation at position 6
        if (end_vertex_type < vertex.second) {
          end_vertex_type = vertex.second;
        }
        queue.push(Vertex{end_pos, end_vertex_type});
        DLOG(INFO) << "added to syllable graph, edge: [" << current_pos << ", "
                   << end_pos << ")";
      }
    }
  }

  // Correction-edge expansion (see CorrEnumerator above).  Runs after the
  // exact/abbrev/fuzzy graph is built; exact edges are never dropped to
  // make room for correction edges.
  set<size_t> correction_vertices;
  bool correction_ran = false;
  bool tail_abbrev_cover = false;
  // Positions that reach the end via normal/fuzzy edges, and abbrev
  // landings on a one-abbrev full parse (normal prefix, one abbrev
  // syllable, normal suffix): the dropped-second-key recovery shape
  // (typed "ab c ef gh" for ab cd ef gh), kept under tail pruning.
  set<size_t> suffix_normal_to_end;
  set<size_t> abbrev_keep_vertices;
  SpellingType last_type_snapshot = kInvalidSpelling;
  if (corrector_ && CorrectionEdgesEnabled() && input.length() >= 2) {
    correction_ran = true;
    auto farthest_it = graph->vertices.find(farthest);
    SpellingType farthest_type = farthest_it == graph->vertices.end()
                                     ? kNormalSpelling
                                     : farthest_it->second;
    // Snapshot before correction vertices exist, so a correction parse
    // cannot trigger pruning of abbrev edges (jianpin protection).
    last_type_snapshot =
        (std::max)(farthest_type, kFuzzySpelling);
    set<size_t> original_vertices;
    for (const auto& v : graph->vertices)
      original_vertices.insert(v.first);
    // Length-changing edits (omission/extra) are only generated when
    // the typed input does not already parse end-to-end as normal
    // syllables.  When it does, omission/extra alternative parses are
    // the main source of graph explosion and grammar-overfit garbage
    // sentences in clean long input, while a dropped/extra key in
    // shuangpin (and usually quanpin) breaks the normal parse and
    // re-enables them.  Span-preserving edits (substitution,
    // transposition) are always generated.
    bool exact_full_parse =
        farthest == input.length() && farthest_type <= kFuzzySpelling;
    bool abbrev_full_parse =
        farthest == input.length() && farthest_type > kFuzzySpelling;
    // Graph-cut (compute): an in-progress tail -- normal/fuzzy
    // syllables plus a final abbreviation (shuangpin odd length: the
    // last syllable's initial only; quanpin "...m") -- used to keep
    // the whole abbreviation forest (last_type == kAbbreviation in
    // pruning below) and enable omission/extra at every position,
    // multiplying retained edges ~10x vs the even-length exact parse
    // for the same sentence.  The intended parse only needs the tail
    // abbreviation; internal abbreviation edges are alternative
    // parses the exact case already prunes.  Jianpin/mixed input has
    // no normal prefix cover, so its forest is untouched.
    // Length-changing edits are likewise windowed to the tail (or
    // the normal-parse break frontier): a dropped/extra key further
    // back misaligns the following syllables and breaks the normal
    // parse there, so recovery only needs edits near the break/tail;
    // generating them at every position is what fed the state
    // explosion (correction landings at shifted offsets seeding
    // further edits).  Window is in typed chars from the end /
    // frontier; RIME_CORR_LC_WINDOW overrides for offline sweeps.
    set<size_t> normal_reachable{0};
    size_t normal_frontier = 0;
    for (const auto& start : graph->edges) {
      if (!normal_reachable.count(start.first))
        continue;
      for (const auto& end : start.second) {
        for (const auto& spelling : end.second) {
          if (spelling.second.type <= kFuzzySpelling &&
              !spelling.second.is_correction) {
            normal_reachable.insert(end.first);
            if (end.first > normal_frontier)
              normal_frontier = end.first;
            break;
          }
        }
      }
    }
    if (!exact_full_parse && farthest == input.length()) {
      for (const auto& start : graph->edges) {
        if (start.first == 0 || !normal_reachable.count(start.first))
          continue;
        auto end_it = start.second.find(input.length());
        if (end_it == start.second.end())
          continue;
        for (const auto& spelling : end_it->second) {
          if (spelling.second.type == kAbbreviation) {
            tail_abbrev_cover = true;
            break;
          }
        }
        if (tail_abbrev_cover)
          break;
      }
    }
    if (std::getenv("RIME_CORR_NO_TAIL_PRUNE"))
      tail_abbrev_cover = false;
    if (tail_abbrev_cover) {
      suffix_normal_to_end.insert(input.length());
      for (auto start = graph->edges.rbegin(); start != graph->edges.rend();
           ++start) {
        for (const auto& end : start->second) {
          if (!suffix_normal_to_end.count(end.first))
            continue;
          for (const auto& spelling : end.second) {
            if (spelling.second.type <= kFuzzySpelling &&
                !spelling.second.is_correction) {
              suffix_normal_to_end.insert(start->first);
              break;
            }
          }
        }
      }
      for (const auto& start : graph->edges) {
        if (!normal_reachable.count(start.first))
          continue;
        for (const auto& end : start.second) {
          if (!suffix_normal_to_end.count(end.first))
            continue;
          for (const auto& spelling : end.second) {
            if (spelling.second.type == kAbbreviation) {
              abbrev_keep_vertices.insert(end.first);
              break;
            }
          }
        }
      }
    }
    // Short inputs (<=10 typed chars, a word or two) generate
    // length-changing edits everywhere -- a typo there is the whole
    // input, and the inject sets prove early edits must recover.
    // Long input only pays for the last 6 chars before the tail /
    // break frontier: a length-changing typo further back misaligns
    // every following syllable, so it either breaks the normal
    // parse near the edit (frontier window) or hides behind a run
    // of coincidentally valid shifted syllables (tail window);
    // a dropped second key anywhere still recovers through the
    // one-abbrev parse kept above, which is not windowed.
    static const size_t kLcWindow = [] {
      const char* env = std::getenv("RIME_CORR_LC_WINDOW");
      return env ? static_cast<size_t>(std::atoi(env)) : size_t{6};
    }();
    const bool parse_break = farthest < input.length();
    const size_t lc_window_anchor =
        parse_break ? normal_frontier : input.length();
    static const size_t kLcShort = [] {
      const char* env = std::getenv("RIME_CORR_LC_SHORT");
      return env ? static_cast<size_t>(std::atoi(env)) : size_t{10};
    }();
    const size_t lc_window_start =
        lc_window_anchor <= kLcShort || lc_window_anchor <= kLcWindow
            ? 0
            : lc_window_anchor - kLcWindow;
    auto allow_length_change_at = [&](const CorrState& state) {
      if (exact_full_parse)
        return false;
      if (state.pos >= lc_window_start)
        return true;
      // Past the break, a correction landing chains exact edges; a
      // systematic second length-changing edit may sit there.
      return parse_break && state.edits >= 1 &&
             state.pos >= normal_frontier;
    };

    auto insert_edge = [&](size_t start, size_t end, SyllableId syllable_id,
                           const EdgeProperties& props) -> bool {
      auto& spellings = graph->edges[start][end];
      auto it = spellings.find(syllable_id);
      if (it == spellings.end()) {
        spellings.insert({syllable_id, props});
        return true;
      }
      if (props.credibility > it->second.credibility + 1e-9) {
        auto ambiguous = it->second.ambiguous_source_positions;
        it->second = props;
        it->second.ambiguous_source_positions = ambiguous;
        return true;
      }
      return false;
    };
    auto ensure_vertex = [&](size_t pos, SpellingType type) {
      if (graph->vertices.find(pos) == graph->vertices.end())
        graph->vertices[pos] = type;
      correction_vertices.insert(pos);
      if (pos > farthest)
        farthest = pos;
    };

    ChildCache child_cache;
    std::priority_queue<CorrState, vector<CorrState>,
                        std::greater<CorrState>>
        states;
    map<std::tuple<size_t, char, int>, double> visited;
    map<size_t, size_t> states_per_pos;
    auto enqueue = [&](const CorrState& state) {
      auto key = std::make_tuple(state.pos, state.pending, state.sig);
      auto it = visited.find(key);
      if (it != visited.end() && it->second <= state.cost + 1e-9)
        return;
      if (states_per_pos[state.pos] >= kMaxCorrStatesPerPos) {
        graph->corr_truncated = true;
        return;
      }
      visited[key] = state.cost;
      ++states_per_pos[state.pos];
      states.push(state);
    };
    for (const auto& v : graph->vertices) {
      // Only expand from vertices reached by a normal/fuzzy path; an
      // abbrev-only vertex means the user is jianpin-typing there and
      // stacking an edit on it is not generated (ENGINE-DESIGN §2.2).
      if (v.second <= kFuzzySpelling)
        enqueue(CorrState{0, 0.0, v.first, 0, 0});
    }
    set<size_t> exact_generated;
    size_t corr_edges_inserted = 0;
    while (!states.empty()) {
      CorrState state = states.top();
      states.pop();
      if (++graph->corr_states > kMaxCorrStates) {
        graph->corr_truncated = true;
        break;
      }
      size_t begin_pos = state.pos;
      while (begin_pos < input.length() &&
             delimiters_.find(input[begin_pos]) != string::npos)
        ++begin_pos;
      if (begin_pos >= input.length())
        continue;
      // Exact edges out of positions the exact pass never reached
      // (e.g. the odd offset after a dropped/extra key).
      if (!state.pending && !original_vertices.count(state.pos) &&
          !exact_generated.count(state.pos)) {
        exact_generated.insert(state.pos);
        vector<Prism::Match> matches;
        prism.CommonPrefixSearch(input.substr(begin_pos), &matches);
        for (const auto& m : matches) {
          if (m.length == 0)
            continue;
          size_t end_pos = state.pos + (begin_pos - state.pos) + m.length;
          while (end_pos < input.length() &&
                 delimiters_.find(input[end_pos]) != string::npos)
            ++end_pos;
          SpellingType best_type = kInvalidSpelling;
          SpellingAccessor accessor(prism.QuerySpelling(m.value));
          while (!accessor.exhausted()) {
            EdgeProperties props(accessor.properties());
            // Under an exact or tail-abbrev cover, internal abbrev
            // edges are pruned below anyway; inserting them only
            // seeds correction states at abbrev landings.  A tail
            // abbrev (end == input length) stays: it is the
            // in-progress last syllable after a correction landing.
            if (props.type == kAbbreviation &&
                (exact_full_parse ||
                 (tail_abbrev_cover && end_pos < input.length() &&
                  !suffix_normal_to_end.count(end_pos)))) {
              accessor.Next();
              continue;
            }
            props.end_pos = end_pos;
            if (props.type == kAbbreviation)
              props.credibility += gate_params.abbrev_delta;
            if (insert_edge(state.pos, end_pos, accessor.syllable_id(),
                            props) &&
                props.type < best_type)
              best_type = props.type;
            accessor.Next();
          }
          if (best_type != kInvalidSpelling) {
            ensure_vertex(end_pos, best_type);
            enqueue(CorrState{state.edits, state.cost, end_pos, 0,
                              state.sig});
          }
        }
      }
      if (!state.pending && state.edits >= kMaxCorrectionEdits)
        continue;
      CorrCandidateMap candidates;
      CorrEnumerator enumerator(input, delimiters_, prism, begin_pos,
                                state.pending,
                                allow_length_change_at(state),
                                &child_cache,
                                &graph->corr_dfs_visits,
                                &graph->corr_truncated);
      enumerator.Run(&candidates);
      for (const auto& kv : candidates) {
        const CorrCandidate& cand = kv.second;
        int new_edits = state.edits;
        int new_sig = state.sig;
        if (!state.pending) {
          // Second edit: systematic repeat, or independent in long
          // input only (ENGINE-DESIGN §2.2).
          if (state.edits == 1 && cand.sig != state.sig &&
              input.length() < 12)
            continue;
          new_edits = state.edits + 1;
          if (state.edits == 0)
            new_sig = cand.sig;
        }
        if (corr_edges_inserted >= kMaxCorrEdges) {
          graph->corr_truncated = true;
          break;
        }
        bool any = false;
        SpellingAccessor accessor(prism.QuerySpelling(cand.spelling_id));
        while (!accessor.exhausted()) {
          SpellingProperties base = accessor.properties();
          // Only from normal spellings: no edit on abbrev/fuzzy, and
          // algebra-marked correction spellings are not re-corrected.
          if (base.type == kNormalSpelling && !base.is_correction) {
            EdgeProperties props(base);
            props.end_pos = cand.end_pos;
            props.is_correction = true;
            double len_factor =
                (std::max)(0.0, std::log2(input.length() / 4.0));
            double gate = exact_full_parse
                              ? (cand.kind == kEditTranspose
                                     ? gate_params.transpose + gate_params.transpose_slope *
                                               len_factor
                                     : cand.kind == kEditConfusion
                                           ? gate_params.confusion + gate_params.len_slope *
                                                     len_factor
                                           : gate_params.neighbor + gate_params.len_slope *
                                                     len_factor)
                              : (abbrev_full_parse && cand.intended_len >= 3
                                     ? gate_params.abbrev
                                     : 0.0);
            props.credibility = base.credibility - cand.cost - gate;
            props.edit_kind = cand.kind;
            props.edit_cost = cand.cost + gate;
            props.edit_sig = cand.sig;
            props.pending_in = state.pending;
            props.pending_out = cand.pending_out;
            props.edit_counts = !state.pending;
            if (insert_edge(state.pos, cand.end_pos,
                            accessor.syllable_id(), props)) {
              ++corr_edges_inserted;
              any = true;
            }
          }
          accessor.Next();
        }
        if (any) {
          correction_vertices.insert(state.pos);
          ensure_vertex(cand.end_pos, kNormalSpelling);
          enqueue(CorrState{new_edits, state.cost + cand.cost,
                            cand.end_pos, cand.pending_out, new_sig});
        }
      }
    }
  }

  DLOG(INFO) << "remove stale vertices and edges";
  set<int> good;
  good.insert(farthest);
  // fuzzy spellings are immune to invalidation by normal spellings.
  // Tail-abbrev cover: prune as if the parse were fuzzy -- internal
  // abbreviation edges go, only the tail abbreviation (exempted in
  // the edge loop below) survives.
  SpellingType last_type =
      tail_abbrev_cover
          ? kFuzzySpelling
          : correction_ran
                ? last_type_snapshot
                : (std::max)(graph->vertices[farthest], kFuzzySpelling);
  for (int i = farthest - 1; i >= 0; --i) {
    if (graph->vertices.find(i) == graph->vertices.end())
      continue;
    // remove stale edges
    for (auto j = graph->edges[i].begin(); j != graph->edges[i].end();) {
      if (good.find(j->first) == good.end()) {
        // not connected
        graph->edges[i].erase(j++);
        continue;
      }
      // remove disqualified syllables (eg. matching abbreviated spellings)
      // when there is a path of more favored type
      SpellingType edge_type = kInvalidSpelling;
      for (auto k = j->second.begin(); k != j->second.end();) {
        if (k->second.is_correction) {
          ++k;
          continue;  // Don't care correction edges
        }
        if (tail_abbrev_cover && k->second.type == kAbbreviation &&
            (j->first == input.length() ||
             suffix_normal_to_end.count(j->first))) {
          ++k;  // tail syllable, or one-abbrev recovery parse
          continue;
        }
        if (k->second.type > last_type) {
          j->second.erase(k++);
        } else {
          if (k->second.type < edge_type)
            edge_type = k->second.type;
          ++k;
        }
      }
      if (j->second.empty()) {
        graph->edges[i].erase(j++);
      } else {
        if (edge_type < kAbbreviation)
          CheckOverlappedSpellings(graph, i, j->first);
        ++j;
      }
    }
    if ((graph->vertices[i] > last_type && !correction_vertices.count(i) &&
         !abbrev_keep_vertices.count(i)) ||
        graph->edges[i].empty()) {
      DLOG(INFO) << "remove stale vertex at " << i;
      graph->vertices.erase(i);
      graph->edges.erase(i);
      continue;
    }
    // keep the valid vertex
    good.insert(i);
  }

  if (enable_completion_ && farthest < input.length()) {
    DLOG(INFO) << "completion enabled";
    const size_t kExpandSearchLimit = 512;
    vector<Prism::Match> keys;
    prism.ExpandSearch(input.substr(farthest), &keys, kExpandSearchLimit);
    if (!keys.empty()) {
      size_t current_pos = farthest;
      size_t end_pos = input.length();
      size_t code_length = end_pos - current_pos;
      auto& end_vertices(graph->edges[current_pos]);
      auto& spellings(end_vertices[end_pos]);
      for (const auto& m : keys) {
        if (m.length < code_length)
          continue;
        // when spelling algebra is enabled,
        // a spelling evaluates to a set of syllables;
        // otherwise, it resembles exactly the syllable itself.
        SpellingAccessor accessor(prism.QuerySpelling(m.value));
        while (!accessor.exhausted()) {
          SyllableId syllable_id = accessor.syllable_id();
          SpellingProperties props = accessor.properties();
          if (props.type < kAbbreviation) {
            props.type = kCompletion;
            props.credibility += kCompletionPenalty;
            props.end_pos = end_pos;
            // add a syllable with properties to the edge's
            // spelling-to-syllable map
            spellings.insert({syllable_id, props});
          }
          accessor.Next();
        }
      }
      if (spellings.empty()) {
        DLOG(INFO) << "no completion could be made.";
        end_vertices.erase(end_pos);
      } else {
        DLOG(INFO) << "added to syllable graph, completion: [" << current_pos
                   << ", " << end_pos << ")";
        farthest = end_pos;
      }
    }
  }

  graph->input_length = input.length();
  graph->interpreted_length = farthest;
  DLOG(INFO) << "input length: " << graph->input_length;
  DLOG(INFO) << "syllabified length: " << graph->interpreted_length;

  Transpose(graph);

  size_t total_edges = 0;
  for (const auto& start : graph->edges) {
    for (const auto& end : start.second) {
      for (const auto& spelling : end.second) {
        ++total_edges;
        if (spelling.second.is_correction &&
            spelling.second.edit_kind != kEditNone) {
          ++graph->corr_edges;
          ++graph->corr_kind_edges[spelling.second.edit_kind];
        }
      }
    }
  }
  if (const char* stats_path = std::getenv("RIME_CORR_STATS")) {
    if (FILE* f = std::fopen(stats_path, "a")) {
      std::fprintf(f, "%zu\t%zu\t%zu\t%zu\t%d\t%zu\t%zu\t%zu\t%zu\t%zu\t%zu\n",
                   input.length(), graph->corr_states, total_edges,
                   graph->corr_edges, graph->corr_truncated ? 1 : 0,
                   graph->corr_dfs_visits,
                   graph->corr_kind_edges[kEditConfusion],
                   graph->corr_kind_edges[kEditNeighbor],
                   graph->corr_kind_edges[kEditTranspose],
                   graph->corr_kind_edges[kEditOmission],
                   graph->corr_kind_edges[kEditExtra]);
      std::fclose(f);
    }
  }

  return farthest;
}

void Syllabifier::CheckOverlappedSpellings(SyllableGraph* graph,
                                           size_t start,
                                           size_t end) {
  if (!graph || graph->edges.find(start) == graph->edges.end())
    return;
  // if "Z" = "YX", mark the vertex between Y and X an ambiguous syllable joint
  auto& y_end_vertices(graph->edges[start]);
  // enumerate Ys
  for (const auto& y : y_end_vertices) {
    size_t joint = y.first;
    if (joint >= end)
      break;
    // test X
    if (graph->edges.find(joint) == graph->edges.end())
      continue;
    auto& x_end_vertices(graph->edges[joint]);
    for (auto& x : x_end_vertices) {
      if (x.first < end)
        continue;
      if (x.first == end) {
        // discourage syllables at an ambiguous joint
        // bad cases include pinyin syllabification "niju'ede"
        for (auto& spelling : x.second) {
          // 這條邊（X）相對於起點構成歧義
          spelling.second.ambiguous_source_positions.insert(start);
        }
        graph->vertices[joint] = kAmbiguousSpelling;
        DLOG(INFO) << "ambiguous syllable joint at position " << joint << ".";
      }
      break;
    }
  }
}

void Syllabifier::Transpose(SyllableGraph* graph) {
  for (const auto& start : graph->edges) {
    auto& index(graph->indices[start.first]);
    for (const auto& end : boost::adaptors::reverse(start.second)) {
      for (const auto& spelling : end.second) {
        SyllableId syll_id = spelling.first;
        index[syll_id].push_back(&spelling.second);
      }
    }
  }
}

void Syllabifier::EnableCorrection(Corrector* corrector) {
  corrector_ = corrector;
}

double CorrectionSystematicCost() {
  return GetCorrCosts().systematic;
}

}  // namespace rime
