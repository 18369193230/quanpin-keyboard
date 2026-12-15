#!/usr/bin/env python3
"""Offline eval for the quanpin (full pinyin) engine.

Mirrors Keyboard/QuanpinEngine.swift lane for lane against
the unified dictionary (build it first:
tools/build_unified_dict.py).
The Swift engine additionally merges learned-word boosts;
everything else -- syllable table, segmentation, lanes,
score offsets, beam -- is the same logic and constants, so
a case passing here is the engine's ranking, not a mock.

Usage: eval_quanpin.py [path/to/unified_dict.db]
Exit code 0 only when every case passes.
"""
import os
import sqlite3
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DB = os.path.join(ROOT, "Keyboard", "unified_dict.db")

# Complete legal syllable table (412 syllables; the same
# inventory the rime-ice 8105 single-char set uses).
SYLLABLES = set(
    "a ai an ang ao ba bai ban bang bao bei ben beng bi bian biao bie bin "
    "bing bo bu ca cai can cang cao ce cen ceng cha chai chan chang chao "
    "che chen cheng chi chong chou chu chua chuai chuan chuang chui chun "
    "chuo ci cong cou cu cuan cui cun cuo da dai dan dang dao de dei den "
    "deng di dia dian diao die ding diu dong dou du duan dui dun duo e ei "
    "en eng er fa fan fang fei fen feng fiao fo fou fu ga gai gan gang "
    "gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo ha "
    "hai han hang hao he hei hen heng hong hou hu hua huai huan huang "
    "hui hun huo ji jia jian jiang jiao jie jin jing jiong jiu ju juan "
    "jue jun ka kai kan kang kao ke kei ken keng kong kou ku kua kuai "
    "kuan kuang kui kun kuo la lai lan lang lao le lei leng li lia lian "
    "liang liao lie lin ling liu lo long lou lu luan lun luo lv lve ma "
    "mai man mang mao me mei men meng mi mian miao mie min ming miu mo "
    "mou mu na nai nan nang nao ne nei nen neng ni nian niang niao nie "
    "nin ning niu nong nou nu nuan nuo nv nve o ou pa pai pan pang pao "
    "pei pen peng pi pian piao pie pin ping po pou pu qi qia qian qiang "
    "qiao qie qin qing qiong qiu qu quan que qun ran rang rao re ren "
    "reng ri rong rou ru rua ruan rui run ruo sa sai san sang sao se sen "
    "seng sha shai shan shang shao she shei shen sheng shi shou shu shua "
    "shuai shuan shuang shui shun shuo si song sou su suan sui sun suo "
    "ta tai tan tang tao te tei teng ti tian tiao tie ting tong tou tu "
    "tuan tui tun tuo wa wai wan wang wei wen weng wo wu xi xia xian "
    "xiang xiao xie xin xing xiong xiu xu xuan xue xun ya yan yang yao ye "
    "yi yin ying yo yong you yu yuan yue yun za zai zan zang zao ze zei "
    "zen zeng zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong "
    "zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan "
    "zui zun zuo".split()
)
# Letters that can stand alone as a syllable initial in
# jianpin / mixed input (zh/ch/sh collapse to z/c/s).
INITIAL_LETTERS = set("bcdfghjklmnpqrstwxyz")
# Every proper prefix of a syllable, for the unfinished-tail lane.
SYLLABLE_PREFIXES = {
    s[:i] for s in SYLLABLES for i in range(1, len(s))
}

# Lane score offsets (same constants as QuanpinEngine.swift).
OFF_INITIALS = -450
OFF_MIXED = -250
OFF_TAIL = -800
OFF_SINGLE_INITIAL = -2200
OFF_PREFIX = -1300
BEAM_WORD_PENALTY = 2400
# Single-char dictionary scores run far hotter than word
# scores (8105 weights); uncapped, beam prefers splitting
# every syllable into common characters (ni hao -> ni ha o).
# Cap per-edge score and penalise single-char edges so
# real words win; zero-initial syllables (a/o/e) mid-buffer
# are almost always a mis-split, penalised further.
BEAM_EDGE_CAP = 5200
BEAM_SINGLE_PENALTY = 0
BEAM_ZERO_INITIAL_PENALTY = -1000
# A multi-syllable exact reading (xi an = 西安) must stay
# visible next to the single-syllable reading (xian = 先)
# without burying it: 600 since the wordfreq rescore
# spread word scores out (1200 put 西安 over 先).
EXACT_MULTI_BONUS = 600


class QuanpinEngine:
    def __init__(self, db_path):
        self.db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        self.query_cache = {}
        self.edge_cache = {}

    # ---- dictionary queries (all indexed, all LIMITed) ----

    def by_pinyin(self, pinyin, limit):
        if len(self.query_cache) > 2048:
            self.query_cache.clear()
        key = ("p", pinyin, limit)
        if key not in self.query_cache:
            self.query_cache[key] = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE pinyin = ? ORDER BY score DESC LIMIT ?",
                (pinyin, limit),
            ).fetchall()
        return self.query_cache[key]

    def by_initials(self, initials, limit):
        key = ("i", initials, limit)
        if key not in self.query_cache:
            self.query_cache[key] = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE initials = ? ORDER BY score DESC LIMIT ?",
                (initials, limit),
            ).fetchall()
        return self.query_cache[key]

    def by_pinyin_prefix(self, prefix, limit):
        key = ("x", prefix, limit)
        if key not in self.query_cache:
            self.query_cache[key] = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE pinyin >= ? AND pinyin < ? "
                "ORDER BY score DESC LIMIT ?",
                (prefix, prefix + "\ufffd", limit),
            ).fetchall()
        return self.query_cache[key]

    # ---- segmentation ----

    def segmentations(self, buf, max_syllables=8, cap=32):
        """All ways to split buf into legal syllables,
        fewest syllables first (xian -> [xian], [xi, an])."""
        out = []

        def walk(pos, acc):
            if len(out) >= cap * 4 or len(acc) > max_syllables:
                return
            if pos == len(buf):
                if acc:
                    out.append(list(acc))
                return
            for length in range(min(6, len(buf) - pos), 0, -1):
                syl = buf[pos:pos + length]
                if syl in SYLLABLES:
                    acc.append(syl)
                    walk(pos + length, acc)
                    acc.pop()

        walk(0, [])
        out.sort(key=lambda s: (len(s), [-len(x) for x in s]))
        return out[:cap]

    def tokenizations(self, buf, max_tokens=6, cap=96):
        """Splits into tokens, each a full syllable or a bare
        initial (1 letter, or zh/ch/sh). Returns
        [(token, is_full_syllable), ...] lists, most
        full-syllable-heavy first."""
        out = []

        def walk(pos, acc):
            if len(out) >= cap * 4 or len(acc) > max_tokens:
                return
            if pos == len(buf):
                if acc:
                    out.append(list(acc))
                return
            for length in range(min(6, len(buf) - pos), 0, -1):
                tok = buf[pos:pos + length]
                if tok in SYLLABLES:
                    acc.append((tok, True))
                    walk(pos + length, acc)
                    acc.pop()
            if buf[pos:pos + 2] in ("zh", "ch", "sh"):
                acc.append((buf[pos:pos + 2], False))
                walk(pos + 2, acc)
                acc.pop()
            if buf[pos] in INITIAL_LETTERS:
                acc.append((buf[pos], False))
                walk(pos + 1, acc)
                acc.pop()

        walk(0, [])
        out.sort(key=lambda t: (
            -sum(1 for _, full in t if full), len(t)))
        return out[:cap]

    # ---- word matching for one typed span ----

    def mixed_words(self, tokens, limit):
        """Words whose syllables match a mixed token list:
        full tokens equal the syllable, initial tokens match
        its first letter(s). Fetched by the initials key,
        filtered per syllable -- no transcoding anywhere."""
        initials = "".join(tok[0] for tok, _ in tokens)
        rows = self.by_initials(initials, 300)
        out = []
        for pinyin, word, score in rows:
            syllables = pinyin.split()
            if len(syllables) != len(tokens):
                continue
            ok = True
            for (tok, full), syl in zip(tokens, syllables):
                if full:
                    if syl != tok:
                        ok = False
                        break
                elif not syl.startswith(tok):
                    ok = False
                    break
            if ok:
                out.append((word, score, len(syllables)))
                if len(out) >= limit:
                    break
        return out

    def span_words(self, span, for_beam=False, allow_initials=True):
        """Dictionary words matching exactly this typed span,
        as (word, adjusted_score, syllable_count). Lanes:
        exact syllables, jianpin initials, mixed tokens,
        single bare initial (beam only, heavily penalised)."""
        cache_key = (span, allow_initials)
        if for_beam and cache_key in self.edge_cache:
            return self.edge_cache[cache_key]
        best = {}

        def offer(word, score, syllables):
            if word not in best or best[word][0] < score:
                best[word] = (score, syllables)

        limit = 12 if for_beam else 60
        for seg in self.segmentations(span, max_syllables=3 if for_beam else 8, cap=8 if for_beam else 32):
            for _, word, score in self.by_pinyin(" ".join(seg), limit):
                bonus = EXACT_MULTI_BONUS if (len(seg) >= 2
                                              and not for_beam) else 0
                offer(word, score + bonus, len(seg))
        if allow_initials and 2 <= len(span) <= (4 if for_beam else 10):
            for pinyin, word, score in self.by_initials(span, 120):
                if len(pinyin.split()) == len(span):
                    offer(word, score + OFF_INITIALS, len(span))
        if allow_initials and len(span) <= (16 if for_beam else 20):
            seen = set()
            for tokens in self.tokenizations(
                    span, max_tokens=4 if for_beam else 6):
                if len(tokens) < 2:
                    continue
                full = sum(1 for _, f in tokens if f)
                if full == 0 or full == len(tokens):
                    continue  # pure lanes handled above
                key = tuple(tok for tok, _ in tokens)
                if key in seen:
                    continue
                seen.add(key)
                for word, score, syl in self.mixed_words(tokens, limit):
                    offer(word, score + OFF_MIXED, syl)
        if (for_beam and allow_initials and len(span) == 1
                and span in INITIAL_LETTERS):
            rows = self.by_initials(span, 200)
            taken = 0
            for pinyin, word, score in rows:
                if len(word) == 1:
                    offer(word, score + OFF_SINGLE_INITIAL, 1)
                    taken += 1
                    if taken >= 6:
                        break
        result = [(w, s, n) for w, (s, n) in best.items()]
        result.sort(key=lambda r: -r[1])
        result = result[:24 if for_beam else 120]
        if for_beam:
            if len(self.edge_cache) > 1024:
                self.edge_cache.clear()
            self.edge_cache[cache_key] = result
        return result

    # ---- beam sentence composition ----

    def beam(self, buf):
        """DP over buffer positions; edges are span_words.
        Returns (full_candidates, prefix_candidates), each
        (text, score, consumed). Score is per-syllable
        average minus a per-word boundary penalty, so it
        ranks on the same scale as whole-word scores."""
        n = len(buf)
        # A buffer that splits cleanly into syllables is
        # full pinyin: bare-initial edges inside it only
        # manufacture garbage splits (wo -> w + o). Jianpin
        # edges are for buffers that do not split (nssmn,
        # nizs), where they are the only way through.
        allow_initials = not self.segmentations(buf)
        # states[pos] = [(total, text, words, syllables)]
        states = {0: [(0, "", 0, 0)]}
        for pos in range(n):
            current = states.get(pos)
            if not current:
                continue
            for end in range(pos + 1, min(n, pos + 14) + 1):
                span = buf[pos:end]
                # A span that is neither segmentable nor
                # plausible jianpin/mixed cannot be a word.
                edges = self.span_words(span, for_beam=True,
                                        allow_initials=allow_initials)
                if not edges:
                    continue
                bucket = states.setdefault(end, [])
                for total, text, words, syl in current:
                    for word, score, wsyl in edges[:12]:
                        if wsyl >= 2:
                            eff = (min(score, BEAM_EDGE_CAP)
                                   + 1800 * (wsyl - 1))
                        else:
                            # Compress, don't cap: common
                            # chars must still outrank rare
                            # ones or tie-variants flood beam.
                            eff = int(4000 + (min(score, 7500)
                                              - 4000) / 4)
                            eff += BEAM_SINGLE_PENALTY
                            if pos > 0 and span[0] in "aeo" \
                                    and span in SYLLABLES:
                                eff += BEAM_ZERO_INITIAL_PENALTY
                        bucket.append((
                            total + eff, text + word,
                            words + 1, syl + wsyl))
                # Keep the bucket bounded: best 10 distinct.
                # Prune by the final normalised score, not
                # raw total: raw total always favours more
                # single-char edges (more terms).
                bucket.sort(key=lambda s: -(
                    (s[0] - BEAM_WORD_PENALTY * (s[2] - 1))
                    / max(1, s[3]) - 350 * s[3]))
                # Diversity cap per (words, syllables):
                # near-identical single-char variants must
                # not flood out the word-edge path that
                # only wins at the end of the buffer.
                seen, kept, per_group, per_prefix = set(), [], {}, {}
                for state in bucket:
                    if state[1] in seen:
                        continue
                    group = (state[2], state[3])
                    if per_group.get(group, 0) >= (48 if end == n else 12):
                        continue
                    prefix = state[1][:2]
                    if per_prefix.get(prefix, 0) >= 3:
                        continue
                    per_group[group] = per_group.get(group, 0) + 1
                    per_prefix[prefix] = per_prefix.get(prefix, 0) + 1
                    seen.add(state[1])
                    kept.append(state)
                    if len(kept) >= (96 if end == n else 48):
                        break
                states[end] = kept

        def normalised(state):
            total, _, words, syl = state
            # Syllable-count prior: for the same typed
            # string, jin-tian beats jin-ti-an; without it
            # high-frequency single chars win every split.
            return int((total - BEAM_WORD_PENALTY * (words - 1))
                       / max(1, syl)) - 350 * syl

        full = []
        for state in states.get(n, []):
            if state[2] >= 2:  # 1-word paths are the exact lane
                full.append((state[1], normalised(state), n))
        prefix = []
        for pos in range(2, n):
            for state in states.get(pos, [])[:3]:
                if state[1]:
                    prefix.append((state[1],
                                   normalised(state) + OFF_PREFIX,
                                   pos))
        return full, prefix

    # ---- tail completion (niha -> ni hao) ----

    def tail_words(self, buf):
        out = []
        # Split: complete syllables + unfinished last syllable.
        for tail_len in range(1, min(5, len(buf)) + 1):
            head, tail = buf[:-tail_len], buf[-tail_len:]
            if tail not in SYLLABLE_PREFIXES and tail not in SYLLABLES:
                continue
            head_segs = self.segmentations(head) if head else [[]]
            for seg in head_segs[:8]:
                prefix = " ".join(seg + [tail])
                want = len(seg) + 1
                for pinyin, word, score in self.by_pinyin_prefix(
                        prefix, 200):
                    if len(pinyin.split()) == want:
                        out.append((word, score + OFF_TAIL))
        return out

    # ---- top level ----

    def candidates(self, buf, full_set=False):
        buf = buf.lower().replace("'", "")
        if not buf:
            return []
        n = len(buf)
        best = {}

        def offer(text, score, consumed):
            key = (text, consumed)
            if key not in best or best[key] < score:
                best[key] = score

        if n == 1:
            # Single letter must produce common characters:
            # exact syllable (a/e/o) plus top chars by initial.
            if buf in SYLLABLES:
                for _, word, score in self.by_pinyin(
                        buf, 400 if full_set else 60):
                    offer(word, score, 1)
            rows = self.by_initials(buf, 2000 if full_set else 300)
            for _, word, score in rows:
                if len(word) == 1:
                    offer(word, score, 1)
        else:
            for word, score, _ in self.span_words(buf):
                offer(word, score, n)
            for word, score in self.tail_words(buf):
                offer(word, score, n)
            if 4 <= n <= 36:
                full, prefix = self.beam(buf)
                for text, score, consumed in full:
                    offer(text, score, consumed)
                for text, score, consumed in prefix:
                    offer(text, score, consumed)
            # Longest-prefix word lane: segment commit must
            # always be reachable (nihaoma -> ni hao first,
            # nssmn -> ni shuo shen me).
            hits = 0
            for length in range(n - 1, max(1, n - 7), -1):
                words = self.span_words(buf[:length])
                if not words:
                    continue
                hits += 1
                for word, score, _ in words[:6]:
                    offer(word,
                          score + OFF_PREFIX - (n - length) * 60,
                          length)
                if hits >= 2:
                    break

        if not best:
            # Candidate list is never empty: fall back to the
            # commonest character for the first letter,
            # consuming one letter, so typing can proceed.
            for _, word, score in self.by_initials(buf[0], 300):
                if len(word) == 1:
                    offer(word, score + OFF_PREFIX, 1)
                    break
        if not best:
            offer(buf, 0, n)  # dictionary missing entirely

        full_scores = [s for (_, c), s in best.items() if c == n]
        if full_scores:
            cap = max(full_scores) - 150
            for (text, consumed), score in list(best.items()):
                if consumed < n and score > cap:
                    best[(text, consumed)] = cap - (n - consumed) * 10
        ranked = sorted(
            ((text, score, consumed)
             for (text, consumed), score in best.items()),
            key=lambda r: (-r[1], -r[2], r[0]),
        )
        return ranked[:400 if full_set else 80]


# (buffer, description, check) -- check receives the ranked
# [(text, score, consumed)] list and returns True/False.
def _rank(cands, text, consumed=None):
    for i, (t, _, c) in enumerate(cands):
        if t == text and (consumed is None or c == consumed):
            return i
    return 999


CASES = [
    ("nihao", "整词 你好 第一", lambda c: _rank(c, "你好", 5) == 0),
    ("nh", "简拼 你好 进前十", lambda c: _rank(c, "你好", 2) < 10),
    ("zssm", "简拼 这是什么 第一", lambda c: _rank(c, "这是什么", 4) == 0),
    ("zgrm", "简拼 中国人民 进前五", lambda c: _rank(c, "中国人民", 4) < 5),
    ("nihaom", "混输 你好吗 进前五", lambda c: _rank(c, "你好吗", 6) < 5),
    ("nhma", "混输 你好吗 进前五", lambda c: _rank(c, "你好吗", 4) < 5),
    ("bucyong", "混输 有整段候选", lambda c: any(x[2] == 7 for x in c[:5])),
    ("nizs", "混输 有整段候选（你再说靠学习上位）",
     lambda c: any(x[2] == 4 for x in c[:5])),
    ("xian", "歧义 先第一、西安前十",
     lambda c: _rank(c, "先", 4) == 0 and _rank(c, "西安", 4) < 10),
    ("wuanan", "歧义 午安安 可选（展开全集内）",
     lambda c: _rank(c, "午安安", 6) < 400),
    ("nabian", "那边 第一", lambda c: _rank(c, "那边", 6) == 0),
    ("nssmn", "无词条退分段：前五有 consumed>=4",
     lambda c: bool(c) and any(x[2] >= 4 for x in c[:5])),
    ("n", "单字母出常用字且不少于10个单字",
     lambda c: len(c) >= 10 and len(c[0][0]) == 1),
    ("niha", "未打完尾巴 你好 进前五", lambda c: _rank(c, "你好", 4) < 5),
    ("nihaoma", "你好吗 前三且 你好(consumed=5) 前十",
     lambda c: _rank(c, "你好吗", 7) < 3
     and _rank(c, "你好", 5) < 10),
    ("woshizhongguoren", "长句 我是中国人 进前三",
     lambda c: _rank(c, "我是中国人", 16) < 3),
    ("wojintianquxuexiao", "长句 我今天去学校 进前五",
     lambda c: _rank(c, "我今天去学校", 18) < 5),
    ("ma", "单音节 妈/马/吗 居首",
     lambda c: c and c[0][0] in ("妈", "马", "吗") and c[0][2] == 2),
    ("yi", "单音节首选常用字", lambda c: c and len(c[0][0]) == 1),
]


def main():
    db_path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_DB
    if not os.path.exists(db_path):
        print(f"missing {db_path}; run tools/build_quanpin_dict.py first")
        return 2
    engine = QuanpinEngine(db_path)
    failures = 0
    for buf, desc, check in CASES:
        t0 = time.perf_counter()
        cands = engine.candidates(buf, full_set=(buf == 'wuanan'))
        ms = (time.perf_counter() - t0) * 1000
        ok = bool(check(cands))
        failures += 0 if ok else 1
        top = " ".join(f"{t}({s},{c})" for t, s, c in cands[:5])
        print(f"{'PASS' if ok else 'FAIL'} {buf:<22} {desc} [{ms:.1f}ms]")
        print(f"     top5: {top}")
    # Full-set single syllable must reach the tail (yi -> 乙).
    full = engine.candidates("yi", full_set=True)
    ok = _rank(full, "乙", 2) < 400
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} yi(full)               "
          f"展开全集含乙 (rank {_rank(full, '乙', 2)}, total {len(full)})")
    print(f"{len(CASES) + 1 - failures}/{len(CASES) + 1} passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
