#!/usr/bin/env python3
"""Offline top-1 eval for the candidate ranker.

Does not ship in the app. Beam approximates Engine.bestSentences
(clean rows only, no learning state): dp is indexed by the landing
syllable, and dp[i+1] is sorted and cut to 40 clean paths after
position i is expanded (32 clean + 8 corrected when correction is
on, as in beam_corrected below). The previous version stuffed every
length into one list and treated it as dp[i+1]; that was a different
engine, and its 53/234 number is void.

Not simulated, and why it does not change this file's top-1:
- userPhrases / userBoost / codeBoost: no learning state in the
  offline run, those lanes are empty.
- fuzzy rows (nihj): markers only, kind != rank.
- prefix lane (n/ni/jib, single letter a): not what top-1 of a full
  code is decided by.
- user bigram (min(count,4)*400): empty offline.

Simulated and aligned: fetch 40 per segment, keep 8, boundary 9500,
collocation min(pairFreq/4, 1000), sentence bonus cap 2000, lane
order exact-top-5 then 5 beam sentences for 3+ syllables. Segment
correction (beam_corrected) mirrors the engine's unified beam
structure (same pruning, penalty and reserve rules; learning-state
differences stated below):
length 1-2 segments may take one adjacent-key variant, per variant
only the top 3 stored rows are read (Engine.fuzzyVariantRows
LIMIT 3), corrected segment rows keep 4, dp keeps 32 clean + 8
corrected, corrected rows carry an explicit flag, and a corrected
row whose word is already a clean row of the same segment is
dropped. CodeBoost difference, stated plainly: the engine's clean
beam rows carry codeBoost and learned phrases, its corrected rows
carry neither; offline there is no learning state, so both are 0
here and the difference cannot move these numbers. It can move
device ranking for a user with learning history.

Sample generation (written into samples.jsonl by --generate):
- regression: hand-listed codes and the expected first candidate.
  These are the checklist items, not tuned exceptions in the ranker.
- sentences: a fixed list of everyday sentences. Each character is
  encoded as its highest-score 2-letter code in the base dictionary.
  Expected top-1 is the sentence text. Polyphonic characters therefore
  use one fixed reading; the ranker has no per-sentence special case.
  User-reported misses can be appended as {"code","expect","source":"user"}.

Addon packs (--addon-json, repeatable): upserts are merged into
by_code and recorded in an overlay map {(code, word): shadow},
mirroring Engine's overlay state. A key that displaced a base
row keeps that base score as its shadow; a new addon word has
shadow None. Every ranking lane (exact, beam segments, corrected
rows, WORD_SCORE collocation) then scores rows through
frequency_score(), the Engine.frequencyScore port below -- never
by stored score, which for addon rows is source priority
(8100-9200), not frequency. The old mode only floored beam rows
whose upsert score exceeded 7000 and never merged the upserts,
so it demoted common base words the packs also contain and
reported 126/235 on the merged dictionary where a faithful
simulation gives ~171/235. If --db already contains the addon
rows (merged DB) and the same packs are passed again, a
multi-syllable row whose stored score equals the upsert score
above the daily ceiling is treated as already merged with an
unknown shadow (neutral floor), matching the engine's lost-state
behaviour; pass the base DB plus packs for exact shadows.

Usage:
  python3 tools/eval_rank.py --db /tmp/dictcheck/natural-standard.db \
      --generate tools/eval/samples.jsonl
  python3 tools/eval_rank.py --db /tmp/natural-standard-2026.12.14.1.db \
      --samples tools/eval/samples.jsonl \
      --addon-json natural-adult-addon.json \
      --addon-json natural-poetry-addon-2026.12.11.1.json
"""
import argparse
import json
import os
import sqlite3
from collections import defaultdict

NEUTRAL = 3500
import struct as _struct
GRAM_DATA=None; GRAM_SLOTS=0
# Engine mirror: gram collocation in beam decoding.
# Dictionary collocation silent -> attested fragment pays
# min(fragment*600, cap), unattested pays -200.
import os as _os
GRAM_W=int(_os.environ.get('GRAM_W','400'))
NONCOLL_PENALTY=int(_os.environ.get('NONCOLL_PENALTY','400'))
GRAM_T=float(_os.environ.get('GRAM_T','0'))
GRAM_LONG=_os.environ.get('GRAM_LONG','1')=='1'
SP_DIVERSITY=int(_os.environ.get('SP_DIVERSITY','200'))
def load_gram(path):
    global GRAM_DATA,GRAM_SLOTS
    GRAM_DATA=open(path,'rb').read()
    GRAM_SLOTS=_struct.unpack_from('<Q',GRAM_DATA,16)[0]
def gram_fragment(frag):
    if GRAM_DATA is None or len(frag) not in ((3,4,6,7) if GRAM_LONG else (3,4)): return None
    h=14695981039346656037
    for b in frag.encode():
        h^=b; h=(h*1099511628211)&0xFFFFFFFFFFFFFFFF
    h^=h>>30; h=(h*0xBF58476D1CE4E5B9)&0xFFFFFFFFFFFFFFFF
    h^=h>>27; h=(h*0x94D049BB133111EB)&0xFFFFFFFFFFFFFFFF
    h^=h>>31
    fp=h>>44 or 1; idx=h%GRAM_SLOTS
    for _ in range(GRAM_SLOTS):
        slot=_struct.unpack_from('<I',GRAM_DATA,64+idx*4)[0]
        if slot==0: return 0.0
        if slot>>12==fp:
            v=(slot&0xFFF)/100.0
            base={3:12.5,4:16.0,6:17.5,7:20.0}[len(frag)]
            return min(max(v-base,0.0),2.0)
        idx=(idx+1)%GRAM_SLOTS
    return 0.0
GRAM_LOOKUPS=[0]
def gram_bonus(last,word,bonus):
    if bonus!=0: return bonus
    joined=last+word
    lengths=(3,4,6,7) if GRAM_LONG else (3,4)
    def shaped(g):
        if g<=0: return -NONCOLL_PENALTY
        return min(int(max(0.0,g-GRAM_T)*GRAM_W),COLLOCATION_CAP)
    best=None
    if len(joined) in lengths:
        GRAM_LOOKUPS[0]+=1
        g=gram_fragment(joined)
        if g is not None and (g>0 or len(joined) in (3,4)):
            best=shaped(g)
    if GRAM_LONG:
        for k in range(1,len(last)+1):
            suffix=last[-k:]+word
            if len(suffix) not in lengths or suffix==joined: continue
            GRAM_LOOKUPS[0]+=1
            g=gram_fragment(suffix)
            if g is not None and g>0:
                b=shaped(g)//2
                best=b if best is None else max(best,b)
    if best is None: return bonus
    return max(bonus,best) if best>0 else bonus+best

# Engine.dailyScoreCeiling: stored scores above this on a
# multi-syllable code are addon source priority, not frequency.
DAILY_CEILING = 7000
COLLOCATION_CAP = 1000
SENTENCE_BONUS_CAP = 2000

# Everyday sentences. Fixed list, not mined from the eval output.
SENTENCES = """
我今天去公司上班
明天下午有一个会议
这个方案还需要再改一下
请把文件发给我
我们一起吃晚饭吧
昨天下了一整天的雨
这本书写得非常好
我想喝一杯咖啡
火车站在前面左转
请帮我查一下订单
小孩子在公园里玩
这部电影很好看
你什么时候有空
我们下周再讨论
请记得带上门卡
今天的天气不错
我想买一件新衣服
这个问题比较复杂
请稍等一下马上就好
晚饭后出去走走
手机没电了
钥匙放在桌子上
请把窗户打开
我已经到了楼下
这个价格可以接受
请再说一遍
我们三点见面
作业还没有写完
请注意安全
明天记得早点来
第一批人已经到了
第一个我还不认识
我记不住这个密码
你好啊最近怎么样
这件事情我不清楚
请把灯关掉
我们坐地铁过去
超市在第二条街
请留一个电话
我下午三点有空
这个问题先放一放
请把名字写上
我们一起加油
今天路上有点堵
请把空调开小一点
我想去看海
这本书可以借我吗
请帮我打印两份
我们中午吃什么
请把门关上
小朋友在睡觉
这个颜色很好看
请把音乐关掉
我明天出差
请准备一下材料
我们周五交报告
请把座位留一下
我想学习做饭
这个通知请查收
请不要迟到
我们晚上见
请把垃圾倒了
我喜欢喝茶
这个地方很安静
请慢一点说
我们分工合作
请把照片发过来
我已经吃过了
这个主意不错
请保持联系
我们下次再聊
请把合同看一下
我想休息一会儿
这个季节适合出游
请带好雨伞
我们准时开始
请把意见写下来
我正在开会
这个功能很好用
请先保存文件
我们需要更多时间
请把地址发给我
我想换一个工作
这个月比较忙
请提前告诉我
我们走这边
请把声音调小
我同意这个安排
这个词我不会读
请帮我翻译一下
我们分头行动
请确认收到
我马上就到
这个房间有点小
请把椅子搬过来
我们一起完成
请不要担心
我知道了谢谢
这个答案是对的
请再检查一遍
我们明天继续
请把钱包拿好
我想点一份外卖
这个故事很有意思
请排队等候
我们换个地方说
请把书包收拾好
我周末在家
这个季节容易感冒
请多喝热水
我们注意身体
请把作业交上来
我想买点水果
这个商店关门了
请走这边
我们到了请下车
请把票准备好
我找一下卫生间
这个路口右转
请看路牌
我们在门口等你
请回复我消息
我想订一张票
这个时间可以
请提前十分钟
我们分组讨论
请把重点标出来
我需要帮助
这个步骤很重要
请按顺序来
我们先做这个
请不要着急
我明白你的意思
这个计划可行
请大家安静
我们开始吧
请把手机静音
我想问一个问题
这个例子很清楚
请看黑板
我们课后复习
请把笔记整理好
我今天请假
这个理由可以
请批准一下
我们下周一开会
请准备发言
我想加入这个项目
这个进度正常
请继续推进
我们保持同步
请把风险写上
我建议这样改
这个版本可以发布
请再测一次
我们记录下来
请把结果发给大家
我同意发布
这个需求明确
请补充细节
我们估算时间
请排期
我想先做调研
这个方向对
请收集反馈
我们下周评审
请邀请相关同事
我负责这一部分
这个接口要改
请更新文档
我们联调一下
请把日志发来
我看到报错了
这个问题已修复
请重新安装
我们观察一下
请随时联系
我想确认环境
这个配置正确
请重启服务
我们检查网络
请把截图发来
我已经处理好了
这个任务完成了
请关闭工单
我们总结一下
请写下结论
我想补充两点
这个方案通过了
请通知大家
我们庆祝一下
请早点休息
我先下班了
路上小心
明天见
谢谢你的帮助
不客气
好的知道了
没问题
请说
我在听
稍等
马上
好的
收到
明白
同意
可以
不行
再看看
回头说
先这样
辛苦了
早点睡
吃饭了吗
在忙吗
到了吗
走吧
等我一下
一起去
别着急
慢慢来
注意安全
带伞
多穿点
喝水
休息一下
加油
""".strip().splitlines()


def load_db(path):
    db = sqlite3.connect(path)
    by_code = defaultdict(list)
    char_code = {}
    for code, word, score in db.execute(
            "SELECT code, word, score FROM entries"):
        by_code[code].append((word, score))
        if len(word) == 1 and len(code) == 2:
            prev = char_code.get(word)
            if prev is None or score > prev[1]:
                char_code[word] = (code, score)
    for code in by_code:
        by_code[code].sort(key=lambda r: -r[1])
    return by_code, char_code


def frequency_score(code, word, stored, overlay):
    """Port of Engine.frequencyScore. Overlay rows score by their
    shadow base score, or the neutral floor when the addon word
    displaced nothing. A non-overlay multi-syllable row stored
    above the daily ceiling is addon source priority whose
    overlay state was lost, so it also floors; single characters
    (len(code) == 2, e.g. 的 7886) are exempt.
    """
    # Symbol-pack rows (Engine.symbolFrequency):
    # no-Han word over the daily ceiling flattens to
    # the neutral floor plus a capped priority offset.
    if stored > DAILY_CEILING and not any(
            0x3400 <= ord(c) <= 0x9FFF for c in word):
        return NEUTRAL + min(120, max(0, (stored - 8500) // 2))
    key = (code, word)
    if key in overlay:
        shadow = overlay[key]
        return shadow if shadow is not None else NEUTRAL
    if len(code) > 2 and stored > DAILY_CEILING:
        return NEUTRAL
    return stored


def fetch_exact(by_code, code, limit):
    """Port of Engine.exact: top `limit` rows by stored score,
    plus -- when that page came back full with addon-band scores
    in it -- a second page of daily-band rows (stored <= ceiling)
    so addon rows cannot push daily rows out of the fetch window
    before frequency ranking sees them. by_code lists stay sorted
    by stored score, as the SQL ORDER BY score DESC returns them.
    """
    rows = by_code.get(code, [])[:limit]
    if len(rows) == limit and any(s > DAILY_CEILING for _, s in rows):
        seen = {w for w, _ in rows}
        daily = [r for r in by_code.get(code, [])
                 if r[1] <= DAILY_CEILING][:limit]
        rows = rows + [r for r in daily if r[0] not in seen]
    return rows


def exact_ranked(by_code, code, overlay, limit=512, keep=512):
    """Exact lane as computeCandidates builds it: fetch `limit`
    stored rows, re-rank by frequency, keep `keep`. Returns
    [(word, frequency)]. Offline there is no user/code boost.
    """
    ranked = sorted(
        ((w, frequency_score(code, w, s, overlay))
         for w, s in fetch_exact(by_code, code, limit)),
        key=lambda r: -r[1])
    return ranked[:keep]


def apply_addon_packs(by_code, overlay, paths):
    """Merge addon pack upserts/deletes into by_code + overlay,
    mirroring Engine.overlayMerge applied pack by pack. Same
    (code, word) de-duplicates: the stored score becomes the
    upsert's, the shadow stays the displaced base score (kept
    across packs, never recaptured from an overlay row). A
    multi-syllable row already stored at the upsert's above-
    ceiling score means --db was already merged; its shadow is
    unknowable here, so it floors like the engine's lost state.
    Deletes only remove overlay rows and restore their shadow;
    a delete for a key the overlay does not hold is ignored, so
    it can never remove a plain base row. Returns stats.
    """
    stored_of = {}
    for code, rows in by_code.items():
        for word, score in rows:
            stored_of[(code, word)] = score
    stats = {"upserts": 0, "new": 0, "shadowed": 0,
             "already_merged": 0, "equal_score": 0,
             "deletes": 0, "deletes_ignored": 0}
    touched = set()
    for path in paths:
        data = json.load(open(path, encoding="utf-8"))
        for code, word, score in data.get("upserts", []):
            score = int(score)
            key = (code, word)
            stats["upserts"] += 1
            if key in overlay:
                pass  # shadow already captured; keep it
            elif key in stored_of:
                if (stored_of[key] == score and len(code) > 2
                        and score > DAILY_CEILING):
                    overlay[key] = None
                    stats["already_merged"] += 1
                else:
                    # stored == upsert at/below the ceiling is
                    # ambiguous (base coincidence vs already-
                    # merged DB); shadow = that score is exact
                    # for the base case and an overestimate for
                    # the merged case. Counted so the merged-DB
                    # path is visible in the stats line.
                    if stored_of[key] == score:
                        stats["equal_score"] += 1
                    overlay[key] = stored_of[key]
                    stats["shadowed"] += 1
            else:
                overlay[key] = None
                stats["new"] += 1
            stored_of[key] = score
            touched.add(code)
        for code, word in data.get("deletes", []):
            key = (code, word)
            if key not in overlay:
                stats["deletes_ignored"] += 1
                continue
            shadow = overlay.pop(key)
            stats["deletes"] += 1
            if shadow is None:
                stored_of.pop(key, None)
            else:
                stored_of[key] = shadow
            touched.add(code)
    # Rebuild only touched codes, stored-score order restored.
    by_word = defaultdict(list)
    for (code, word), score in stored_of.items():
        if code in touched:
            by_word[code].append((word, score))
    for code in touched:
        rows = sorted(by_word.get(code, []), key=lambda r: -r[1])
        if rows:
            by_code[code] = rows
        else:
            by_code.pop(code, None)
    stats["overlay_keys"] = len(overlay)
    stats["overlay_shadowed"] = sum(
        1 for v in overlay.values() if v is not None)
    return stats


def build_word_score(by_code, overlay):
    """WORD_SCORE for collocation: best frequency-lane score per
    word, words over 4 characters skipped -- the same content
    Engine.buildWordFreqIndex writes (it reads stored scores for
    non-overlay rows without the ceiling cap; the only such rows
    above the ceiling in the base dictionary are 5-syllable
    proper names the length skip already drops, so the unified
    frequency_score mapping matches on shipped data).
    """
    out = {}
    for code, rows in by_code.items():
        for word, score in rows:
            if len(word) > 4:
                continue
            freq = frequency_score(code, word, score, overlay)
            if freq > out.get(word, 0):
                out[word] = freq
    return out


def keep_rows(ranked, n):
    """Prefix n of an already score-sorted segment list.
    A segment is one code length, so every row has the same word
    length. There is no single/multi split to do here.
    """
    return ranked[:n]


def diversity_order(rows):
    """MMR over the final beam pool (quanpin mechanism):
    homophone variants sharing first/last two chars
    flood the pool and the intended combination sits
    below the rerank head; penalise shared prefix2 /
    suffix2 beyond the first. Scores untouched."""
    if not SP_DIVERSITY or len(rows) <= 2:
        return rows
    placed, rest = [], list(rows)
    pre, suf = {}, {}
    while rest:
        best_i, best_key = 0, None
        for i, (text, sc) in enumerate(rest):
            shared = 0
            if len(text) >= 2:
                shared = pre.get(text[:2], 0) + suf.get(text[-2:], 0)
            pen = min(4 * SP_DIVERSITY,
                      max(0, shared - 1) * SP_DIVERSITY)
            key = sc - pen
            if best_key is None or key > best_key:
                best_i, best_key = i, key
        text, sc = rest.pop(best_i)
        placed.append((text, sc))
        if len(text) >= 2:
            pre[text[:2]] = pre.get(text[:2], 0) + 1
            suf[text[-2:]] = suf.get(text[-2:], 0) + 1
    return placed


def beam(code, by_code, boundary, bigram, overlay, keep=None,
         bigram_cap=1000, stats=None):
    """Approximate Engine.bestSentences (clean only): dp indexed by
    landing syllable, prune dp[i+1] to 40 clean paths after position
    i is expanded (32+8 with correction, see beam_corrected). Not the old
    bug of stuffing every length into one nxt and calling it dp[i+1].
    """
    syllables = len(code) // 2
    if syllables < 2:
        return []
    if keep is None:
        keep = {1: 4, 2: 8, 3: 4, 4: 4}
    chars = code
    # (score, text, last word, bonus already taken)
    dp = [[] for _ in range(syllables + 1)]
    dp[0] = [(0, "", "", 0)]
    expansions = 0
    for i in range(syllables):
        rows_by_len = {}
        for length in range(1, 5):
            if i + length > syllables:
                break
            seg = chars[i * 2:(i + length) * 2]
            rows = fetch_exact(by_code, seg, 40)
            ranked = []
            for word, score in rows:
                freq = frequency_score(seg, word, score, overlay)
                ranked.append((word, freq - boundary))
            ranked.sort(key=lambda r: -r[1])
            n = keep.get(length, 8)
            # fetch is 40 by stored score; keeping more than that
            # cannot see rows the fetch already dropped.
            rows_by_len[length] = keep_rows(ranked, min(n, 40))
        for sc, text, last, bonus_used in dp[i]:
            for length, rows in rows_by_len.items():
                j = i + length
                if j > syllables:
                    break
                for word, wsc in rows:
                    bonus = 0
                    if last:
                        pair = WORD_SCORE.get(last + word, 0)
                        if pair:
                            bonus += min(pair // 4, COLLOCATION_CAP)
                        # Cross-boundary suffix collocation
                        # (Engine mirror): half weight for
                        # last-char + word, max not stack.
                        if len(last) >= 2 and len(word) <= 3:
                            sp = WORD_SCORE.get(last[-1:] + word, 0)
                            if sp:
                                bonus = max(bonus,
                                            min(sp // 4,
                                                COLLOCATION_CAP) // 2)
                        # Character-successor table: only a single
                        # character to a single character has a key.
                        # Applied on that boundary, then clipped by
                        # the sentence cap, same shape as user bigram.
                        bg = bigram.get((last, word), 0)
                        if bg:
                            bonus += min(bg, bigram_cap)
                        bonus = gram_bonus(last, word, bonus)
                        bonus = min(bonus, max(0, SENTENCE_BONUS_CAP - bonus_used))
                    dp[j].append((sc + wsc + bonus, text + word, word,
                                  bonus_used + bonus))
                    expansions += 1
        if i + 1 <= syllables and dp[i + 1]:
            dp[i + 1].sort(key=lambda r: -r[0])
            dp[i + 1] = dp[i + 1][:40]
    if stats is not None:
        stats["expansions"] = stats.get("expansions", 0) + expansions
        stats["final_states"] = stats.get("final_states", 0) + len(dp[syllables])
        stats["calls"] = stats.get("calls", 0) + 1
    pool, seen = [], set()
    for sc, text, _, _ in sorted(dp[syllables], key=lambda r: -r[0]):
        if text and text not in seen:
            seen.add(text)
            pool.append((text, sc))
        if len(pool) == 20:
            break
    return [t for t, _ in diversity_order(pool)[:5]]


def by_code_best(by_code, word):
    return WORD_SCORE.get(word, 0)


WORD_SCORE = {}


def top1(code, by_code, boundary, bigram, overlay, keep=None,
         bigram_cap=1000):
    exact = [w for w, _ in exact_ranked(by_code, code, overlay)]
    syllables = len(code) // 2
    sentences = beam(code, by_code, boundary, bigram, overlay,
                     keep=keep, bigram_cap=bigram_cap) if syllables >= 2 else []
    # Lane order from computeCandidates, 3+ syllables: exact top 5,
    # then 5 beam sentences, then the rest of exact. 2 syllables:
    # all exact, then 1 sentence. Not simulated: userPhrases (100000),
    # userBoost, codeBoost, fuzzy rows. Offline eval has no learning
    # state, so those lanes are empty and cannot change top-1 here.
    if syllables >= 3:
        # exact 5 + beam 5. exact 10 + beam 3 put the expected text
        # in the first 5 for 203/234; this ratio does 215/234 with
        # top-1 unchanged at 171.
        head = exact[:5] + sentences[:5] + exact[5:]
    elif syllables == 2:
        head = exact + sentences[:1]
    else:
        head = exact
    return head[0] if head else ""



# QWERTY neighbours, same geometry as Engine.neighbours.
def _neighbours():
    rows = [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.0)]
    pos = {}
    for _, (row, off) in enumerate(rows):
        for col, ch in enumerate(row):
            pos[ch] = (col + off, _)
    out = {}
    for ch, (x, y) in pos.items():
        out[ch] = sorted(
            o for o, (ox, oy) in pos.items()
            if o != ch and ((oy == y and abs(ox - x) <= 1.01)
                            or (abs(oy - y) == 1 and abs(ox - x) <= 0.76)))
    return out


NEIGHBOURS = _neighbours()


def inject_error(code, index):
    """Deterministic one-letter adjacent substitution.
    Position is (index * 3 + 1) % len(code). Replacement is the
    lexicographically first QWERTY neighbour. Samples file is not
    modified; the noisy code exists only for the eval call.
    """
    pos = (index * 3 + 1) % len(code)
    ch = code[pos]
    nb = NEIGHBOURS[ch][0]
    return code[:pos] + nb + code[pos + 1:]


def corrected_rows(seg, by_code, boundary, penalty, overlay, n=4):
    """Single-segment adjacent-key rows, penalised. The caller
    decides which segment lengths may correct. Per variant the
    Engine.exact(limit: 3) fetch (stored top 3 plus the daily-
    band page), matching Engine.fuzzyVariantRows; rows score by
    frequency, keep 4 segment rows, matching
    Engine.correctedSegmentRows.
    """
    best = {}
    chars = list(seg)
    for i, ch in enumerate(chars):
        for nb in NEIGHBOURS.get(ch, []):
            variant = chars.copy()
            variant[i] = nb
            vcode = "".join(variant)
            for word, score in fetch_exact(by_code, vcode, 3):
                freq = frequency_score(vcode, word, score, overlay)
                sc = freq - boundary - penalty
                if word not in best or sc > best[word]:
                    best[word] = sc
    return sorted(best.items(), key=lambda r: -r[1])[:n]


def beam_corrected(code, by_code, boundary, overlay, penalty,
                   correct_lengths, stats=None):
    """bestSentences plus one adjacent-key correction.
    State is (score, text, last, bonus, corrected). A path may
    correct once. dp[i+1] keeps 32 clean and 8 corrected, so a
    corrected path is not pruned away at an early position.
    Corrected rows are only fetched for lengths in correct_lengths.
    """
    syllables = len(code) // 2
    if syllables < 2:
        return [], []
    chars = code
    dp = [[] for _ in range(syllables + 1)]
    dp[0] = [(0, "", "", 0, False)]
    expansions = 0
    for i in range(syllables):
        rows_by_len = {}
        corr_by_len = {}
        for length in range(1, 5):
            if i + length > syllables:
                break
            seg = chars[i * 2:(i + length) * 2]
            rows = fetch_exact(by_code, seg, 40)
            ranked = sorted(
                ((w, frequency_score(seg, w, s, overlay) - boundary)
                 for w, s in rows),
                key=lambda r: -r[1])[:(8 if length == 2 else 4)]
            rows_by_len[length] = ranked
            if length in correct_lengths:
                corr_by_len[length] = corrected_rows(
                    seg, by_code, boundary, penalty, overlay)
        for sc, text, last, bonus_used, corrected in dp[i]:
            for length, rows in rows_by_len.items():
                j = i + length
                # Explicit flag per row, same as the engine pool:
                # clean rows (word, score, False), corrected rows
                # (word, score, True) minus words already clean in
                # this segment. No score/membership guessing.
                pool = [(w, s, False) for w, s in rows]
                if not corrected:
                    clean_words = {w for w, _ in rows}
                    pool += [(w, s, True)
                             for w, s in corr_by_len.get(length, [])
                             if w not in clean_words]
                for word, wsc, is_corr_row in pool:
                    now = corrected or is_corr_row
                    bonus = 0
                    if last:
                        pair = WORD_SCORE.get(last + word, 0)
                        if pair:
                            bonus += min(pair // 4, COLLOCATION_CAP)
                        # Cross-boundary suffix collocation
                        # (Engine mirror): half weight for
                        # last-char + word, max not stack.
                        if len(last) >= 2 and len(word) <= 3:
                            sp = WORD_SCORE.get(last[-1:] + word, 0)
                            if sp:
                                bonus = max(bonus,
                                            min(sp // 4,
                                                COLLOCATION_CAP) // 2)
                        bonus = gram_bonus(last, word, bonus)
                        bonus = min(bonus, max(0, SENTENCE_BONUS_CAP - bonus_used))
                    dp[j].append((sc + wsc + bonus, text + word, word,
                                  bonus_used + bonus, now))
                    expansions += 1
        if i + 1 <= syllables and dp[i + 1]:
            clean = [s for s in dp[i + 1] if not s[4]]
            corr = [s for s in dp[i + 1] if s[4]]
            clean.sort(key=lambda r: -r[0])
            corr.sort(key=lambda r: -r[0])
            dp[i + 1] = clean[:32] + corr[:8]
    if stats is not None:
        stats["expansions"] = stats.get("expansions", 0) + expansions
        stats["calls"] = stats.get("calls", 0) + 1
    clean_out, corr_out, seen = [], [], set()
    for sc, text, _, _, corrected in sorted(dp[syllables], key=lambda r: -r[0]):
        if not text or text in seen:
            continue
        seen.add(text)
        (corr_out if corrected else clean_out).append((text, sc))
    return diversity_order(clean_out[:20])[:16], corr_out[:10]


def assemble(code, by_code, boundary, exact_n, beam_n, sentences,
             overlay=None):
    exact = [w for w, _ in exact_ranked(by_code, code, overlay or {})]
    syllables = len(code) // 2
    if syllables >= 3:
        head = exact[:exact_n] + sentences[:beam_n] + exact[exact_n:]
    elif syllables == 2:
        head = exact + sentences[:1]
    else:
        head = exact
    # de-dup, keep order
    out, seen = [], set()
    for w in head:
        if w not in seen:
            seen.add(w)
            out.append(w)
    return out


# Correction gates, both at the penalty (2600): a corrected
# sentence whose score trails the clean reference by more than
# the penalty would lose even with the penalty refunded, so
# the typo hypothesis is not credible enough to displace
# anything. Merge gate: corrected sentences join the beam lane
# only when clean_best - corrected_best <= MERGE_GAP (sweep:
# 1000/1500/2000/2600/3000/None -> clean corrected-in-top5
# 4/9/9/10/15/15 of 234, inject recovery all-top5
# 74/75/77/78/78/78 of 129; 2600 is the knee -- pollution
# 15 -> 10, recovery unchanged). Reserve gate: score gate
# against min(clean best, exact #5 on the sentence scale),
# replacing exact #5 when no disposable slot exists (sweep
# 0..6000: exact>=5 targeted recovery 0/4 up to 1500, 1/4 at
# 2000-3000, 2/4 at 4000+, clean exact5 displaced 0/234 at
# every gap in this simulator, where exact>=5 at 3+ syllables
# is rare; 2600 keeps the penalty principle instead of
# fitting 4 targeted samples). Unconditional reserve control:
# recovery 88/129, clean top5 215 -> 210, corrected-in-top5
# 218/234. Re-measure with --inject before changing these.
RESERVE_GAP = 2600
MERGE_GAP = 2600


def assemble_full(code, by_code, boundary, overlay, penalty=None,
                  reserve_gap=RESERVE_GAP, stats=None,
                  reserve_mode="gated", merge_gap=MERGE_GAP):
    """Lane assembly matching computeCandidates for 3+ syllables:
    exact top 5, then clean+corrected sentences merged by score
    (best clean sentence never behind a corrected one), then the
    rest of exact, then the gated position-5 reserve. penalty=None
    disables correction. Returns (ordered_texts, info dict).
    Not simulated: learned phrases, mixed/English insert, partial
    and prefix lanes, whole-word fuzzy rows.
    """
    # Frequency-ranked exact rows; exact_scored scores are
    # frequencies, so the reserve gate's exact-#5 reference below
    # sits on the same scale as the engine's exactFifth.
    exact_scored = exact_ranked(by_code, code, overlay)
    exact = [w for w, _ in exact_scored]
    syllables = len(code) // 2
    info = {"exact_n": len(exact), "corr_in_top5": False,
            "reserved": False, "corr_gap": None,
            "exact5_displaced": False, "merge_blocked": False}
    if syllables < 3:
        sents = beam(code, by_code, boundary, {}, overlay) \
            if syllables == 2 else []
        head = exact + sents[:1] if syllables == 2 else exact
        out, seen = [], set()
        for w in head:
            if w not in seen:
                seen.add(w)
                out.append(w)
        return out, info
    if penalty is None:
        clean = [(t, None) for t in
                 beam(code, by_code, boundary, {}, overlay,
                      stats=stats)]
        corr = []
    else:
        clean, corr = beam_corrected(
            code, by_code, boundary, overlay, penalty, {1, 2},
            stats=stats)
    if clean and corr:
        info["corr_gap"] = clean[0][1] - corr[0][1]
    # Merge gate: corrected sentences only join the beam lane
    # when the clean beam is not clearly stronger. A large
    # clean-vs-corrected gap on clean input is the pollution
    # source; on typo input the clean beam is usually weak, so
    # the gap is small and correction still merges. Blocked
    # corrected sentences remain reserve candidates below.
    corr_merge = corr
    if (merge_gap is not None and clean and corr
            and info["corr_gap"] > merge_gap):
        corr_merge = []
        info["merge_blocked"] = True
    merged = sorted([(t, s, False) for t, s in clean]
                    + [(t, s, True) for t, s in corr_merge],
                    key=lambda r: -(r[1] or 0))
    # A corrected sentence never leads the beam lane while a clean
    # sentence exists: the clean best is placed first, the rest
    # merge by score. (Exact rows still lead the whole list.)
    placed, placed_corr = [], []
    if clean:
        placed.append(clean[0][0])
        merged = [r for r in merged if r[0] != clean[0][0]]
    for text, _sc, is_corr in merged:
        if len(placed) >= 5:
            break
        if text not in placed:
            placed.append(text)
            if is_corr:
                placed_corr.append(text)
    # Corrected tail retention (engine, 2026-12-14): the best
    # corrected sentence rides behind the merged lane, the rest
    # behind exact, so a correction that misses the lane and
    # the reserve still exists in the expanded list / rerank
    # head instead of vanishing (yu'gl'hk'ys on device).
    # Gram-backed promotion to second place happens in the
    # rerank and is not simulated here (no gram table offline
    # in this script); measured separately: typo recovery
    # top3 65 -> 80, clean top1/top5 unchanged.
    head = (exact[:5] + placed
            + ([corr[0][0]] if corr else [])
            + exact[5:] + [t for t, _ in corr[1:]])
    out, seen = [], set()
    for w in head:
        if w not in seen:
            seen.add(w)
            out.append(w)
    # Position-5 reserve for the best corrected sentence.
    # reserve_mode: "gated" ships (score gate, disposable slot
    # preferred on device, exact #5 replacement here); "none"
    # never reserves; "unconditional" always reserves
    # (overwrites position 5) -- the control the gate is
    # measured against. Partial/prefix lanes are not simulated,
    # so the disposable-slot path cannot fire offline.
    if corr and corr[0][0] not in out[:5] and reserve_mode != "none":
        if reserve_mode == "unconditional":
            if len(out) >= 5:
                out[4] = corr[0][0]
            else:
                out.append(corr[0][0])
            info["reserved"] = True
        else:
            # Score gate (no exact-count hard gate): reference is
            # the weaker of the best clean sentence and the exact
            # #5 row expressed on the sentence scale (stored
            # score - boundary, one word covering the buffer).
            # No reference at all counts as gap_ok.
            refs = []
            if clean:
                refs.append(clean[0][1])
            if len(exact_scored) >= 5:
                refs.append(exact_scored[4][1] - boundary)
            gap_ok = (not refs
                      or min(refs) - corr[0][1] <= reserve_gap)
            if gap_ok:
                if len(out) < 5:
                    out.append(corr[0][0])
                    info["reserved"] = True
                elif len(exact) >= 5 and exact[4] in out[:5]:
                    # Replace exact #5 only; index 0, learned
                    # phrases (not simulated) and clean beam
                    # sentences are never displaced here. On
                    # device a disposable partial slot is
                    # preferred before this (not simulated).
                    out[out.index(exact[4])] = corr[0][0]
                    info["reserved"] = True
                    info["exact5_displaced"] = True
    info["corr_in_top5"] = any(
        t in out[:5] for t, _ in corr)
    return out, info


def generate(db_path, out_path):
    by_code, char_code = load_db(db_path)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    rows = []
    regression = [
        ("diyigekw", "第一", "regression"),
        ("diyipirf", "第一", "regression"),
        ("jibuvu", "记不住", "regression"),
        ("nihk", "你好", "regression"),
        ("nihj", "你好", "regression-fuzzy"),
        ("ne", "呢", "regression"),
        ("dmha", "点哈", "regression"),
        ("a", "啊", "regression"),
        ("n", "那", "regression-prefix"),
        ("ni", "你", "regression-prefix"),
        ("jib", "基本", "regression-prefix"),
    ]
    # Fuzzy and prefix are not fully simulated; those rows are markers
    # for the reviewer, scored only when the simulator covers them.
    for code, expect, source in regression:
        rows.append({"code": code, "expect": expect, "source": source,
                     "kind": "marker" if "fuzzy" in source or "prefix" in source or source == "regression" and code in ("a", "nihj") else "rank"})
    # Exact/beam markers we can score: diyigekw, diyipirf, jibuvu, nihk, ne, dmha
    for row in rows:
        if row["code"] in ("diyigekw", "diyipirf", "jibuvu", "nihk", "ne", "dmha"):
            row["kind"] = "rank"
    n = 0
    for text in SENTENCES:
        text = text.strip()
        if not text or any(ch not in char_code for ch in text):
            continue
        code = "".join(char_code[ch][0] for ch in text)
        rows.append({"code": code, "expect": text, "source": "sentence-list",
                     "kind": "rank"})
        n += 1
    with open(out_path, "w", encoding="utf-8") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    print(f"wrote {len(rows)} samples ({n} sentences) to {out_path}")


def load_bigram(path):
    """JSON {prev: {next: score}}. Score is already the bonus to add,
    or a raw log score; the caller passes bigram_cap to clip it.
    """
    raw = json.load(open(path))
    out = {}
    for prev, nxts in raw.items():
        for nxt, sc in nxts.items():
            out[(prev, nxt)] = int(sc)
    return out


def run(by_code, samples, boundary, bigram, overlay, keep=None,
        bigram_cap=1000):
    ranked = [s for s in samples if s.get("kind") == "rank"]
    hit = top5 = 0
    detail = {}
    stats = {"expansions": 0, "final_states": 0, "calls": 0}
    for s in ranked:
        got = top1(s["code"], by_code, boundary, bigram, overlay,
                   keep=keep, bigram_cap=bigram_cap)
        ok = got == s["expect"] or (
            s["source"].startswith("regression") and got.startswith(s["expect"]))
        hit += int(ok)
        # top5 uses the same lane assembly as top1
        exact = [w for w, _ in exact_ranked(by_code, s["code"], overlay)]
        syl = len(s["code"]) // 2
        sents = beam(s["code"], by_code, boundary, bigram, overlay,
                     keep=keep, bigram_cap=bigram_cap) if syl >= 2 else []
        if syl >= 3:
            head = exact[:5] + sents[:5] + exact[5:]
        elif syl == 2:
            head = exact + sents[:1]
        else:
            head = exact
        seen = set()
        ordered = []
        for w in head:
            if w not in seen:
                seen.add(w)
                ordered.append(w)
        in5 = any(
            w == s["expect"] or (
                s["source"].startswith("regression") and w.startswith(s["expect"]))
            for w in ordered[:5])
        top5 += int(in5)
        if s["code"] in ("diyigekw", "diyipirf", "jibuvu", "nihk", "ne", "dmha"):
            detail[s["code"]] = got
    # path stats on the sentence samples only, one pass
    for s in ranked:
        if s["source"] != "sentence-list":
            continue
        beam(s["code"], by_code, boundary, bigram, overlay,
             keep=keep, bigram_cap=bigram_cap, stats=stats)
    return hit, top5, len(ranked), detail, stats


def odd_partial_audit(by_code, overlay):
    """Whole syllable(s) + next syllable's first letter
    (odd buffer): the word being typed must stay
    reachable. Mirrors the engine lane order: nested
    even-part head 5, partial word completion top 8
    (code one letter longer than the buffer, multi-char
    words, frequency order), nested tail. Samples are
    dictionary 2-syllable words by score band, split
    fit/test by code hash; no device case is targeted.
    Also asserts the assembled list has no duplicate
    text (the text-only dedupe rule)."""
    import hashlib
    rows = []
    for code, entries in by_code.items():
        if len(code) != 4:
            continue
        for word, score in entries:
            if len(word) >= 2 and 4000 <= score <= 7000:
                rows.append((code, word, score))
    rows.sort(key=lambda r: hashlib.md5(
        (r[0] + r[1]).encode()).hexdigest())
    rows = rows[:600]
    # Completion index: 3-letter prefix -> rows.
    completion = {}
    for code, entries in by_code.items():
        if len(code) != 4:
            continue
        for word, score in entries:
            if len(word) >= 2:
                completion.setdefault(code[:3], []).append(
                    (word, frequency_score(
                        code, word, score, overlay)))
    for key in completion:
        best = {}
        for word, freq in completion[key]:
            if freq > best.get(word, -1):
                best[word] = freq
        completion[key] = sorted(
            best.items(), key=lambda r: -r[1])[:64]
    stats = {"fit": [0, 0, 0, 0], "test": [0, 0, 0, 0]}
    for i, (code, word, _score) in enumerate(rows):
        half = "fit" if i % 2 == 0 else "test"
        buffer = code[:3]
        nested = [w for w, _ in exact_ranked(
            by_code, code[:2], overlay, limit=64, keep=32)]
        comp = [w for w, _ in completion.get(buffer, [])[:8]]
        assembled = []
        seen = set()
        for text in nested[:1] + comp + nested[1:]:
            if text not in seen:
                seen.add(text)
                assembled.append(text)
        assert len(assembled) == len(set(assembled)), buffer
        stats[half][3] += 1
        if word in assembled[:5]:
            stats[half][0] += 1
        if word in assembled[:8]:
            stats[half][1] += 1
        if word in assembled[:16]:
            stats[half][2] += 1
    for half in ("fit", "test"):
        top5, top8, top16, total = stats[half]
        print(f"odd-partial {half}: top5={top5}/{total} "
              f"top8={top8}/{total} top16={top16}/{total}")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--db", required=True)
    p.add_argument("--samples", default="tools/eval/samples.jsonl")
    p.add_argument("--generate", metavar="OUT")
    p.add_argument("--boundary", type=int, default=9750)
    p.add_argument("--bigram")
    p.add_argument("--bigram-cap", type=int, default=1000)
    p.add_argument("--keep", default="4,8,4,4",
                   help="keep counts for length 1,2,3,4")
    p.add_argument("--addon-json", action="append", default=[])
    p.add_argument("--gram-bin", help="distilled wanxiang gram table (Engine beam mirror)")
    p.add_argument("--odd-partial", action="store_true",
                   help="report odd-buffer partial word "
                        "completion audit")
    p.add_argument("--inject", action="store_true",
                   help="report one-typo recovery; see inject_error")
    args = p.parse_args()
    if args.generate:
        generate(args.db, args.generate)
        return
    by_code, _ = load_db(args.db)
    overlay = {}
    if args.addon_json:
        addon_stats = apply_addon_packs(by_code, overlay,
                                        args.addon_json)
        print(f"addon packs={len(args.addon_json)} "
              f"upserts={addon_stats['upserts']} "
              f"new={addon_stats['new']} "
              f"shadowed={addon_stats['shadowed']} "
              f"already_merged={addon_stats['already_merged']} "
              f"equal_score={addon_stats['equal_score']} "
              f"deletes={addon_stats['deletes']} "
              f"deletes_ignored={addon_stats['deletes_ignored']} "
              f"overlay_keys={addon_stats['overlay_keys']} "
              f"overlay_shadowed={addon_stats['overlay_shadowed']}")
    # Collocation index is built after the overlay lands, as in
    # the engine; building it from stored scores would leak addon
    # source priority into pair bonuses.
    global WORD_SCORE
    WORD_SCORE = build_word_score(by_code, overlay)
    if args.gram_bin:
        load_gram(args.gram_bin)
    bigram = load_bigram(args.bigram) if args.bigram else {}
    parts = [int(x) for x in args.keep.split(",")]
    keep = {i + 1: parts[i] for i in range(4)}
    samples = [json.loads(l) for l in open(args.samples, encoding="utf-8")]
    hit, top5, total, detail, stats = run(
        by_code, samples, args.boundary, bigram, overlay,
        keep=keep, bigram_cap=args.bigram_cap)
    print(f"boundary={args.boundary} keep={args.keep} "
          f"bigram_cap={args.bigram_cap if bigram else 0} "
          f"top1={hit}/{total} ({hit/total:.1%}) "
          f"top5={top5}/{total} ({top5/total:.1%})")
    for code in ("diyigekw", "diyipirf", "jibuvu", "nihk", "ne", "dmha"):
        print(f"  {code} -> {detail.get(code, '(not scored)')}")
    if stats["calls"]:
        print(f"  expansions/sentence={stats['expansions']/stats['calls']:.0f} "
              f"final_states/sentence={stats['final_states']/stats['calls']:.1f}")
    if args.odd_partial:
        odd_partial_audit(by_code, overlay)
    if args.inject:
        # One adjacent-key typo per sentence sample, position
        # (index*3+1) % len, first neighbour (inject_error).
        # Everything below is computed here, nothing hard-coded:
        # floor (no correction), penalty sweep with the gated
        # position-5 reserve, clean-input flips and top5
        # pollution, and unified-beam expansions vs clean beam.
        ranked = [s for s in samples if s.get("kind") == "rank"]
        sent = [s for s in samples
                if s.get("source") == "sentence-list"]

        def expect_hit(s, got, n):
            return any(
                w == s["expect"] or (
                    s["source"].startswith("regression")
                    and w.startswith(s["expect"]))
                for w in got[:n])

        # Inject set: every sentence sample of 3-6 syllables
        # (129 samples; the old syl3/4-only subset was 24 and
        # its ratios do not extrapolate), plus a targeted
        # exact>=5 subset generated exhaustively from the
        # dictionary: every 6-letter code with >=5 exact rows
        # (4 in the base dictionary -- exact>=5 at 3+ syllables
        # is rare even with addon packages merged), and every
        # original code one adjacent-key letter away from it
        # that has a dictionary word, expecting that word.
        # Deterministic, no per-sample tuning.
        inject_set = []
        for idx, s in enumerate(sent, 1):
            syl = len(s["code"]) // 2
            if 3 <= syl <= 6:
                inject_set.append((inject_error(s["code"], idx),
                                   s["expect"], syl, False))
        rev_neighbours = {}
        for a, ns in NEIGHBOURS.items():
            for b in ns:
                rev_neighbours.setdefault(b, []).append(a)
        for noisy in sorted(k for k, v in by_code.items()
                            if len(k) == 6 and len(v) >= 5):
            # >=5 exact rows on the frequency-ranked lane the
            # reserve gate actually sees, not stored rows.
            if len(exact_ranked(by_code, noisy, overlay)) < 5:
                continue
            for pos, ch in enumerate(noisy):
                for orig_ch in rev_neighbours.get(ch, []):
                    orig = noisy[:pos] + orig_ch + noisy[pos + 1:]
                    # Not `ranked`: that name is the clean
                    # sample list clean_stats closes over.
                    orig_ranked = exact_ranked(by_code, orig, overlay)
                    if orig_ranked:
                        inject_set.append(
                            (noisy, orig_ranked[0][0], 3, True))

        def inject_buckets(penalty, reserve_gap=RESERVE_GAP,
                           reserve_mode="gated",
                           merge_gap=MERGE_GAP):
            buckets = {3: [0, 0, 0], 4: [0, 0, 0],
                       5: [0, 0, 0], 6: [0, 0, 0],
                       "exact5": [0, 0, 0], "all": [0, 0, 0]}
            for noisy, expect, syl, targeted in inject_set:
                got, _info = assemble_full(
                    noisy, by_code, args.boundary, overlay,
                    penalty=penalty, reserve_gap=reserve_gap,
                    reserve_mode=reserve_mode, merge_gap=merge_gap)
                for key in (("exact5",) if targeted
                            else (syl, "all")):
                    buckets[key][0] += 1
                    buckets[key][1] += int(
                        bool(got) and got[0] == expect)
                    buckets[key][2] += int(expect in got[:5])
            return buckets

        def clean_stats(penalty, reserve_gap=RESERVE_GAP,
                        reserve_mode="gated", merge_gap=MERGE_GAP):
            flips = top1 = top5 = corr5 = reserved = displaced = 0
            for s in ranked:
                base, _ = assemble_full(
                    s["code"], by_code, args.boundary, overlay)
                got, info = assemble_full(
                    s["code"], by_code, args.boundary, overlay,
                    penalty=penalty, reserve_gap=reserve_gap,
                    reserve_mode=reserve_mode, merge_gap=merge_gap)
                flips += int(bool(base and got)
                             and base[0] != got[0])
                top1 += int(expect_hit(s, got, 1))
                top5 += int(expect_hit(s, got, 5))
                corr5 += int(info["corr_in_top5"])
                reserved += int(info["reserved"])
                displaced += int(info["exact5_displaced"])
            return flips, top1, top5, corr5, reserved, displaced

        def bucket_line(buckets):
            return " ".join(
                f"syl{syl} top5={buckets[syl][2]}/{buckets[syl][0]}"
                for syl in (3, 4, 5, 6)) + (
                f" all top5={buckets['all'][2]}/{buckets['all'][0]}"
                f" exact>=5 top5={buckets['exact5'][2]}"
                f"/{buckets['exact5'][0]}")

        floor = inject_buckets(None)
        print(f"inject set n={len(inject_set)} "
              f"(syl3-6 sentences + targeted exact>=5)")
        print(f"inject no-correction (floor): {bucket_line(floor)}")
        for penalty in (1500, 2600, 4000):
            buckets = inject_buckets(penalty)
            flips, c1, c5, corr5, reserved, displaced = \
                clean_stats(penalty)
            print(f"inject penalty={penalty} shipped-gates"
                  f"(merge_gap={MERGE_GAP}, reserve_gap<={RESERVE_GAP})"
                  f": {bucket_line(buckets)}; clean top1={c1} "
                  f"top5={c5} flips={flips} "
                  f"corr_in_top5={corr5}/{len(ranked)} "
                  f"reserved={reserved} exact5_displaced={displaced}")
        # Merge-gate sweep at the shipped penalty, reserve off
        # so the merge effect is isolated: corrected sentences
        # join the beam lane only when clean_best - corr_best
        # <= merge_gap. None = always merge (pre-gate).
        for merge_gap in (1000, 1500, 2000, 2600, 3000, None):
            buckets = inject_buckets(2600, reserve_mode="none",
                                     merge_gap=merge_gap)
            flips, c1, c5, corr5, reserved, displaced = \
                clean_stats(2600, reserve_mode="none",
                            merge_gap=merge_gap)
            print(f"merge_gap={merge_gap}: {bucket_line(buckets)}; "
                  f"clean top1={c1} top5={c5} flips={flips} "
                  f"corr_in_top5={corr5}/{len(ranked)}")
        # Reserve-gate sweep at the shipped merge gate: score
        # gate against min(clean best, exact#5 on sentence
        # scale), replacing exact #5 when no disposable slot.
        # Controls are literal: "none" never reserves,
        # "unconditional" always overwrites position 5.
        for label, gap, mode in (
                ("none", RESERVE_GAP, "none"),
                ("gated gap<=0", 0, "gated"),
                ("gated gap<=1000", 1000, "gated"),
                ("gated gap<=1500", 1500, "gated"),
                ("gated gap<=2000", 2000, "gated"),
                ("gated gap<=2600", 2600, "gated"),
                ("gated gap<=3000", 3000, "gated"),
                ("gated gap<=4000", 4000, "gated"),
                ("gated gap<=6000", 6000, "gated"),
                ("unconditional", RESERVE_GAP, "unconditional")):
            buckets = inject_buckets(2600, reserve_gap=gap,
                                     reserve_mode=mode)
            flips, c1, c5, corr5, reserved, displaced = \
                clean_stats(2600, reserve_gap=gap, reserve_mode=mode)
            print(f"reserve {label}: {bucket_line(buckets)}; "
                  f"clean top5={c5} corr_in_top5={corr5}"
                  f"/{len(ranked)} reserved={reserved} "
                  f"exact5_displaced={displaced}")
        # Expansions: unified beam (clean+corrected, one dp) vs
        # clean-only beam, same sentence samples. The engine runs
        # correction only for 3+ syllables; report both subsets.
        for label, subset in (
                ("all", sent),
                ("syl>=3", [s for s in sent
                            if len(s["code"]) >= 6])):
            st_clean = {"expansions": 0, "calls": 0}
            st_uni = {"expansions": 0, "calls": 0}
            for s in subset:
                beam(s["code"], by_code, args.boundary, {},
                     overlay, stats=st_clean)
                beam_corrected(s["code"], by_code, args.boundary,
                               overlay, 2600, {1, 2},
                               stats=st_uni)
            c = st_clean["expansions"] / max(st_clean["calls"], 1)
            u = st_uni["expansions"] / max(st_uni["calls"], 1)
            print(f"expansions/sentence {label}: clean={c:.0f} "
                  f"unified={u:.0f} ratio={u / c:.2f}x")


if __name__ == "__main__":
    main()
