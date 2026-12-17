#!/usr/bin/env python3
"""Build Keyboard/poetry_lines.txt (poetry next-line association).

Source: https://github.com/chinese-poetry/chinese-poetry (MIT License).
Subset, in priority order (earlier source wins anchor collisions):
  1. mengxue/tangshisanbaishou.json  Tang shi san bai shou (t2s)
  2. mengxue/qianjiashi.json         Qian jia shi (t2s)
  3. ci.song.*.json                  top 600 by rank/ci baidu count
  4. shijing.json                    Shi jing
  5. nalan ci collection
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
OUT = os.path.join(ROOT, "Keyboard", "poetry_lines.txt")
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


SOURCES = [
    ("tang300", lambda: poems_mengxue("蒙学/tangshisanbaishou.json")),
    ("qianjiashi", lambda: poems_mengxue("蒙学/qianjiashi.json")),
    ("ci-top%d" % CI_TOP, poems_ci_top),
    ("shijing", poems_shijing),
    ("nalan", poems_nalan),
]


def main():
    # anchor -> {next_text: (whole_rank, src, seq, next+punct)}
    candidates = {}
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
                if 4 <= len(seg) <= 7:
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
                for k in range(MIN_ANCHOR, len(cur) + 1):
                    anchor = cur[-k:]
                    whole_rank = 0 if k == len(cur) else 1
                    bucket = candidates.setdefault(anchor, {})
                    key = (whole_rank, src_index, seq)
                    if nxt not in bucket or key < bucket[nxt][:3]:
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
    lines = ["%s\t%s" % (anchor, nxt)
             for anchor in sorted(pairs, key=lambda s: s.encode("utf-8"))
             for nxt in pairs[anchor]]
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    for line in stats:
        print(line)
    n3 = sum(1 for a in pairs if len(a) == 3)
    print("%d anchors (%d 2-char prefix, %d 3-char), %d lines, "
          "%d bytes -> %s"
          % (len(pairs), n2, n3, len(lines), os.path.getsize(OUT), OUT))


if __name__ == "__main__":
    main()
