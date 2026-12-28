// Structured candidate query C API for the keyboard
// bridge (patch "candidate-query", the one non-upstream
// file besides platform trims; see PATCHES.md).
// librime itself is upstream 1.17.0 unmodified
// (2026-12-27 user decision: open-source original,
// fork correction edges/pricing removed). This shell
// only reads candidates out; it prices nothing.
//
// Swift owns the out array; this file fills up to
// capacity rows and mallocs text/intended_code,
// released by rime_free_candidates. Source codes:
// 0 word, 1 multi-component sentence. Menu order is
// upstream order, exported as-is.
//
// Implementation rides the librime session API:
// one cached session per schema, set_input, then the
// composition menu's genuine candidates are read
// structurally (Phrase/Sentence DictEntry: weight is
// the nat logScore -- word prior + grammar + learning
// + upstream spelling credibility). intended_code is
// the entry's syllable sequence spelled through the
// table syllabary (upstream Table::GetSyllableById),
// or the userdb key for user-dict entries.
// The user data dir arrives via RIME_USER_DIR, set by
// the bridge from the App Group container before the
// first call (the C contract carries no path).
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include <rime_api.h>
#include <rime/candidate.h>
#include <rime/commit_history.h>
#include <rime/context.h>
#include <rime/menu.h>
#include <rime/registry.h>
#include <rime/service.h>
#include <rime/dict/reverse_lookup_dictionary.h>
#include <rime/dict/table.h>
#include <rime/dict/user_dictionary.h>
#include <rime/gear/translator_commons.h>

namespace fs = std::filesystem;
using namespace rime;

struct RimeCandidateC {
  const char* text;
  const char* intended_code;
  int32_t consumed;
  int32_t source;
  int32_t low_evidence;
  int32_t learn_pinned;
  double log_score;
  double coverage;
  double learn_in_score;
};

namespace {

std::mutex g_mutex;
bool g_initialized = false;
std::string g_user_dir;
std::string g_deploy_stamp;
std::string g_dict_version = "unknown";
std::map<std::string, SessionId> g_sessions;
std::map<std::string, an<ReverseDb>> g_reverse;
std::map<std::string, an<Table>> g_tables;

const char* DictName(const std::string& schema) {
  return schema == "wanxiang_ziranma" ? "wanxiang_sp"
                                      : "wanxiang_qp";
}

std::string UserDir() {
  const char* env = std::getenv("RIME_USER_DIR");
  return env ? env : "";
}

bool FileExists(const fs::path& p) {
  std::error_code ec;
  return fs::exists(p, ec);
}

// Stamp over everything deploy() reacts to: schema
// text (fuzzy switches live there), deployed bins,
// grammar. Unchanged stamp = deploy is a no-op and
// rime_deploy reports 0 so the bridge does not bump
// its generation on every keyboard appear.
std::string DeployStamp(const std::string& dir) {
  std::string stamp;
  std::error_code ec;
  for (const auto& entry :
       fs::recursive_directory_iterator(dir, ec)) {
    if (!entry.is_regular_file(ec)) continue;
    const std::string name =
        entry.path().filename().string();
    const bool relevant =
        name.size() > 5 &&
        (name.substr(name.size() - 5) == ".yaml" ||
         name.substr(name.size() - 4) == ".bin" ||
         name.substr(name.size() - 5) == ".gram");
    if (!relevant) continue;
    // userdb leveldb files churn on every learn;
    // they are not deploy inputs.
    if (entry.path().string().find(".userdb") !=
        std::string::npos)
      continue;
    stamp += entry.path().string();
    stamp += ':';
    stamp += std::to_string(
        static_cast<long long>(entry.file_size(ec)));
    stamp += ':';
    stamp += std::to_string(static_cast<long long>(
        entry.last_write_time(ec)
            .time_since_epoch()
            .count()));
    stamp += ';';
  }
  return stamp;
}

void ReadDictVersion(const std::string& dir) {
  for (const char* schema :
       {"wanxiang_quanpin", "wanxiang_ziranma"}) {
    for (const std::string& base :
         {dir, dir + "/build"}) {
      std::ifstream in(base + "/" + schema +
                       ".schema.yaml");
      if (!in) continue;
      std::string line;
      bool in_schema = false;
      while (std::getline(in, line)) {
        if (line.rfind("schema:", 0) == 0)
          in_schema = true;
        else if (in_schema &&
                 line.rfind("  version:", 0) == 0) {
          std::string v = line.substr(10);
          const size_t b = v.find_first_not_of(" \"'");
          const size_t e = v.find_last_not_of(" \"'\r");
          if (b != std::string::npos && e >= b) {
            g_dict_version = v.substr(b, e - b + 1);
            return;
          }
        } else if (in_schema && !line.empty() &&
                   line[0] != ' ' && line[0] != '#') {
          break;
        }
      }
    }
  }
}

bool EnsureInit() {
  const std::string dir = UserDir();
  if (dir.empty()) return false;
  if (g_initialized && dir == g_user_dir) return true;
  if (g_initialized) {
    // Dir moved (container resolution changed):
    // sessions hold the old paths; drop them. The
    // deployer traits are re-set below.
    for (auto& kv : g_sessions)
      rime_get_api()->destroy_session(kv.second);
    g_sessions.clear();
    g_reverse.clear();
    g_tables.clear();
    g_deploy_stamp.clear();
  }
  std::error_code ec;
  fs::create_directories(dir + "/build", ec);
  RIME_STRUCT(RimeTraits, traits);
  traits.shared_data_dir = dir.c_str();
  traits.user_data_dir = dir.c_str();
  traits.prebuilt_data_dir = (dir + "/build").c_str();
  traits.staging_dir = (dir + "/build").c_str();
  traits.distribution_name = "Shuangpin";
  traits.distribution_code_name = "shuangpin";
  traits.distribution_version = "1.0";
  traits.app_name = "rime.shuangpin";
  traits.min_log_level = 3;
  // Keep the strings alive across setup/initialize:
  // traits points into these locals only for the
  // call duration, which is all setup copies from.
  const std::string build = dir + "/build";
  traits.prebuilt_data_dir = build.c_str();
  traits.staging_dir = build.c_str();
  RimeApi* api = rime_get_api();
  api->setup(&traits);
  if (!g_initialized) api->initialize(&traits);
  g_user_dir = dir;
  g_initialized = true;
  ReadDictVersion(dir);
  return true;
}

SessionId SessionFor(const std::string& schema) {
  auto it = g_sessions.find(schema);
  if (it != g_sessions.end()) return it->second;
  RimeApi* api = rime_get_api();
  SessionId id = api->create_session();
  if (!id) return 0;
  if (!api->select_schema(id, schema.c_str())) {
    api->destroy_session(id);
    return 0;
  }
  g_sessions[schema] = id;
  return id;
}

void DropSessions() {
  for (auto& kv : g_sessions)
    rime_get_api()->destroy_session(kv.second);
  g_sessions.clear();
}

ReverseDb* ReverseFor(const std::string& schema) {
  const std::string dict = DictName(schema);
  auto it = g_reverse.find(dict);
  if (it != g_reverse.end()) return it->second.get();
  auto db = New<ReverseDb>(
      fs::path(g_user_dir) / "build" /
      (dict + ".reverse.bin"));
  if (!db->Load()) return nullptr;
  g_reverse[dict] = db;
  return db.get();
}

// Reverse codes for a word. The reverse bin
// carries single-char stems only: for one character
// the result is its readings, space-separated, each
// a one-syllable code. (Multi-char words resolve
// per character in ResolveWordCode.)
std::vector<std::vector<std::string>> ReverseCodes(
    const std::string& schema, const std::string& text) {
  std::vector<std::vector<std::string>> codes;
  ReverseDb* db = ReverseFor(schema);
  if (!db) return codes;
  std::string result;
  if (!db->Lookup(text, &result)) return codes;
  std::string cur;
  auto flush = [&] {
    if (!cur.empty()) codes.push_back({cur});
    cur.clear();
  };
  for (char c : result) {
    if (c == ' ' || c == '\t' || c == '\n') flush();
    else cur += c;
  }
  flush();
  return codes;
}

// Strip tone marks to the toneless spelling the
// typed code uses (ü stays ü; caller maps to v).
std::string Toneless(const std::string& syllable) {
  // UTF-8 precomposed tone vowels -> base letter.
  static const std::map<std::string, char> kTone = {
      {"ā", 'a'}, {"á", 'a'}, {"ǎ", 'a'}, {"à", 'a'},
      {"ē", 'e'}, {"é", 'e'}, {"ě", 'e'}, {"è", 'e'},
      {"ī", 'i'}, {"í", 'i'}, {"ǐ", 'i'}, {"ì", 'i'},
      {"ō", 'o'}, {"ó", 'o'}, {"ǒ", 'o'}, {"ò", 'o'},
      {"ū", 'u'}, {"ú", 'u'}, {"ǔ", 'u'}, {"ù", 'u'},
      {"ǖ", 'v'}, {"ǘ", 'v'}, {"ǚ", 'v'}, {"ǜ", 'v'},
      {"ü", 'v'},
  };
  std::string out;
  for (size_t i = 0; i < syllable.size();) {
    bool matched = false;
    for (size_t len = 3; len >= 2; --len) {
      if (i + len > syllable.size()) continue;
      auto it = kTone.find(syllable.substr(i, len));
      if (it != kTone.end()) {
        out += it->second;
        i += len;
        matched = true;
        break;
      }
    }
    if (!matched) out += syllable[i++];
  }
  return out;
}

std::string Join(const std::vector<std::string>& parts,
                 const char* sep) {
  std::string out;
  for (size_t i = 0; i < parts.size(); ++i) {
    if (i) out += sep;
    out += parts[i];
  }
  return out;
}

// Split UTF-8 text into characters.
std::vector<std::string> Utf8Chars(const std::string& text) {
  std::vector<std::string> chars;
  for (size_t i = 0; i < text.size();) {
    size_t len = 1;
    const unsigned char c = text[i];
    if ((c & 0xF0) == 0xF0) len = 4;
    else if ((c & 0xE0) == 0xE0) len = 3;
    else if ((c & 0xC0) == 0xC0) len = 2;
    chars.push_back(text.substr(i, len));
    i += len;
  }
  return chars;
}

// Tonal reading for a word from the single-char
// reverse table (the reverse bin carries stems
// only, no multi-char words). With a toneless
// constraint each character must match its syllable;
// without one the first listed reading wins.
std::string ResolveWordCode(
    const std::string& schema, const std::string& text,
    const std::vector<std::string>& want_toneless) {
  const auto chars = Utf8Chars(text);
  if (!want_toneless.empty() &&
      want_toneless.size() != chars.size())
    return "";
  std::vector<std::string> picked;
  for (size_t i = 0; i < chars.size(); ++i) {
    std::string choice;
    for (const auto& code : ReverseCodes(schema, chars[i])) {
      if (code.size() != 1) continue;
      if (want_toneless.empty() ||
          Toneless(code[0]) == want_toneless[i]) {
        choice = code[0];
        break;
      }
    }
    if (choice.empty()) return "";
    picked.push_back(choice);
  }
  return Join(picked, " ");
}

Table* TableFor(const std::string& schema) {
  const std::string dict = DictName(schema);
  auto it = g_tables.find(dict);
  if (it != g_tables.end()) return it->second.get();
  auto table = New<Table>(
      fs::path(g_user_dir) / "build" /
      (dict + ".table.bin"));
  if (!table->Load()) return nullptr;
  g_tables[dict] = table;
  return table.get();
}

// Intended syllable sequence for one entry: userdb
// key when the entry came from the user dictionary,
// else its syllable ids spelled via the syllabary.
std::string EntryCode(const std::string& schema,
                      const DictEntry& entry) {
  std::string code = entry.custom_code;
  while (!code.empty() && code.back() == ' ')
    code.pop_back();
  if (!code.empty()) return code;
  Table* table = TableFor(schema);
  if (!table) return "";
  std::vector<std::string> parts;
  for (int id : entry.code) {
    std::string syllable = table->GetSyllableById(id);
    if (syllable.empty()) return "";
    parts.push_back(syllable);
  }
  return Join(parts, " ");
}

char* Dup(const std::string& s) {
  char* p = static_cast<char*>(std::malloc(s.size() + 1));
  if (p) std::memcpy(p, s.c_str(), s.size() + 1);
  return p;
}

// Feed input into the schema session; returns the
// session or 0. Caller holds g_mutex.
SessionId Feed(const std::string& schema,
               const std::string& input,
               const std::string& preceding) {
  if (!EnsureInit()) return 0;
  SessionId id = SessionFor(schema);
  if (!id) return 0;
  RimeApi* api = rime_get_api();
  api->clear_composition(id);
  if (!preceding.empty()) {
    if (auto session = Service::instance().GetSession(id)) {
      auto& history = session->context()->commit_history();
      history.clear();
      history.Push(CommitRecord("thru", preceding));
    }
  }
  api->set_input(id, input.c_str());
  return id;
}

// Sentence score on the phrase scale. Poet weight
// is a sum over components of (word prior +
// grammar Query), and Query carries a constant
// penalty per component (wanxiang recipe:
// collocation -10 / non-collocation -20), while a
// phrase candidate exports its single word prior
// with no grammar term. Exported raw, a sentence
// sits tens of nats below a same-span word on the
// Swift merge scale, so score-priced lanes (cloud
// gate, English split, phrase pin) would misjudge
// it. Refund the collocation constant per
// component and average: average word prior +
// average collocation evidence, comparable to a
// phrase logScore in the same consumed group.
// Poet-internal weight and menu order are
// unchanged; this only rescales the exported
// number, never the upstream ranking.
double SentenceExportScore(double poet_weight,
                           size_t components) {
  if (components <= 1) return poet_weight;
  const double kGrammarConstant = 10.0;
  return (poet_weight +
          kGrammarConstant * components) /
         components;
}

}  // namespace

extern "C" {

int32_t rime_query_candidates(const char* schema_c,
                              const char* input_c,
                              const char* preceding_c,
                              int32_t limit,
                              int32_t full_set,
                              int32_t fuzzy_mask,
                              RimeCandidateC* out,
                              int32_t capacity) {
  (void)fuzzy_mask;  // fuzzy lives in schema text
  if (!schema_c || !input_c || !out || capacity <= 0)
    return 0;
  std::lock_guard<std::mutex> lock(g_mutex);
  const std::string schema = schema_c;
  const std::string input = input_c;
  SessionId id = Feed(schema, input,
                      preceding_c ? preceding_c : "");
  if (!id) return 0;
  auto session = Service::instance().GetSession(id);
  if (!session) return 0;
  Context* ctx = session->context();
  if (!ctx || ctx->composition().empty()) return 0;
  Segment& seg = ctx->composition().back();
  if (!seg.menu) return 0;
  const int32_t want =
      std::min({limit, capacity, full_set ? 1600 : 80});
  seg.menu->Prepare(want);
  int32_t count = 0;
  std::set<std::string> seen;
  for (int32_t i = 0; count < want; ++i) {
    an<Candidate> cand = seg.menu->GetCandidateAt(i);
    if (!cand) break;
    auto genuine = Candidate::GetGenuineCandidate(cand);
    if (!genuine) continue;
    const std::string& text = genuine->text();
    if (text.empty()) continue;
    const int32_t consumed = static_cast<int32_t>(
        genuine->end() - genuine->start());
    if (consumed <= 0) continue;
    // Menu order is the ranking; dedup same text at
    // same consumed (uniquifier usually did), keep
    // partial/full twins of one text.
    if (!seen.insert(text + '\x01' +
                     std::to_string(consumed))
             .second)
      continue;
    RimeCandidateC row{};
    row.text = Dup(text);
    row.consumed = consumed;
    row.coverage =
        input.empty()
            ? 0
            : static_cast<double>(consumed) / input.size();
    if (auto* phrase =
            dynamic_cast<Phrase*>(genuine.get())) {
      const DictEntry& entry = phrase->entry();
      row.log_score = entry.weight;
      int commits = entry.commit_count;
      if (auto* sentence =
              dynamic_cast<Sentence*>(genuine.get())) {
        for (const DictEntry& part :
             sentence->components())
          commits = std::max(commits, part.commit_count);
        if (sentence->components().size() > 1) {
          row.source = 1;
          row.log_score = SentenceExportScore(
              entry.weight,
              sentence->components().size());
        }
      }
      // Learning contribution estimate: user-dict
      // entries carry commit_count; the dee dynamics
      // weight is ~log(commits) scale. Exported for
      // rerank deduction, not re-added anywhere.
      if (commits > 0) {
        row.learn_in_score = std::log1p(commits);
        row.learn_pinned = commits >= 3 ? 1 : 0;
      }
      // On the exported scale: a sentence's raw
      // poet weight is always below -14, which
      // marked every exact sentence low-evidence.
      row.low_evidence = row.log_score < -14.0 ? 1 : 0;
      std::string intended = EntryCode(schema, entry);
      if (auto* sentence =
              dynamic_cast<Sentence*>(genuine.get())) {
        intended.clear();
        for (const DictEntry& part :
             sentence->components()) {
          if (!intended.empty()) intended += ' ';
          intended += EntryCode(schema, part);
        }
      }
      if (intended.empty())
        intended = ResolveWordCode(schema, text, {});
      row.intended_code = Dup(intended);
    } else {
      // Non-phrase lane (punct/echo): quality is
      // exp(weight)-scale; log it back.
      const double q = genuine->quality();
      row.log_score = q > 0 ? std::log(q) : -20.0;
      row.low_evidence = 1;
      row.intended_code = Dup("");
    }
    out[count++] = row;
  }
  return count;
}

void rime_free_candidates(RimeCandidateC* out,
                          int32_t count) {
  if (!out) return;
  for (int32_t i = 0; i < count; ++i) {
    std::free(const_cast<char*>(out[i].text));
    std::free(const_cast<char*>(out[i].intended_code));
    out[i].text = nullptr;
    out[i].intended_code = nullptr;
  }
}

void rime_learn(const char* schema_c,
                const char* intended_code_c,
                const char* text_c,
                const char* preceding_c) {
  (void)preceding_c;  // bigram stays in Engine store
  if (!intended_code_c || !text_c || !*text_c) return;
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!EnsureInit()) return;
  const std::string schema =
      schema_c ? schema_c : "wanxiang_ziranma";
  std::string code = intended_code_c;
  const bool tonal =
      code.find(' ') != std::string::npos ||
      code.find_first_not_of(
          "abcdefghijklmnopqrstuvwxyz") !=
          std::string::npos;
  if (!tonal) {
    // Typed-code fallback (composing picks, learned
    // phrases): resolve the intended reading from
    // the dictionary; unresolvable picks are not
    // learned into userdb (Engine phrase store
    // still has them).
    std::string resolved;
    if (SessionId id = Feed(schema, code, "")) {
      if (auto session =
              Service::instance().GetSession(id)) {
        Context* ctx = session->context();
        if (ctx && !ctx->composition().empty()) {
          Segment& seg = ctx->composition().back();
          if (seg.menu) {
            seg.menu->Prepare(80);
            for (int i = 0;; ++i) {
              an<Candidate> cand =
                  seg.menu->GetCandidateAt(i);
              if (!cand) break;
              auto genuine =
                  Candidate::GetGenuineCandidate(cand);
              if (!genuine || genuine->text() != text_c)
                continue;
              if (auto* phrase = dynamic_cast<Phrase*>(
                      genuine.get()))
                resolved = EntryCode(schema, phrase->entry());
              break;
            }
          }
        }
      }
    }
    if (resolved.empty())
      resolved = ResolveWordCode(schema, text_c, {});
    if (resolved.empty()) return;
    code = resolved;
  }
  UserDictionaryComponent component;
  the<UserDictionary> user_dict(component.Create(
      DictName(schema), "userdb"));
  if (!user_dict || !user_dict->Load()) return;
  DictEntry entry;
  entry.text = text_c;
  entry.custom_code = code + " ";
  user_dict->UpdateEntry(entry, 1);
}

void rime_forget(const char* text_c) {
  if (!text_c || !*text_c) return;
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!EnsureInit()) return;
  for (const char* schema :
       {"wanxiang_quanpin", "wanxiang_ziranma"}) {
    const std::string code =
        ResolveWordCode(schema, text_c, {});
    if (code.empty()) continue;
    UserDictionaryComponent component;
    the<UserDictionary> user_dict(component.Create(
        DictName(schema), "userdb"));
    if (!user_dict || !user_dict->Load()) continue;
    DictEntry entry;
    entry.text = text_c;
    entry.custom_code = code + " ";
    user_dict->UpdateEntry(entry, -1);
  }
}

void rime_trim_memory() {
  std::lock_guard<std::mutex> lock(g_mutex);
  DropSessions();
  g_reverse.clear();
  g_tables.clear();
}

void rime_sync_userdb() {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!EnsureInit()) return;
  // Learning-migration snapshots (ENGINE-DESIGN §5)
  // land as <dict>.userdb.txt in the rime dir;
  // restore is a max-merge, then the snapshot is
  // retired so a later sync cannot resurrect
  // entries the user forgot since.
  for (const char* dict : {"wanxiang_qp", "wanxiang_sp"}) {
    const fs::path snapshot =
        fs::path(g_user_dir) /
        (std::string(dict) + ".userdb.txt");
    if (!FileExists(snapshot)) continue;
    UserDictionaryComponent component;
    the<UserDictionary> user_dict(
        component.Create(dict, "userdb"));
    if (!user_dict || !user_dict->Load()) continue;
    // Restore through the Db snapshot path.
    auto* db_component = UserDb::Require("userdb");
    if (!db_component) continue;
    the<Db> db(db_component->Create(dict));
    if (db && db->Restore(snapshot)) {
      std::error_code ec;
      fs::rename(snapshot,
                 snapshot.string() + ".imported", ec);
    }
  }
}

int32_t rime_deploy() {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!EnsureInit()) return 0;
  const std::string stamp = DeployStamp(g_user_dir);
  if (stamp == g_deploy_stamp) return 0;
  // Schema/table/grammar changed under the sessions:
  // drop them, run maintenance (prism compile from
  // schema algebra; missing .gram is inert -- the
  // grammar component simply has no model and poet
  // falls back, never a crash), record the stamp
  // after, since deploy writes build/*.yaml.
  DropSessions();
  g_reverse.clear();
  g_tables.clear();
  RimeApi* api = rime_get_api();
  api->start_maintenance(true);
  api->join_maintenance_thread();
  g_deploy_stamp = DeployStamp(g_user_dir);
  ReadDictVersion(g_user_dir);
  return 1;
}

int32_t rime_has_dictionary() {
  std::lock_guard<std::mutex> lock(g_mutex);
  const std::string dir = UserDir();
  if (dir.empty()) return 0;
  for (const char* schema :
       {"wanxiang_quanpin", "wanxiang_ziranma"}) {
    if (!FileExists(fs::path(dir) /
                    (std::string(schema) +
                     ".schema.yaml")))
      return 0;
  }
  for (const char* dict : {"wanxiang_qp", "wanxiang_sp"}) {
    if (!FileExists(fs::path(dir) / "build" /
                    (std::string(dict) + ".table.bin")))
      return 0;
  }
  return 1;
}

int32_t rime_preedit(const char* schema_c,
                     const char* input_c, char* out,
                     int32_t capacity) {
  if (!schema_c || !input_c || !out || capacity <= 1)
    return 0;
  std::lock_guard<std::mutex> lock(g_mutex);
  SessionId id = Feed(schema_c, input_c, "");
  if (!id) return 0;
  RIME_STRUCT(RimeContext, ctx);
  if (!rime_get_api()->get_context(id, &ctx)) return 0;
  std::string text =
      ctx.composition.preedit ? ctx.composition.preedit
                              : "";
  rime_get_api()->free_context(&ctx);
  // Normalise delimiters to single spaces; the
  // bridge segmenter expects syllables joined by
  // spaces with no other marks.
  std::string clean;
  for (char c : text) {
    if (c == '\'' || c == '`') continue;
    if (c == ' ' &&
        (clean.empty() || clean.back() == ' '))
      continue;
    clean += c;
  }
  while (!clean.empty() && clean.back() == ' ')
    clean.pop_back();
  if (clean.empty()) return 0;
  std::snprintf(out, capacity, "%s", clean.c_str());
  return 1;
}

int32_t rime_sentence_aligns(const char* schema_c,
                             const char* sentence_c,
                             const char* input_c) {
  if (!schema_c || !sentence_c || !input_c) return 0;
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!EnsureInit()) return 0;
  const std::string schema = schema_c;
  const std::string sentence = sentence_c;
  const std::string input = input_c;
  // Split sentence into UTF-8 characters; each must
  // read as the next input syllable. Quanpin: DP
  // over toneless syllable options. Ziranma: input
  // pairs decode to syllables first (natural code),
  // then the same per-character check.
  const std::vector<std::string> chars =
      Utf8Chars(sentence);
  std::vector<std::set<std::string>> options;
  for (const auto& ch : chars) {
    std::set<std::string> readings;
    for (const auto& code : ReverseCodes(schema, ch))
      if (code.size() == 1)
        readings.insert(Toneless(code[0]));
    if (readings.empty()) return 0;
    options.push_back(readings);
  }
  if (schema == "wanxiang_ziranma") {
    if (input.size() != chars.size() * 2) return 0;
    // Decode pairs via candidate intended codes is
    // overkill; compare through the reverse of the
    // typed pair: a pair aligns when some reading
    // of the character is a syllable the pair can
    // spell -- checked by querying the pair and
    // seeing the character among full-consumed
    // candidates. Simpler and schema-true.
    for (size_t i = 0; i < chars.size(); ++i) {
      const std::string pair = input.substr(i * 2, 2);
      SessionId id = Feed(schema, pair, "");
      if (!id) return 0;
      auto session = Service::instance().GetSession(id);
      if (!session) return 0;
      Context* ctx = session->context();
      if (!ctx || ctx->composition().empty()) return 0;
      Segment& seg = ctx->composition().back();
      if (!seg.menu) return 0;
      seg.menu->Prepare(200);
      bool found = false;
      for (int j = 0;; ++j) {
        an<Candidate> cand = seg.menu->GetCandidateAt(j);
        if (!cand) break;
        auto genuine = Candidate::GetGenuineCandidate(cand);
        if (genuine && genuine->text() == chars[i] &&
            genuine->end() - genuine->start() == 2) {
          found = true;
          break;
        }
      }
      if (!found) return 0;
    }
    return 1;
  }
  // Quanpin DP.
  std::vector<char> reach(input.size() + 1, 0);
  reach[0] = 1;
  for (size_t i = 0; i < chars.size(); ++i) {
    std::vector<char> next(input.size() + 1, 0);
    for (size_t pos = 0; pos <= input.size(); ++pos) {
      if (!reach[pos]) continue;
      for (const auto& reading : options[i]) {
        if (input.compare(pos, reading.size(),
                          reading) == 0)
          next[pos + reading.size()] = 1;
      }
    }
    reach = next;
  }
  return reach[input.size()] ? 1 : 0;
}

const char* rime_engine_version() {
  static const std::string version =
      rime_get_api()->get_version();
  return version.c_str();
}

const char* rime_dict_version() {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_initialized) ReadDictVersion(g_user_dir);
  return g_dict_version.c_str();
}

// Grammar (octagram) actually loaded, not merely
// present in the archive: the component registers
// only when LoadModules loads the grammar module,
// which silently no-ops if grammar_module.o was
// dead-stripped (see rime_declare_module_
// dependencies). The bridge publishes this in the
// PerfLog gram line after every deploy so a copied
// log distinguishes module-missing from .gram-
// missing instead of printing gram: n/a forever.
// No EnsureInit here: before first deploy the
// honest answer is 0, and the bridge only asks
// after deploy.
int32_t rime_grammar_registered() {
  std::lock_guard<std::mutex> lock(g_mutex);
  return Registry::instance().Find("grammar") != nullptr
             ? 1
             : 0;
}

// Extra internal export for the learning migration
// ReadingResolver and word-existence gate: resolve
// a word's tonal reading, optionally constrained to
// toneless syllables (space-joined, may be empty).
// Writes space-joined tonal syllables to out.
int32_t rime_resolve_reading(const char* word_c,
                             const char* toneless_c,
                             char* out, int32_t capacity) {
  if (!word_c || !out || capacity <= 1) return 0;
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!EnsureInit()) return 0;
  std::vector<std::string> want;
  if (toneless_c && *toneless_c) {
    std::string cur;
    for (const char* p = toneless_c;; ++p) {
      if (*p == ' ' || *p == '\0') {
        if (!cur.empty()) want.push_back(cur);
        cur.clear();
        if (!*p) break;
      } else {
        cur += *p;
      }
    }
  }
  // Tone choice among homophone readings comes
  // from the candidate the typed code actually
  // ranks (hǎo, not the reverse table's first
  // hào); per-char reverse is the fallback.
  std::string code;
  if (!want.empty()) {
    std::string flat;
    for (const auto& w : want) flat += w;
    if (SessionId id =
            Feed("wanxiang_quanpin", flat, "")) {
      if (auto session =
              Service::instance().GetSession(id)) {
        Context* ctx = session->context();
        if (ctx && !ctx->composition().empty()) {
          Segment& seg = ctx->composition().back();
          if (seg.menu) {
            seg.menu->Prepare(80);
            for (int i = 0;; ++i) {
              an<Candidate> cand =
                  seg.menu->GetCandidateAt(i);
              if (!cand) break;
              auto genuine =
                  Candidate::GetGenuineCandidate(cand);
              if (!genuine ||
                  genuine->text() != word_c)
                continue;
              if (auto* phrase = dynamic_cast<Phrase*>(
                      genuine.get()))
                code = EntryCode("wanxiang_quanpin",
                                   phrase->entry());
              break;
            }
          }
        }
      }
    }
  }
  if (code.empty())
    code = ResolveWordCode("wanxiang_quanpin", word_c, want);
  if (code.empty())
    code = ResolveWordCode("wanxiang_ziranma", word_c, want);
  if (code.empty()) return 0;
  std::snprintf(out, capacity, "%s", code.c_str());
  return 1;
}

}  // extern "C"
