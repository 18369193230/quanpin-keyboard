//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2011-07-05 GONG Chen <chen.sst@gmail.com>
//
#include <cstdlib>
#include <filesystem>
#include <cmath>
#include <fstream>
#include <rime/algo/syllabifier.h>
#include <rime/common.h>
#include <rime/dict/dictionary.h>
#include <rime/resource.h>
#include <rime/schema.h>
#include <rime/service.h>
#include <rime/ticket.h>
#include <utility>

namespace rime {

extern string g_abbrev_prior_file;
double g_abbrev_prior_frac_pow = 4.0;
extern double g_abbrev_prior_frac_pow;

namespace dictionary {

struct Chunk {
  Table* table = nullptr;
  Code code;
  const table::Entry* entries = nullptr;
  size_t size = 0;
  size_t cursor = 0;
  string remaining_code;  // for predictive queries
  size_t matching_code_size = 0;
  double credibility = 0.0;
  double quality_len = 0.0;
  int corr_edits = 0;
  int corr_sig = 0;
  double corr_first_cost = 0.0;
  int abbrev_syllables = 0;
  double abbrev_prior_lambda = 0.0;
  mutable size_t cached_cursor = static_cast<size_t>(-1);
  mutable double cached_head_weight = 0.0;

  Chunk() = default;
  Chunk(Table* t,
        const Code& c,
        const table::Entry* e,
        size_t m,
        double cr = 0.0,
        double q = 0.0)
      : table(t),
        code(c),
        entries(e),
        size(1),
        cursor(0),
        matching_code_size(m),
        credibility(cr),
        quality_len(q) {}
  Chunk(Table* t, const TableAccessor& a, double cr = 0.0, double q = 0.0)
      : Chunk(t, a, string(), cr, q) {}
  Chunk(Table* t,
        const TableAccessor& a,
        const string& r,
        double cr = 0.0,
        double q = 0.0)
      : table(t),
        code(a.index_code()),
        entries(a.entry()),
        size(a.remaining()),
        cursor(0),
        remaining_code(r),
        matching_code_size(a.index_code().size()),
        credibility(cr),
        quality_len(q) {}

  bool is_exact_match() const { return matching_code_size == code.size(); }

  bool is_predictive_match() const { return matching_code_size < code.size(); }
};

struct QueryResult {
  vector<Chunk> chunks;
};

// Abbrev (jianpin) prior table: word -> prior log weight on the
// DictEntry raw-weight scale (log(weight / 1e8)).  Loaded once from
// translator/abbrev_prior_file (SetAbbrevPriorFile) or, for prototype
// sweeps, $RIME_ABBREV_PRIOR_FILE.
const hash_map<string, double>& abbrev_prior_table() {
  static hash_map<string, double> table;
  static bool loaded = false;
  if (!loaded) {
    loaded = true;
    const char* env = std::getenv("RIME_ABBREV_PRIOR_FILE");
    const string path = env ? env : g_abbrev_prior_file;
    if (!path.empty()) {
      std::ifstream in(path, std::ios::ate);
      if (in) {
        // ~16 bytes/line; reserve once instead of rehash-growing
        // (transient double bucket array) on first abbrev query.
        table.reserve(static_cast<size_t>(in.tellg()) / 12);
        in.seekg(0);
      }
      string word;
      double value;
      while (in >> word >> value)
        table[word] = value;
    }
  }
  return table;
}

const double kLog1e8 = 18.420680743952367;

// Head-entry weight with abbrev-prior reweighting.  Only candidates
// reached through abbreviation spellings move, scaled by the abbrev
// fraction of the word's syllables (mixed full/abbrev input moves
// proportionally less); exact parses keep dictionary weight.
double chunk_head_weight(const Chunk& c) {
  if (c.cached_cursor == c.cursor)
    return c.cached_head_weight;
  double raw = c.entries[c.cursor].weight - kLog1e8;
  if (c.abbrev_prior_lambda > 0 && c.abbrev_syllables > 0 &&
      !c.code.empty()) {
    const auto& table = abbrev_prior_table();
    auto it = table.find(c.table->GetEntryText(c.entries[c.cursor]));
    if (it != table.end()) {
      double frac = (double)c.abbrev_syllables / c.code.size();
      // Prior is a jianpin-intent ordering: full-abbrev parses get it
      // in full, mixed abbrev+exact input decays by frac^pow so exact
      // syllables keep dictionary ordering (pow via env for sweeps,
      // default 2).
      static const double kFracPow = [] {
        const char* env = std::getenv("RIME_ABBREV_PRIOR_FRAC_POW");
        return env ? std::atof(env) : g_abbrev_prior_frac_pow;
      }();
      raw += c.abbrev_prior_lambda * std::pow(frac, kFracPow) *
             (it->second - raw);
    }
  }
  c.cached_cursor = c.cursor;
  c.cached_head_weight = c.credibility + raw;
  return c.cached_head_weight;
}

bool compare_chunk_by_head_element(const Chunk& a, const Chunk& b) {
  if (!a.entries || a.cursor >= a.size)
    return false;
  if (!b.entries || b.cursor >= b.size)
    return true;
  if (a.is_exact_match() != b.is_exact_match())
    return a.is_exact_match() > b.is_exact_match();
  if (a.remaining_code.length() != b.remaining_code.length())
    return a.remaining_code.length() < b.remaining_code.length();
  return chunk_head_weight(a) > chunk_head_weight(b);  // by weight desc
}

struct CodeMatch {
  bool success;
  size_t depth;
  size_t end_pos;
  double credibility = 0.0;
  int edits = 0;
  int sig = 0;
  double first_cost = 0.0;
  int abbrev = 0;
};

// Extra-code syllables (beyond the 3-syllable table index) carry the
// same correction discipline as indexed ones: pending transposed char,
// edit budget, systematic discount, and credibility pricing.  Upstream
// ignored extra-code credibility entirely, which made a correction in
// the 4th+ syllable free.
CodeMatch match_extra_code(const table::Code* extra_code,
                           size_t depth,
                           const SyllableGraph& syll_graph,
                           size_t current_pos,
                           bool predict_word,
                           int edits = 0,
                           int sig = 0,
                           char pending = 0) {
  const CodeMatch kFailed{false, 0, 0, 0.0, edits, sig, 0.0};
  if (!extra_code || depth >= extra_code->size) {
    if (pending)
      return kFailed;  // word may not end with a pending char
    return {true, depth, current_pos, 0.0, edits, sig, 0.0};
  }
  if (current_pos >= syll_graph.interpreted_length) {
    if (predict_word && !pending)
      return {true, depth, syll_graph.interpreted_length, 0.0,
              edits, sig, 0.0};
    else
      return kFailed;
  }
  auto index = syll_graph.indices.find(current_pos);
  if (index == syll_graph.indices.end())
    return kFailed;
  SyllableId current_syll_id = extra_code->at[depth];
  auto spellings = index->second.find(current_syll_id);
  if (spellings == index->second.end())
    return kFailed;
  CodeMatch best_match = kFailed;
  for (const EdgeProperties* props : spellings->second) {
    if (props->pending_in != pending)
      continue;
    int new_edits = edits + (props->edit_counts ? 1 : 0);
    if (new_edits > kMaxCorrectionEdits)
      continue;
    if (edits == 1 && props->edit_counts && props->edit_sig != sig &&
        syll_graph.input_length < 12)
      continue;
    double credibility = props->credibility;
    if (edits >= 1 && props->edit_counts && props->edit_sig == sig &&
        props->edit_cost > CorrectionSystematicCost())
      credibility += props->edit_cost - CorrectionSystematicCost();
    int new_sig = edits == 0 && props->edit_counts ? props->edit_sig : sig;
    CodeMatch match = match_extra_code(extra_code, depth + 1, syll_graph,
                                       props->end_pos, predict_word,
                                       new_edits, new_sig,
                                       props->pending_out);
    if (!match.success)
      continue;
    match.credibility += credibility;
    match.abbrev += props->type == kAbbreviation ? 1 : 0;
    if (edits == 0 && props->edit_counts)
      match.first_cost = props->edit_cost;
    if (!best_match.success || match.end_pos > best_match.end_pos ||
        (match.end_pos == best_match.end_pos &&
         match.credibility > best_match.credibility))
      best_match = match;
  }
  return best_match;
}

}  // namespace dictionary

DictEntryIterator::DictEntryIterator()
    : query_result_(New<dictionary::QueryResult>()) {}

void DictEntryIterator::AddChunk(dictionary::Chunk&& chunk) {
  query_result_->chunks.push_back(std::move(chunk));
  entry_count_ += chunk.size;
}

DictEntryIterator DictEntryIterator::Clone() const {
  DictEntryIterator copy;
  copy.query_result_->chunks = query_result_->chunks;
  copy.chunk_index_ = chunk_index_;
  copy.entry_count_ = entry_count_;
  copy.filter_ = filter_;
  return copy;
}

void DictEntryIterator::TruncateChunks(size_t max_chunks) {
  auto& chunks = query_result_->chunks;
  if (max_chunks == 0 || chunk_index_ + max_chunks >= chunks.size())
    return;
  std::nth_element(chunks.begin() + chunk_index_,
                   chunks.begin() + chunk_index_ + max_chunks, chunks.end(),
                   dictionary::compare_chunk_by_head_element);
  chunks.resize(chunk_index_ + max_chunks);
  // nth_element scrambles order; EnrollEntries Peeks the head chunk
  // before its first Next() re-sorts, so restore best-first here.
  Sort();
  entry_count_ = 0;
  for (const auto& chunk : chunks)
    entry_count_ += chunk.size - chunk.cursor;
}

void DictEntryIterator::Sort() {
  auto& chunks = query_result_->chunks;
  // partial-sort remaining chunks, move best match to chunk_index_
  std::partial_sort(chunks.begin() + chunk_index_,
                    chunks.begin() + chunk_index_ + 1, chunks.end(),
                    dictionary::compare_chunk_by_head_element);
}

void DictEntryIterator::AddFilter(DictEntryFilter filter) {
  DictEntryFilterBinder::AddFilter(filter);
  // the introduced filter could invalidate the current or even all the
  // remaining entries
  while (!exhausted() && !filter_(Peek())) {
    entry_.reset();
    FindNextEntry();
  }
}

an<DictEntry> DictEntryIterator::Peek() {
  if (!entry_ && !exhausted()) {
    // get next entry from current chunk
    const auto& chunk = query_result_->chunks[chunk_index_];
    const auto& e = chunk.entries[chunk.cursor];
    DLOG(INFO) << "creating temporary dict entry '"
               << chunk.table->GetEntryText(e) << "'.";
    entry_ = New<DictEntry>();
    entry_->code = chunk.code;
    entry_->text = chunk.table->GetEntryText(e);
    entry_->weight = dictionary::chunk_head_weight(chunk);
    entry_->abbrev_syllables = chunk.abbrev_syllables;
    entry_->quality_len = chunk.quality_len;
    entry_->corr_edits = chunk.corr_edits;
    entry_->corr_sig = chunk.corr_sig;
    entry_->corr_first_cost = chunk.corr_first_cost;
    for (SyllableId id : chunk.code) {
      if (!entry_->intended_code.empty())
        entry_->intended_code += ' ';
      entry_->intended_code +=
          chunk.table->GetSyllableById(id);
    }
    if (!chunk.remaining_code.empty()) {
      entry_->comment = "~" + chunk.remaining_code;
      entry_->remaining_code_length = chunk.remaining_code.length();
    }
    if (chunk.is_predictive_match()) {
      entry_->matching_code_size = chunk.matching_code_size;
    }
  }
  return entry_;
}

bool DictEntryIterator::FindNextEntry() {
  if (exhausted()) {
    return false;
  }
  auto& chunk = query_result_->chunks[chunk_index_];
  if (++chunk.cursor >= chunk.size) {
    ++chunk_index_;
  }
  if (exhausted()) {
    return false;
  }
  // reorder chunks to move the one with the best entry to head
  Sort();
  return true;
}

bool DictEntryIterator::Next() {
  do {
    entry_.reset();
    if (!FindNextEntry()) {
      return false;
    }
  } while (filter_ && !filter_(Peek()));
  return true;
}

// Note: does not apply filters
bool DictEntryIterator::Skip(size_t num_entries) {
  while (num_entries > 0) {
    if (exhausted())
      return false;
    auto& chunk = query_result_->chunks[chunk_index_];
    if (chunk.cursor + num_entries < chunk.size) {
      chunk.cursor += num_entries;
      return true;
    }
    num_entries -= (chunk.size - chunk.cursor);
    ++chunk_index_;
  }
  return true;
}

bool DictEntryIterator::exhausted() const {
  return chunk_index_ >= query_result_->chunks.size();
}

// Dictionary members

Dictionary::Dictionary(string name,
                       vector<string> packs,
                       vector<of<Table>> tables,
                       an<Prism> prism)
    : name_(name),
      packs_(std::move(packs)),
      tables_(std::move(tables)),
      prism_(std::move(prism)) {}

Dictionary::~Dictionary() {
  // should not close shared table and prism objects
}

static void lookup_table(Table* table,
                         DictEntryCollector* collector,
                         const SyllableGraph& syllable_graph,
                         size_t start_pos,
                         bool predict_word,
                         double initial_credibility,
                         double abbrev_prior_lambda,
                         size_t max_table_pops,
                         size_t max_accessors_per_end,
                         bool exact_only) {
  TableQueryResult result;
  if (!table->Query(syllable_graph, start_pos, &result, max_table_pops,
                   max_accessors_per_end, exact_only)) {
    return;
  }
  // copy result
  for (auto& v : result) {
    size_t end_pos = v.first;
    for (TableAccessor& a : v.second) {
      double cr = initial_credibility + a.credibility();
      double q = a.quality_len();
      if (a.extra_code()) {
        do {
          dictionary::CodeMatch match = dictionary::match_extra_code(
              a.extra_code(), 0, syllable_graph, end_pos, predict_word,
              a.corr_edits, a.corr_sig, a.corr_pending);
          if (!match.success)
            continue;
          if (exact_only && match.edits > 0)
            continue;
          size_t matching_code_size = a.index_code().size() + match.depth;
          dictionary::Chunk chunk{table, a.code(), a.entry(),
                                  matching_code_size,
                                  cr + match.credibility, q};
          chunk.corr_edits = match.edits;
          chunk.corr_sig = match.sig;
          chunk.corr_first_cost =
              a.corr_edits ? a.corr_first_cost : match.first_cost;
          chunk.abbrev_syllables = a.abbrev_syllables + match.abbrev;
          chunk.abbrev_prior_lambda = abbrev_prior_lambda;
          (*collector)[match.end_pos].AddChunk(std::move(chunk));
        } while (a.Next());
      } else {
        dictionary::Chunk chunk{table, a, cr, q};
        chunk.corr_edits = a.corr_edits;
        chunk.corr_sig = a.corr_sig;
        chunk.corr_first_cost = a.corr_first_cost;
        chunk.abbrev_syllables = a.abbrev_syllables;
        chunk.abbrev_prior_lambda = abbrev_prior_lambda;
        (*collector)[end_pos].AddChunk(std::move(chunk));
      }
    }
  }
}

string g_abbrev_prior_file;

void SetAbbrevPriorFracPow(double pow) {
  g_abbrev_prior_frac_pow = pow;
}

void SetAbbrevPriorFile(const string& path) {
  if (g_abbrev_prior_file.empty())
    g_abbrev_prior_file = path;
}

an<DictEntryCollector> Dictionary::Lookup(const SyllableGraph& syllable_graph,
                                          size_t start_pos,
                                          const hash_set<string>* blacklist,
                                          bool predict_word,
                                          double initial_credibility,
                                          double abbrev_prior_lambda,
                                          size_t max_chunks_per_end,
                                          size_t max_table_pops,
                         size_t max_accessors_per_end) {
  if (!loaded())
    return nullptr;
  auto collector = New<DictEntryCollector>();
  for (size_t i = 0; i < tables_.size(); ++i) {
    const auto& table = tables_[i];
    if (!table->IsOpen())
      continue;
    // Primary table full correction walk; auxiliary packs
    // exact-only (see Table::Query).  Env kill-switch for
    // offline A/B.
    static const bool kAuxFullWalk =
        std::getenv("RIME_AUX_FULL_WALK") != nullptr;
    lookup_table(table.get(), collector.get(), syllable_graph, start_pos,
                 predict_word, initial_credibility, abbrev_prior_lambda,
                 max_table_pops, max_accessors_per_end,
                 i > 0 && !kAuxFullWalk);
  }
  if (collector->empty())
    return nullptr;
  // for each group of equal code length, sort it and filter words
  for (auto& v : *collector) {
    v.second.TruncateChunks(max_chunks_per_end);
    v.second.Sort();
    if (blacklist && !blacklist->empty()) {
      v.second.AddFilter([blacklist](an<DictEntry> entry) {
        return entry && !blacklist->count(entry->text);
      });
    }
  }
  return collector;
}

size_t Dictionary::LookupWords(DictEntryIterator* result,
                               const string& str_code,
                               bool predictive,
                               size_t expand_search_limit,
                               const hash_set<string>* blacklist) {
  DLOG(INFO) << "lookup: " << str_code;
  if (!loaded())
    return 0;
  vector<Prism::Match> keys;
  if (predictive) {
    prism_->ExpandSearch(str_code, &keys, expand_search_limit);
  } else {
    Prism::Match match{0, 0};
    if (prism_->GetValue(str_code, &match.value)) {
      keys.push_back(match);
    }
  }
  DLOG(INFO) << "found " << keys.size() << " matching keys thru the prism.";
  size_t code_length(str_code.length());
  for (auto& match : keys) {
    SpellingAccessor accessor(prism_->QuerySpelling(match.value));
    while (!accessor.exhausted()) {
      SyllableId syllable_id = accessor.syllable_id();
      SpellingType type = accessor.properties().type;
      accessor.Next();
      if (type > kNormalSpelling)
        continue;
      string remaining_code;
      if (match.length > code_length) {
        string syllable = primary_table()->GetSyllableById(syllable_id);
        if (syllable.length() > code_length)
          remaining_code = syllable.substr(code_length);
      }
      for (const auto& table : tables_) {
        if (!table->IsOpen())
          continue;
        TableAccessor a = table->QueryWords(syllable_id);
        if (!a.exhausted()) {
          DLOG(INFO) << "remaining code: " << remaining_code;
          result->AddChunk({table.get(), a, remaining_code});
        }
      }
    }
  }
  if (blacklist && !blacklist->empty()) {
    result->AddFilter([blacklist](an<DictEntry> entry) {
      return entry && !blacklist->count(entry->text);
    });
  }
  return keys.size();
}

bool Dictionary::Decode(const Code& code, vector<string>* result) {
  if (!result || tables_.empty())
    return false;
  result->clear();
  for (SyllableId c : code) {
    string s = primary_table()->GetSyllableById(c);
    if (s.empty())
      return false;
    result->push_back(s);
  }
  return true;
}

bool Dictionary::Exists() const {
  return std::filesystem::exists(prism_->file_path()) && !tables_.empty() &&
         std::filesystem::exists(tables_[0]->file_path());
}

bool Dictionary::Remove() {
  if (loaded())
    return false;
  prism_->Remove();
  for (const auto& table : tables_) {
    table->Remove();
  }
  return true;
}

bool Dictionary::Load() {
  LOG(INFO) << "loading dictionary '" << name_ << "'.";
  if (tables_.empty()) {
    LOG(ERROR) << "Cannot load dictionary '" << name_
               << "'; it contains no tables.";
    return false;
  }
  auto& primary_table = tables_[0];
  if (!primary_table || (!primary_table->IsOpen() && !primary_table->Load())) {
    LOG(ERROR) << "Error loading table for dictionary '" << name_ << "'.";
    return false;
  }
  if (!prism_ || (!prism_->IsOpen() && !prism_->Load())) {
    LOG(ERROR) << "Error loading prism for dictionary '" << name_ << "'.";
    return false;
  }
  // packs are optional
  for (int i = 1; i < tables_.size(); ++i) {
    const auto& table = tables_[i];
    if (!table->IsOpen() && table->Exists() && table->Load()) {
      LOG(INFO) << "loaded pack: " << packs_[i - 1];
    }
  }
  return true;
}

bool Dictionary::loaded() const {
  return !tables_.empty() && tables_[0]->IsOpen() && prism_ && prism_->IsOpen();
}

// DictionaryComponent members

static const ResourceType kPrismResourceType = {"prism", "", ".prism.bin"};

static const ResourceType kTableResourceType = {"table", "", ".table.bin"};

DictionaryComponent::DictionaryComponent()
    : prism_resource_resolver_(
          Service::instance().CreateDeployedResourceResolver(
              kPrismResourceType)),
      table_resource_resolver_(
          Service::instance().CreateDeployedResourceResolver(
              kTableResourceType)) {}

DictionaryComponent::~DictionaryComponent() {}

Dictionary* DictionaryComponent::Create(const Ticket& ticket) {
  if (!ticket.schema)
    return nullptr;
  Config* config = ticket.schema->config();
  string dict_name;
  if (!config->GetString(ticket.name_space + "/dictionary", &dict_name)) {
    LOG(ERROR) << ticket.name_space << "/dictionary not specified in schema '"
               << ticket.schema->schema_id() << "'.";
    return nullptr;
  }
  if (dict_name.empty()) {
    return nullptr;  // not requiring static dictionary
  }
  string prism_name;
  if (!config->GetString(ticket.name_space + "/prism", &prism_name)) {
    prism_name = dict_name;
  }
  vector<string> packs;
  if (auto pack_list = config->GetList(ticket.name_space + "/packs")) {
    for (const auto& item : *pack_list) {
      if (auto value = As<ConfigValue>(item)) {
        packs.push_back(value->str());
      }
    }
  }
  return Create(std::move(dict_name), std::move(prism_name), std::move(packs));
}

Dictionary* DictionaryComponent::Create(string dict_name,
                                        string prism_name,
                                        vector<string> packs) {
  // obtain prism and primary table objects
  auto primary_table = table_map_[dict_name].lock();
  if (!primary_table) {
    auto file_path = table_resource_resolver_->ResolvePath(dict_name);
    table_map_[dict_name] = primary_table = New<Table>(file_path);
  }
  auto prism = prism_map_[prism_name].lock();
  if (!prism) {
    auto file_path = prism_resource_resolver_->ResolvePath(prism_name);
    prism_map_[prism_name] = prism = New<Prism>(file_path);
  }
  vector<of<Table>> tables = {std::move(primary_table)};
  for (const auto& pack : packs) {
    auto table = table_map_[pack].lock();
    if (!table) {
      auto file_path = table_resource_resolver_->ResolvePath(pack);
      table_map_[pack] = table = New<Table>(file_path);
    }
    tables.push_back(std::move(table));
  }
  return new Dictionary(std::move(dict_name), std::move(packs),
                        std::move(tables), std::move(prism));
}

}  // namespace rime
