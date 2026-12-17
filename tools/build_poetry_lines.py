#!/usr/bin/env python3
"""Build the poetry download pack (next-line association).

Sources: https://github.com/chinese-poetry/chinese-poetry (MIT
License; the poems themselves are public domain) -- full
collection, in priority order (earlier source wins anchor
collisions, so famous lines keep their next line):
  1. mengxue/tangshisanbaishou.json  Tang shi san bai shou (t2s)
  2. mengxue/qianjiashi.json         Qian jia shi (t2s)
  3. ci.song.*.json                  top 600 by rank/ci baidu count
  4. shijing.json                    Shi jing
  5. nalan ci collection
  6. yuefu / Northern-dynasties folk songs (zh.wikisource.org,
     public domain; chinese-poetry has no yuefu directory --
     this is where 敕勒歌/木兰辞/孔雀东南飞 come from)
  7. chuci, caocao, wudai (huajianji + nantang), yuanqu,
     mengxue rhymed primers (shenglvqimeng/qianziwen/sanzijing)
  8. ci.song.*.json                  all remaining Song ci
  9. poet.tang.*.json                all Tang poems (~55k)
 10. poet.song.*.json                all Song poems (~260k)
Excluded: prose collections （四书五经/论语/幽梦影/古文观止 etc --
not poetry, would only add mis-trigger anchors), 御定全唐詩 and
水墨唐诗 (duplicates of poet.tang), author/rank metadata.
Delivery is the dictionary-pack channel only (catalog kind
"poetry"): no poetry data is bundled in the app or keyboard
extension. The pack merges the famous-source anchors (suffix
+ 2-char prefix) with the full collection; the famous subset
is also written to dict-src/ for inspection.
Traditional sources are converted with OpenCC t2s
(pip install --target dict-src/pylibs opencc-python-reimplemented).
Source files are cached under dict-src/poetry/ (gitignored) and
downloaded on first run.

Output: one "anchor<TAB>next" pair per line, sorted by anchor in
UTF-8 byte order so the keyboard can binary-search the memory-mapped
file (same pattern as en_words.txt). For every adjacent segment pair
(S -> N) in a poem, anchors are every suffix of S with length >= 3
(the whole line and its >=3-char tail), so typing the full line or
its last 3+ chars both offer the next line (3-char segments such as
君不见 / 浪淘尽 included). Segments are split on punctuation, kept
only when all-Han; anchor segment 3..14 chars, next 3..14. At most
4 next lines per anchor, at most 2 for 3-char anchors (ambiguity
control: short tails collide with everyday word endings). Next
lines carry punctuation by position in the poem: ， mid-poem,
。 only on the final segment. Whole-segment anchors outrank
suffix collisions （君不见 -> 黄河之水天上来， not the suffix of
云中君不见）.
2-char anchors are prefix completions only （春眠 -> 不觉晓，):
admitted only when the remainder is unique across the whole subset,
first seen in tang300/qianjiashi, and the anchor is not an everyday
word (EVERYDAY_2CHAR_EXCLUDE, derived 2026-12-17 from the unified
dictionary: admitted anchors with word score >= 4500). 2-char
suffix anchors are not stored: ambiguity and volume.
"""
import json
import os
import re
import sys
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC_DIR = os.path.join(ROOT, "dict-src", "poetry")
OUT = os.path.join(ROOT, "dict-src", "poetry_famous.txt")
# Full-collection pack for the dictionary channel upload:
# famous-source anchors (OUT subset) merged with ci-rest/
# poet-tang/poet-song whole-segment anchors. dict-src/ is
# gitignored; nothing here enters the app bundle.
PACK_OUT = os.path.join(ROOT, "dict-src", "poetry_pack.txt")
RAW = "https://raw.githubusercontent.com/chinese-poetry/chinese-poetry/master/"
CI_TOP = 600
MAX_NEXT_PER_ANCHOR = 4
MAX_NEXT_PER_3CHAR_ANCHOR = 2
MIN_ANCHOR = 3
EVERYDAY_2CHAR_EXCLUDE = frozenset(
    "一体 一剑 一封 一岁 一滴 一览 一路 万户 三军 三千 三年 三日 上将 下方 下有 下来 不受 不尽 不必 不把 不胜 不重 不问 世人 世界 世间 东路 丞相 两个 中天 中有 九天 乡村 书记 云中 五千 五色 今年 仙桃 会向 传闻 佳节 侍女 偶然 先期 公主 六年 关中 关门 其中 其余 其间 养成 军中 冬至 几处 出行 分手 到来 刺绣 前年 匈奴 化为 北极 十六 升天 南朝 南极 卧龙 即从 去世 又向 双飞 同学 同居 同时 后宫 后有 后来 哭声 唯有 商人 四座 四角 国家 在地 在天 地下 壮士 大将 大汉 大漠 大雪 天明 天花 奈何 姊妹 嫦娥 孔明 字体 安置 宝剑 宫殿 家家 射杀 尘埃 屈原 屏风 山口 崎岖 已经 平分 平台 并作 庐山 开国 弟兄 弟子 弹琴 往往 循环 微风 心有 情人 情怀 惊呼 我家 我本 战场 战士 户外 所得 才可 才有 扶持 报答 报道 指挥 散发 散步 整顿 断绝 新人 新知 方丈 旅馆 日光 时有 昆明 星辰 晚年 更有 更深 曾为 月光 有约 朱雀 村庄 来去 树木 梦见 欢笑 步行 每日 每逢 水流 水深 水滴 汉朝 江淮 洗手 流出 流落 浩劫 海鸥 涂抹 温泉 潜心 灌木 烽火 玲珑 珊瑚 理会 生涯 生长 白沙 百般 皇家 相亲 相望 眼看 眼见 睡觉 知音 空中 繁星 红叶 红豆 纵横 经历 群山 翡翠 翻身 老大 背后 能以 自小 至尊 艰难 花冠 花木 苦心 荆门 葡萄 蔬果 蜡烛 蜻蜓 血色 行军 裁缝 西施 解释 诸侯 诸葛 路上 路旁 踪迹 身上 轻薄 远近 迟迟 逍遥 遗言 金山 银河 长大 长沙 长者 阴阳 难于 青春 风云 风头 风景 飘扬 飘飘 香烟 驱车 高明 黄山 齐鲁"
    .split())

sys.path.insert(0, os.path.join(ROOT, "dict-src", "pylibs"))
try:
    from opencc import OpenCC
    _cc = OpenCC("t2s")

    def t2s(text):
        return _cc.convert(text)
except ImportError:
    def t2s(text):
        raise SystemExit(
            "OpenCC missing: pip install --target dict-src/pylibs "
            "opencc-python-reimplemented")

HAN = re.compile(r"^[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]+$")
SPLIT = re.compile(
    r"[，。；？！、：·…—「」『』《》〈〉“”‘’\"'()（）\[\]【】\s]+")


def fetch(rel_path):
    """Download (once) a repo file into dict-src/poetry/, return path."""
    name = rel_path.replace("/", "_")
    path = os.path.join(SRC_DIR, name)
    if not os.path.exists(path):
        os.makedirs(SRC_DIR, exist_ok=True)
        url = RAW + urllib.parse.quote(rel_path)
        print("download", rel_path)
        with urllib.request.urlopen(url, timeout=60) as resp:
            data = resp.read()
        with open(path, "wb") as f:
            f.write(data)
    return path


def load(rel_path):
    with open(fetch(rel_path), encoding="utf-8") as f:
        return json.load(f)


SEG_RE = re.compile(
    r"[^，。；？！、：·…—「」『』《》〈〉“”‘’\"\'()（）\[\]【】\s]+")


def segments(paragraphs, convert=False):
    """[(segment, punct)] with punct normalized from the source
    delimiter after the segment: 。 for 。；？！, ， for ，、：,
    None when the source has no punctuation there."""
    segs = []
    for para in paragraphs:
        if convert:
            para = t2s(para)
        matches = list(SEG_RE.finditer(para))
        for i, m in enumerate(matches):
            seg = m.group()
            if not HAN.match(seg):
                continue
            end = matches[i + 1].start() if i + 1 < len(matches) \
                else len(para)
            delim = para[m.end():end]
            if any(c in delim for c in "。；？！"):
                punct = "。"
            elif any(c in delim for c in "，、："):
                punct = "，"
            else:
                punct = None
            segs.append((seg, punct))
    return segs


def _paragraph_strings(items):
    # Some entries nest sub-poems ({subchapter, paragraphs}) inside
    # the paragraphs list (qianjiashi multi-part poems).
    out = []
    for item in items:
        if isinstance(item, str):
            out.append(item)
        elif isinstance(item, dict):
            out.extend(_paragraph_strings(item.get("paragraphs", [])))
    return out


def poems_mengxue(rel_path):
    data = load(rel_path)
    for group in data["content"]:
        for poem in group["content"]:
            yield segments(_paragraph_strings(poem["paragraphs"]),
                           convert=True)


def poems_ci_top():
    poems, ranks = [], []
    for start in range(0, 22000, 1000):
        try:
            batch = load("宋词/ci.song.%d.json" % start)
            rank = load("rank/ci/ci.song.rank.%d.json" % start)
        except Exception:
            continue
        # Rank files trail the ci files by a couple of entries in
        # the last batch; align per batch.
        n = min(len(batch), len(rank))
        poems.extend(batch[:n])
        ranks.extend(rank[:n])
    order = sorted(range(len(poems)),
                   key=lambda i: ranks[i].get("baidu", 0), reverse=True)
    for i in order[:CI_TOP]:
        yield segments(poems[i]["paragraphs"])


def poems_shijing():
    for poem in load("诗经/shijing.json"):
        yield segments(poem["content"])


def poems_nalan():
    for poem in load("纳兰性德/纳兰性德诗集.json"):
        yield segments(poem["para"])



def poems_generic(rel_path, key="paragraphs", convert=True):
    for poem in load(rel_path):
        if isinstance(poem, dict):
            yield segments(
                _paragraph_strings(poem.get(key, [])),
                convert=convert)


def poems_ci_rest():
    poems, ranks = [], []
    for start in range(0, 22000, 1000):
        try:
            batch = load("宋词/ci.song.%d.json" % start)
            rank = load("rank/ci/ci.song.rank.%d.json" % start)
        except Exception:
            continue
        n = min(len(batch), len(rank))
        poems.extend(batch[:n])
        ranks.extend(rank[:n])
    order = sorted(range(len(poems)),
                   key=lambda i: ranks[i].get("baidu", 0), reverse=True)
    for i in order[CI_TOP:]:
        yield segments(poems[i]["paragraphs"])


def poems_poet(kind):
    # poet.tang.0..57000 / poet.song.0..254000, 1000 per file;
    # stop after two consecutive missing batches.
    missing = 0
    start = 0
    while missing < 2:
        try:
            batch = load("全唐诗/poet.%s.%d.json" % (kind, start))
            missing = 0
        except Exception:
            missing += 1
            start += 1000
            continue
        for poem in batch:
            yield segments(
                _paragraph_strings(poem.get("paragraphs", [])),
                convert=True)
        start += 1000


YUEFU_TITLES = [
    "敕勒歌", "木蘭詩", "孔雀東南飛", "長歌行 (青青園中葵)",
    "日出東南隅行", "十五從軍征", "西洲曲", "上邪", "孤兒行",
    "飲馬長城窟行 (蔡邕)", "江南", "采蓮曲", "子夜四時歌",
    "懊儂歌", "烏夜啼", "莫愁樂", "估客樂", "襄陽樂",
]


def _wikitext_poem(wikitext):
    m = re.search(r"<poem[^>]*>(.*?)</poem>", wikitext, re.S)
    if m:
        text = m.group(1)
    else:
        m = re.search(r"<onlyinclude>(.*?)</onlyinclude>",
                      wikitext, re.S)
        text = m.group(1) if m else ""
    # -{zh-hans:X;zh-hant:Y}- -> X
    text = re.sub(r"-\{zh-hans:([^;}]*)[^}]*\}-", r"\1", text)
    text = re.sub(r"\{\{[^}]*\}\}", "", text)
    text = re.sub(r"<[^>]+>", "\n", text)
    text = re.sub(r"\[\[[^\]|]*\|([^\]]*)\]\]", r"\1", text)
    text = re.sub(r"\[\[([^\]]*)\]\]", r"\1", text)
    return [line.strip() for line in text.splitlines()
            if line.strip()]


def poems_yuefu():
    import json as _json
    import urllib.parse
    import urllib.request
    for title in YUEFU_TITLES:
        name = "wikisource_" + title.replace("/", "_") + ".json"
        path = os.path.join(SRC_DIR, name)
        if not os.path.exists(path):
            os.makedirs(SRC_DIR, exist_ok=True)
            url = ("https://zh.wikisource.org/w/api.php"
                   "?action=parse&prop=wikitext&redirects=1"
                   "&format=json&page="
                   + urllib.parse.quote(title))
            print("download wikisource", title)
            req = urllib.request.Request(
                url, headers={"User-Agent": "poetry-build/1.0"})
            try:
                with urllib.request.urlopen(req, timeout=60) as resp:
                    data = resp.read()
            except Exception as e:
                print("skip yuefu", title, e)
                continue
            with open(path, "wb") as f:
                f.write(data)
        with open(path, encoding="utf-8") as f:
            payload = _json.load(f)
        wikitext = (payload.get("parse", {})
                    .get("wikitext", {}).get("*", ""))
        lines = _wikitext_poem(wikitext)
        if lines:
            yield segments(lines, convert=True)
        else:
            print("skip yuefu (no poem text)", title)


def poems_mengxue_rhymed():
    for rel in ("蒙学/shenglvqimeng.json",
                "蒙学/qianziwen.json",
                "蒙学/sanzijing-new.json"):
        try:
            data = load(rel)
        except Exception:
            continue
        paras = data.get("paragraphs") or data.get("content") or []
        yield segments(_paragraph_strings(paras), convert=True)


SOURCES = [
    ("tang300", lambda: poems_mengxue("蒙学/tangshisanbaishou.json")),
    ("qianjiashi", lambda: poems_mengxue("蒙学/qianjiashi.json")),
    ("ci-top%d" % CI_TOP, poems_ci_top),
    ("shijing", poems_shijing),
    ("nalan", poems_nalan),
    ("yuefu-wikisource", poems_yuefu),
    ("chuci", lambda: poems_generic("楚辞/chuci.json", "content")),
    ("caocao", lambda: poems_generic("曹操诗集/caocao.json")),
    ("huajianji", lambda: (
        seg for juan in "123456789x"
        for seg in poems_generic(
            "五代诗词/huajianji/huajianji-%s-juan.json" % juan))),
    ("nantang", lambda: poems_generic(
        "五代诗词/nantang/poetrys.json")),
    ("yuanqu", lambda: poems_generic("元曲/yuanqu.json")),
    ("mengxue-rhymed", poems_mengxue_rhymed),
    ("ci-rest", poems_ci_rest),
    ("poet-tang", lambda: poems_poet("tang")),
    ("poet-song", lambda: poems_poet("song")),
]


def main():
    # anchor -> {next_text: (whole_rank, src, seq, next+punct)}
    candidates = {}
    # Full-collection anchors: anchor -> next+punct, first wins.
    full_candidates = {}
    seq = 0
    stats = []
    # 2-char prefix candidates: anchor -> set of remainders,
    # first source index, first-seen remainder+punct value.
    pref_remainders = {}
    pref_first_src = {}
    pref_value = {}
    for src_index, (name, gen) in enumerate(SOURCES):
        n_poems = n_pairs = 0
        for segs in gen():
            n_poems += 1
            for seg_index, (seg, _punct) in enumerate(segs):
                # 2-char prefix admission unchanged: uniqueness
                # judged within the famous sources only, or the
                # full collection would revoke 春眠/床前.
                if src_index <= 1 and 4 <= len(seg) <= 7:
                    anchor = seg[:2]
                    pref_remainders.setdefault(anchor, set()).add(seg[2:])
                    if anchor not in pref_first_src:
                        pref_first_src[anchor] = src_index
                        pref_value[anchor] = seg[2:] + (
                            "。" if seg_index == len(segs) - 1 else "，")
            for i, ((cur, _), (nxt, nxt_punct)) in enumerate(
                    zip(segs, segs[1:])):
                if not (3 <= len(cur) <= 14 and 3 <= len(nxt) <= 14):
                    continue
                if cur == nxt:
                    continue
                n_pairs += 1
                seq += 1
                is_last = i + 2 == len(segs)
                nxt_punctuated = nxt + ("。" if is_last else "，")
                if src_index >= 6:
                    # Full collection: whole segment only.
                    if len(cur) >= 4 and cur not in candidates \
                            and cur not in full_candidates:
                        full_candidates[cur] = nxt_punctuated
                    continue
                for k in range(MIN_ANCHOR, len(cur) + 1):
                    anchor = cur[-k:]
                    whole_rank = 0 if k == len(cur) else 1
                    bucket = candidates.setdefault(anchor, {})
                    key = (whole_rank, src_index, seq)
                    if nxt in bucket:
                        if key < bucket[nxt][:3]:
                            bucket[nxt] = key + (nxt_punctuated,)
                        continue
                    # Cap-aware: sources run in priority order,
                    # so once a bucket holds cap entries a later
                    # entry can only enter by beating the worst
                    # kept key (whole-segment over suffix).
                    # Keeps full-collection memory bounded.
                    cap = (MAX_NEXT_PER_3CHAR_ANCHOR
                           if len(anchor) == 3
                           else MAX_NEXT_PER_ANCHOR)
                    if len(bucket) >= cap:
                        worst = max(bucket, key=lambda n: bucket[n][:3])
                        if key >= bucket[worst][:3]:
                            continue
                        del bucket[worst]
                    bucket[nxt] = key + (nxt_punctuated,)
        stats.append("%s: %d poems, %d segment pairs"
                     % (name, n_poems, n_pairs))
    pairs = {}
    for anchor, bucket in candidates.items():
        cap = (MAX_NEXT_PER_3CHAR_ANCHOR if len(anchor) == 3
               else MAX_NEXT_PER_ANCHOR)
        ordered = sorted(bucket.values())
        pairs[anchor] = [value for *_key, value in ordered[:cap]]
    n2 = 0
    for anchor, remainders in pref_remainders.items():
        if (len(remainders) == 1 and pref_first_src[anchor] <= 1
                and anchor not in EVERYDAY_2CHAR_EXCLUDE):
            pairs[anchor] = [pref_value[anchor]]
            n2 += 1
    pack_pairs = dict(pairs)
    for anchor, value in full_candidates.items():
        if anchor not in pack_pairs:
            pack_pairs[anchor] = [value]
    for line in stats:
        print(line)
    for label, table, out in (("famous", pairs, OUT),
                              ("pack", pack_pairs, PACK_OUT)):
        lines = ["%s\t%s" % (anchor, nxt)
                 for anchor in sorted(
                     table, key=lambda s: s.encode("utf-8"))
                 for nxt in table[anchor]]
        with open(out, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(lines) + "\n")
        n3 = sum(1 for a in table if len(a) == 3)
        print("%s: %d anchors (%d 2-char prefix, %d 3-char), "
              "%d lines, %d bytes -> %s"
              % (label, len(table), n2, n3, len(lines),
                 os.path.getsize(out), out))


if __name__ == "__main__":
    main()
