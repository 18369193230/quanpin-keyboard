//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2011-07-02 GONG Chen <chen.sst@gmail.com>
//
#include <cfloat>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <queue>
#include <utility>
#include <rime/common.h>
#include <rime/algo/syllabifier.h>
#include <rime/dict/table.h>

namespace rime {

const char kTableFormatLatest[] = "Rime::Table/4.0";
const int kTableFormatLowestCompatible = 4.0;

const char kTableFormatPrefix[] = "Rime::Table/";
const size_t kTableFormatPrefixLen = sizeof(kTableFormatPrefix) - 1;

TableAccessor::TableAccessor(const Code& index_code,
                             const List<table::Entry>* list,
                             double credibility,
                             double quality_len)
    : index_code_(index_code),
      entries_(list->at.get()),
      size_(list->size),
      credibility_(credibility),
      quality_len_(quality_len) {}

TableAccessor::TableAccessor(const Code& index_code,
                             const Array<table::Entry>* array,
                             double credibility,
                             double quality_len)
    : index_code_(index_code),
      entries_(array->at),
      size_(array->size),
      credibility_(credibility),
      quality_len_(quality_len) {}

TableAccessor::TableAccessor(const Code& index_code,
                             const table::TailIndex* code_map,
                             double credibility,
                             double quality_len)
    : index_code_(index_code),
      long_entries_(code_map->at),
      size_(code_map->size),
      credibility_(credibility),
      quality_len_(quality_len) {}

bool TableAccessor::exhausted() const {
  if (entries_ || long_entries_) {
    return !(size_ - cursor_);
  }
  return true;
}

size_t TableAccessor::remaining() const {
  if (entries_ || long_entries_) {
    return size_ - cursor_;
  }
  return 0;
}

const table::Entry* TableAccessor::entry() const {
  if (exhausted())
    return NULL;
  if (entries_)
    return &entries_[cursor_];
  else
    return &long_entries_[cursor_].entry;
}

const table::Code* TableAccessor::extra_code() const {
  if (!long_entries_ || cursor_ >= size_)
    return NULL;
  return &long_entries_[cursor_].extra_code;
}

Code TableAccessor::code() const {
  auto extra = extra_code();
  if (!extra) {
    return index_code();
  }
  Code code(index_code());
  for (auto p = extra->begin(); p != extra->end(); ++p) {
    code.push_back(*p);
  }
  return code;
}

bool TableAccessor::Next() {
  if (exhausted())
    return false;
  ++cursor_;
  return !exhausted();
}

bool TableQuery::Advance(SyllableId syllable_id,
                         double credibility,
                         double quality_len,
                         size_t last_pos) {
  if (!Walk(syllable_id)) {
    return false;
  }
  credibility_[level_] = credibility_sum() + credibility;
  quality_len_[level_] = quality_len_sum() + quality_len;
  last_pos_[level_] = last_pos;
  index_ids_[level_] = syllable_id;
  ++level_;
  return true;
}

bool TableQuery::Backdate() {
  if (level_ == 0)
    return false;
  --level_;
  return true;
}

void TableQuery::Reset() {
  level_ = 0;
}

inline static bool node_less(const table::TrunkIndexNode& a,
                             const table::TrunkIndexNode& b) {
  return a.key < b.key;
}

static table::TrunkIndexNode* find_node(table::TrunkIndexNode* first,
                                        table::TrunkIndexNode* last,
                                        const SyllableId& key) {
  table::TrunkIndexNode target;
  target.key = key;
  auto it = std::lower_bound(first, last, target, node_less);
  return it == last || key < it->key ? last : it;
}

bool TableQuery::Walk(SyllableId syllable_id) {
  if (level_ == 0) {
    if (!lv1_index_ || syllable_id < 0 ||
        syllable_id >= static_cast<SyllableId>(lv1_index_->size))
      return false;
    auto node = &lv1_index_->at[syllable_id];
    if (!node->next_level)
      return false;
    lv2_index_ = &node->next_level->trunk();
  } else if (level_ == 1) {
    if (!lv2_index_)
      return false;
    auto node = find_node(lv2_index_->begin(), lv2_index_->end(), syllable_id);
    if (node == lv2_index_->end())
      return false;
    if (!node->next_level)
      return false;
    lv3_index_ = &node->next_level->trunk();
  } else if (level_ == 2) {
    if (!lv3_index_)
      return false;
    auto node = find_node(lv3_index_->begin(), lv3_index_->end(), syllable_id);
    if (node == lv3_index_->end())
      return false;
    if (!node->next_level)
      return false;
    lv4_index_ = &node->next_level->tail();
  } else {
    return false;
  }
  return true;
}

inline static Code add_syllable(Code code, SyllableId syllable_id) {
  code.push_back(syllable_id);
  return code;
}

TableAccessor TableQuery::Access(SyllableId syllable_id,
                                 double credibility,
                                 double quality_len) const {
  credibility += credibility_sum();
  quality_len += quality_len_sum();
  if (level_ == 0) {
    if (!lv1_index_ || syllable_id < 0 ||
        syllable_id >= static_cast<SyllableId>(lv1_index_->size))
      return TableAccessor();
    auto node = &lv1_index_->at[syllable_id];
    return TableAccessor(add_syllable(index_code(), syllable_id), &node->entries,
                         credibility, quality_len);
  } else if (level_ == 1 || level_ == 2) {
    auto index = (level_ == 1) ? lv2_index_ : lv3_index_;
    if (!index)
      return TableAccessor();
    auto node = find_node(index->begin(), index->end(), syllable_id);
    if (node == index->end())
      return TableAccessor();
    return TableAccessor(add_syllable(index_code(), syllable_id), &node->entries,
                         credibility, quality_len);
  } else if (level_ == 3) {
    if (!lv4_index_)
      return TableAccessor();
    return TableAccessor(index_code(), lv4_index_, credibility, quality_len);
  }
  return TableAccessor();
}

// string Table::GetString_v1(const table::StringType& x) {
//  return x.str().c_str();
// }

// bool Table::AddString_v1(const string& src, table::StringType* dest,
//                          double /*weight*/) {
//   return CopyString(src, &dest->str());
// }

string Table::GetString(const table::StringType& x) {
  return string_table_->GetString(x.str_id());
}

bool Table::AddString(const string& src,
                      table::StringType* dest,
                      double weight) {
  string_table_builder_->Add(src, weight, &dest->str_id());
  return true;
}

bool Table::OnBuildStart() {
  string_table_builder_.reset(new StringTableBuilder);
  return true;
}

bool Table::OnBuildFinish() {
  string_table_builder_->Build();
  // saving string table image
  size_t image_size = string_table_builder_->BinarySize();
  char* image = Allocate<char>(image_size);
  if (!image) {
    LOG(ERROR) << "Error creating string table image.";
    return false;
  }
  string_table_builder_->Dump(image, image_size);
  metadata_->string_table = image;
  metadata_->string_table_size = image_size;
  return true;
}

bool Table::OnLoad() {
  string_table_.reset(new StringTable(metadata_->string_table.get(),
                                      metadata_->string_table_size));
  return true;
}

Table::Table(const path& file_path) : MappedFile(file_path) {}

Table::~Table() {}

bool Table::Load() {
  LOG(INFO) << "loading table file: " << file_path();

  if (IsOpen())
    Close();

  if (!OpenReadOnly()) {
    LOG(ERROR) << "Error opening table file '" << file_path() << "'.";
    return false;
  }

  metadata_ = Find<table::Metadata>(0);
  if (!metadata_) {
    LOG(ERROR) << "metadata not found.";
    Close();
    return false;
  }
  if (strncmp(metadata_->format, kTableFormatPrefix, kTableFormatPrefixLen)) {
    LOG(ERROR) << "invalid metadata.";
    Close();
    return false;
  }
  double format_version = atof(&metadata_->format[kTableFormatPrefixLen]);
  if (format_version < kTableFormatLowestCompatible - DBL_EPSILON) {
    LOG(ERROR) << "table format version " << format_version
               << " is no longer supported. please upgrade to version "
               << kTableFormatLatest;
    return false;
  }

  syllabary_ = metadata_->syllabary.get();
  if (!syllabary_) {
    LOG(ERROR) << "syllabary not found.";
    Close();
    return false;
  }
  index_ = metadata_->index.get();
  if (!index_) {
    LOG(ERROR) << "table index not found.";
    Close();
    return false;
  }

  return OnLoad();
}

bool Table::Save() {
  LOG(INFO) << "saving table file: " << file_path();

  if (!index_) {
    LOG(ERROR) << "the table has not been constructed!";
    return false;
  }

  return ShrinkToFit();
}

uint32_t Table::dict_file_checksum() const {
  return metadata_ ? metadata_->dict_file_checksum : 0;
}

bool Table::Build(const Syllabary& syllabary,
                  const Vocabulary& vocabulary,
                  size_t num_entries,
                  uint32_t dict_file_checksum) {
  const size_t kReservedSize = 4096;
  size_t num_syllables = syllabary.size();
  size_t estimated_file_size =
      kReservedSize + 32 * num_syllables + 64 * num_entries;
  LOG(INFO) << "building table.";
  LOG(INFO) << "num syllables: " << num_syllables;
  LOG(INFO) << "num entries: " << num_entries;
  LOG(INFO) << "estimated file size: " << estimated_file_size;
  if (!Create(estimated_file_size)) {
    LOG(ERROR) << "Error creating table file '" << file_path() << "'.";
    return false;
  }

  LOG(INFO) << "creating metadata.";
  metadata_ = Allocate<table::Metadata>();
  if (!metadata_) {
    LOG(ERROR) << "Error creating metadata in file '" << file_path() << "'.";
    return false;
  }
  metadata_->dict_file_checksum = dict_file_checksum;
  metadata_->num_syllables = num_syllables;
  metadata_->num_entries = num_entries;

  if (!OnBuildStart()) {
    return false;
  }

  LOG(INFO) << "creating syllabary.";
  syllabary_ = CreateArray<table::StringType>(num_syllables);
  if (!syllabary_) {
    LOG(ERROR) << "Error creating syllabary.";
    return false;
  } else {
    size_t i = 0;
    for (const string& syllable : syllabary) {
      AddString(syllable, &syllabary_->at[i++], 0.0);
    }
  }
  metadata_->syllabary = syllabary_;

  LOG(INFO) << "creating table index.";
  index_ = BuildIndex(vocabulary, num_syllables);
  if (!index_) {
    LOG(ERROR) << "Error creating table index.";
    return false;
  }
  metadata_->index = index_;

  if (!OnBuildFinish()) {
    return false;
  }

  // at last, complete the metadata
  std::strncpy(metadata_->format, kTableFormatLatest,
               table::Metadata::kFormatMaxLength);
  return true;
}

table::Index* Table::BuildIndex(const Vocabulary& vocabulary,
                                size_t num_syllables) {
  return reinterpret_cast<table::Index*>(
      BuildHeadIndex(vocabulary, num_syllables));
}

table::HeadIndex* Table::BuildHeadIndex(const Vocabulary& vocabulary,
                                        size_t num_syllables) {
  auto index = CreateArray<table::HeadIndexNode>(num_syllables);
  if (!index) {
    return NULL;
  }
  for (const auto& v : vocabulary) {
    int syllable_id = v.first;
    auto& node(index->at[syllable_id]);
    const auto& entries(v.second.entries);
    if (!BuildEntryList(entries, &node.entries)) {
      return NULL;
    }
    if (v.second.next_level) {
      Code code;
      code.push_back(syllable_id);
      auto next_level_index = BuildTrunkIndex(code, *v.second.next_level);
      if (!next_level_index) {
        return NULL;
      }
      node.next_level = reinterpret_cast<table::PhraseIndex*>(next_level_index);
    }
  }
  return index;
}

table::TrunkIndex* Table::BuildTrunkIndex(const Code& prefix,
                                          const Vocabulary& vocabulary) {
  auto index = CreateArray<table::TrunkIndexNode>(vocabulary.size());
  if (!index) {
    return NULL;
  }
  size_t count = 0;
  for (const auto& v : vocabulary) {
    int syllable_id = v.first;
    auto& node(index->at[count++]);
    node.key = syllable_id;
    const auto& entries(v.second.entries);
    if (!BuildEntryList(entries, &node.entries)) {
      return NULL;
    }
    if (v.second.next_level) {
      Code code(prefix);
      code.push_back(syllable_id);
      if (code.size() < Code::kIndexCodeMaxLength) {
        auto next_level_index = BuildTrunkIndex(code, *v.second.next_level);
        if (!next_level_index) {
          return NULL;
        }
        node.next_level =
            reinterpret_cast<table::PhraseIndex*>(next_level_index);
      } else {
        auto tail_index = BuildTailIndex(code, *v.second.next_level);
        if (!tail_index) {
          return NULL;
        }
        node.next_level = reinterpret_cast<table::PhraseIndex*>(tail_index);
      }
    }
  }
  return index;
}

table::TailIndex* Table::BuildTailIndex(const Code& prefix,
                                        const Vocabulary& vocabulary) {
  if (vocabulary.find(-1) == vocabulary.end()) {
    return NULL;
  }
  const auto& page(vocabulary.find(-1)->second);
  DLOG(INFO) << "page size: " << page.entries.size();
  auto index = CreateArray<table::LongEntry>(page.entries.size());
  if (!index) {
    return NULL;
  }
  size_t count = 0;
  for (const auto& src : page.entries) {
    DLOG(INFO) << "count: " << count;
    DLOG(INFO) << "entry: " << src->text;
    auto& dest(index->at[count++]);
    size_t extra_code_length = src->code.size() - Code::kIndexCodeMaxLength;
    DLOG(INFO) << "extra code length: " << extra_code_length;
    dest.extra_code.size = extra_code_length;
    dest.extra_code.at = Allocate<SyllableId>(extra_code_length);
    if (!dest.extra_code.at) {
      LOG(ERROR) << "Error creating code sequence; file size: " << file_size();
      return NULL;
    }
    std::copy(src->code.begin() + Code::kIndexCodeMaxLength, src->code.end(),
              dest.extra_code.begin());
    BuildEntry(*src, &dest.entry);
  }
  return index;
}

Array<table::Entry>* Table::BuildEntryArray(const ShortDictEntryList& entries) {
  auto array = CreateArray<table::Entry>(entries.size());
  if (!array) {
    return NULL;
  }
  for (size_t i = 0; i < entries.size(); ++i) {
    if (!BuildEntry(*entries[i], &array->at[i])) {
      return NULL;
    }
  }
  return array;
}

bool Table::BuildEntryList(const ShortDictEntryList& src,
                           List<table::Entry>* dest) {
  if (!dest)
    return false;
  dest->size = src.size();
  dest->at = Allocate<table::Entry>(src.size());
  if (!dest->at) {
    LOG(ERROR) << "Error creating table entries; file size: " << file_size();
    return false;
  }
  size_t i = 0;
  for (auto d = src.begin(); d != src.end(); ++d, ++i) {
    if (!BuildEntry(**d, &dest->at[i]))
      return false;
  }
  return true;
}

bool Table::BuildEntry(const ShortDictEntry& dict_entry, table::Entry* entry) {
  if (!entry)
    return false;
  if (!AddString(dict_entry.text, &entry->text, dict_entry.weight)) {
    LOG(ERROR) << "Error creating table entry '" << dict_entry.text
               << "'; file size: " << file_size();
    return false;
  }
  entry->weight = static_cast<table::Weight>(dict_entry.weight);
  return true;
}

bool Table::GetSyllabary(Syllabary* result) {
  if (!result || !syllabary_)
    return false;
  for (size_t i = 0; i < syllabary_->size; ++i) {
    result->insert(GetSyllableById(static_cast<SyllableId>(i)));
  }
  return true;
}
string Table::GetSyllableById(SyllableId syllable_id) {
  if (!syllabary_ || syllable_id < 0 ||
      syllable_id >= static_cast<SyllableId>(syllabary_->size))
    return string();
  return GetString(syllabary_->at[syllable_id]);
}

TableAccessor Table::QueryWords(SyllableId syllable_id) {
  TableQuery query(index_);
  return query.Access(syllable_id);
}

TableAccessor Table::QueryPhrases(const Code& code) {
  if (code.empty())
    return TableAccessor();
  TableQuery query(index_);
  for (size_t i = 0; i < Code::kIndexCodeMaxLength; ++i) {
    if (code.size() == i + 1)
      return query.Access(code[i]);
    if (!query.Advance(code[i]))
      return TableAccessor();
  }
  return query.Access(-1);
}

// log(0.05) ≈ -3.0
const double kPenaltyForAmbiguousSyllable = -2.995732274;

bool Table::Query(const SyllableGraph& syll_graph,
                  size_t start_pos,
                  TableQueryResult* result,
                  size_t max_pops,
                  size_t max_accessors_per_end,
                  bool exact_only) {
  if (!result || !index_ || start_pos >= syll_graph.interpreted_length)
    return false;
  result->clear();
  // Correction budget state travels with the table query: edits used,
  // first edit's signature (systematic-repeat discount), and a pending
  // transposed char that the next syllable must start with.
  struct QueryState {
    size_t pos;
    TableQuery query;
    int edits = 0;
    int sig = 0;
    char pending = 0;
    double first_cost = 0.0;
    int abbrev = 0;
  };
  // Same syllable sequence reached via different edges (exact / abbrev /
  // correction) is one state; keep the best credibility seen.  Without
  // this, correction edges multiply identical table walks.  The key is
  // packed into two words: building a string key per pop heap-allocated
  // on every state (key length exceeds SSO), feeding allocator
  // fragmentation on long correction graphs.
  struct VisitedKey {
    uint64_t hi = 0;
    uint64_t lo = 0;
    bool operator==(const VisitedKey& other) const {
      return hi == other.hi && lo == other.lo;
    }
  };
  struct VisitedKeyHash {
    size_t operator()(const VisitedKey& key) const {
      uint64_t h = key.hi * 0x9e3779b97f4a7c15ULL;
      h ^= key.lo + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
      return static_cast<size_t>(h);
    }
  };
  boost::unordered_map<VisitedKey, double, VisitedKeyHash> visited;
  visited.reserve(1024);
  // Best-first by path credibility with a deterministic pop cap:
  // exact/abbrev paths are explored before correction paths, and the
  // cap bounds worst-case table walks on long correction graphs
  // (hard limit, not a timeout, so results are reproducible).
  struct QueryStateLess {
    bool operator()(const QueryState& a, const QueryState& b) const {
      double ca = a.query.credibility_sum();
      double cb = b.query.credibility_sum();
      if (ca != cb)
        return ca < cb;
      return a.pos > b.pos;
    }
  };
  const size_t kMaxTableQueryPops = max_pops;
  // Beam margin pruning (fork): correction paths compete with the
  // exact parse on one log scale, but exploring every correction
  // spelling at full width is what made odd-length compute slow
  // and filled the candidate head with corrections (12/16 on
  // device).  Staged like fcitx libime: exact paths are explored
  // first (best-first by credibility), then a correction state /
  // accessor survives only within a margin of the best exact head
  // score at the same end position -- wide enough for the context
  // rerank (bounded model swing ~2.8 nat) to still let context
  // decide exact vs correction, narrow enough to cut the tail
  // that could never win.  No exact accessor at that end (true
  // typo, no legal parse) means no pruning there.  Margin fitted
  // offline on merge/rank/injection sets; env overrides for sweeps.
  static const double kCorrMargin = [] {
    const char* env = std::getenv("RIME_CORR_MARGIN");
    return env ? std::atof(env) : 6.0;
  }();
  static const bool kCorrPruneOff =
      std::getenv("RIME_CORR_NO_PRUNE") != nullptr;
  // Optimistic raw entry weight for state upper bounds
  // (entry->weight scale; observed heads top out ~14).
  static const double kOptimisticWeight = [] {
    const char* env = std::getenv("RIME_CORR_OPT_WEIGHT");
    return env ? std::atof(env) : 15.0;
  }();
  map<size_t, double> best_exact_by_end;
  // Per-end accessor top-k by head score (credibility + head entry
  // weight): accessors past the cap would only become chunks that
  // enrollment/menu order never reaches, but each still costs a
  // chunk (and, for extra-code accessors, a match per long entry)
  // in Dictionary::Lookup.  0 = unlimited.
  map<size_t, pair<double, size_t>> accessor_min;  // end -> (score, idx)
  auto accessor_score = [](const TableAccessor& accessor) {
    const table::Entry* entry = accessor.entry();
    return accessor.credibility() + (entry ? entry->weight : -1e30);
  };
  auto push_accessor = [&](size_t end_pos, const TableAccessor& accessor) {
    if (!kCorrPruneOff && accessor.corr_edits == 0 &&
        accessor.abbrev_syllables == 0) {
      double score = accessor_score(accessor);
      auto it = best_exact_by_end.find(end_pos);
      if (it == best_exact_by_end.end() || score > it->second)
        best_exact_by_end[end_pos] = score;
    }
    auto& accessors = (*result)[end_pos];
    if (max_accessors_per_end == 0 ||
        accessors.size() < max_accessors_per_end) {
      accessors.push_back(accessor);
      return;
    }
    double score = accessor_score(accessor);
    auto it = accessor_min.find(end_pos);
    if (it == accessor_min.end()) {
      size_t min_idx = 0;
      double min_score = accessor_score(accessors[0]);
      for (size_t i = 1; i < accessors.size(); ++i) {
        double s = accessor_score(accessors[i]);
        if (s < min_score) {
          min_score = s;
          min_idx = i;
        }
      }
      it = accessor_min.emplace(end_pos, pair<double, size_t>{min_score,
                                                              min_idx})
               .first;
    }
    if (score <= it->second.first)
      return;
    accessors[it->second.second] = accessor;
    accessor_min.erase(it);  // rescan lazily on next overflow push
  };
  std::priority_queue<QueryState, vector<QueryState>, QueryStateLess> q;
  q.push(QueryState{start_pos, TableQuery(index_)});
  size_t pops = 0;
  while (!q.empty()) {
    if (++pops > kMaxTableQueryPops)
      break;
    QueryState state = q.top();
    q.pop();
    size_t current_pos = state.pos;
    TableQuery query(state.query);
    {
      // Pack pos/edits/abbrev/pending/sig/index-code (<=3 syllables,
      // 21 bits each; syllable ids are table indices far below 2^21).
      VisitedKey key;
      const size_t index_code_size = query.level();
      key.hi = static_cast<uint64_t>(current_pos & 0xffff) |
               (static_cast<uint64_t>(state.edits) << 16) |
               (static_cast<uint64_t>(state.abbrev > 0 ? 1 : 0) << 18) |
               (static_cast<uint64_t>(
                    static_cast<unsigned char>(state.pending))
                << 19) |
               (static_cast<uint64_t>(
                    static_cast<uint32_t>(state.sig))
                << 27) |
               (static_cast<uint64_t>(index_code_size) << 51);
      if (index_code_size > 0)
        key.lo |= static_cast<uint64_t>(query.index_id(0) + 1);
      if (index_code_size > 1)
        key.lo |= static_cast<uint64_t>(query.index_id(1) + 1) << 21;
      if (index_code_size > 2)
        key.lo |= static_cast<uint64_t>(query.index_id(2) + 1) << 42;
      double credibility = query.credibility_sum();
      auto it = visited.find(key);
      if (it != visited.end() && it->second >= credibility - 1e-9)
        continue;
      visited[key] = credibility;
    }
    if (!kCorrPruneOff && state.edits > 0) {
      // Upper bound for any completion of this correction state
      // vs the best exact head at the full interpreted length.
      auto it = best_exact_by_end.find(syll_graph.interpreted_length);
      if (it != best_exact_by_end.end() &&
          query.credibility_sum() + kOptimisticWeight <
              it->second - kCorrMargin)
        continue;
    }
    auto index = syll_graph.indices.find(current_pos);
    if (index == syll_graph.indices.end()) {
      continue;
    }
    if (query.level() == Code::kIndexCodeMaxLength) {
      TableAccessor accessor(query.Access(-1));
      if (!accessor.exhausted()) {
        accessor.corr_edits = state.edits;
        accessor.corr_sig = state.sig;
        accessor.corr_pending = state.pending;
        accessor.abbrev_syllables = state.abbrev;
        accessor.corr_first_cost = state.first_cost;
        push_accessor(current_pos, accessor);
      }
      continue;
    }
    for (const auto& spellings : index->second) {
      SyllableId syll_id = spellings.first;
      for (auto props : spellings.second) {
        if (props->pending_in != state.pending)
          continue;
        // Auxiliary pack tables walk exact/abbrev/fuzzy edges
        // only (staged correction): the correction graph walk is
        // graph-sized, not table-sized, so running it per pack
        // multiplied compute by the pack count (device p95
        // 23.9 -> 37.3ms when the classification pack mounted).
        // Correction generation stays on the primary table;
        // pack words compete exact, context rerank decides.
        if (exact_only && props->edit_counts)
          continue;
        int new_edits = state.edits + (props->edit_counts ? 1 : 0);
        if (new_edits > kMaxCorrectionEdits)
          continue;
        if (state.edits == 1 && props->edit_counts &&
            props->edit_sig != state.sig &&
            syll_graph.input_length < 12)
          continue;  // second independent edit only in long input
        size_t end_pos = props->end_pos;

        double penalty = 0.0;
        if (false) {
          size_t last_pos = query.last_pos();
          if (props->ambiguous_source_positions.count(last_pos)) {
            penalty = kPenaltyForAmbiguousSyllable;
            DLOG(INFO) << "conditional penalty applied: ambiguous path ["
                       << last_pos << ", " << end_pos << ")";
          }
        }
        double next_credibility = props->credibility + penalty;
        if (state.edits >= 1 && props->edit_counts &&
            props->edit_sig == state.sig &&
            props->edit_cost > CorrectionSystematicCost()) {
          // Systematic repeat of the same edit: priced at the
          // systematic cost instead of the full edit cost.
          next_credibility +=
              props->edit_cost - CorrectionSystematicCost();
        }
        int new_sig = state.edits == 0 && props->edit_counts
                          ? props->edit_sig
                          : state.sig;
        double new_first_cost =
            state.edits == 0 && props->edit_counts ? props->edit_cost
                                                   : state.first_cost;

        // 全碼匹配長度積分
        bool is_normal_spelling = props->type == kNormalSpelling;
        double delta_quality_len =
            (is_normal_spelling ? 1.0 : 0.0) * (end_pos - current_pos);
        TableAccessor accessor =
            query.Access(syll_id, next_credibility, delta_quality_len);
        // A word may not end with a pending transposed char; it must
        // continue into the syllable that char starts.
        if (!accessor.exhausted() && !props->pending_out) {
          accessor.corr_edits = new_edits;
          accessor.corr_sig = new_sig;
          accessor.corr_first_cost = new_first_cost;
          accessor.abbrev_syllables =
              state.abbrev + (props->type == kAbbreviation ? 1 : 0);
          push_accessor(end_pos, accessor);
        }
        if (end_pos < syll_graph.interpreted_length &&
            query.Advance(syll_id, next_credibility, delta_quality_len,
                          current_pos)) {
          q.push(QueryState{end_pos, query, new_edits, new_sig,
                            props->pending_out, new_first_cost,
                            state.abbrev +
                                (props->type == kAbbreviation ? 1 : 0)});
          query.Backdate();
        }
      }
    }
  }
  if (!kCorrPruneOff) {
    // Deterministic share cut, independent of discovery order:
    // correction accessors beyond the margin of the best exact
    // head at the same end never become chunks.  Exact/abbrev
    // accessors and ends without an exact head are untouched.
    for (auto& v : *result) {
      auto it = best_exact_by_end.find(v.first);
      if (it == best_exact_by_end.end())
        continue;
      double floor_score = it->second - kCorrMargin;
      auto& accessors = v.second;
      accessors.erase(
          std::remove_if(accessors.begin(), accessors.end(),
                         [&](const TableAccessor& a) {
                           return a.corr_edits > 0 &&
                                  accessor_score(a) < floor_score;
                         }),
          accessors.end());
    }
  }
  return !result->empty();
}

string Table::GetEntryText(const table::Entry& entry) {
  return GetString(entry.text);
}

}  // namespace rime
