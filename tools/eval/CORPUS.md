# 真实语料评测集 corpus_samples.jsonl

与手写集 `samples.jsonl` 并列的真实语料标尺：2300 条，全部从公开中文语料抽取，
没有自拟句子。构建脚本 `tools/build_eval_corpus.py`，本文记录来源、许可证、
过滤规则与构造偏差。**看这个集的 top1 数字之前先读「构造偏差」一节**——它和
手写集的数字不可直接比较，价值在同一集内的相对比较（改排序前后、加不加
bigram/增量包）。

## 运行命令

```sh
python3 tools/build_eval_corpus.py --db /tmp/natural-2026.12.14.1.db
# 只用下载缓存重跑（默认缓存 /tmp/shuangpin-eval-corpus-cache）：
python3 tools/build_eval_corpus.py --db /tmp/natural-2026.12.14.1.db --offline
# 评测（格式与 samples.jsonl 相同，eval_rank 直接可用）：
python3 tools/eval_rank.py --db /tmp/natural-2026.12.14.1.db \
    --samples tools/eval/corpus_samples.jsonl
```

配额可用 `--tatoeba/--ud-gsd/--zhwiki` 调，种子 `--seed`（默认 20261214）。

## 来源与配比

下载日期均为 2026-12-14。

| source | 条数 | 占比 | 原始规模 | 过滤后候选池 |
|---|---|---|---|---|
| tatoeba | 1050 | 45.7% | 89397 句 | 49233 段 |
| ud-gsd | 450 | 19.6% | 4997 句 | 6884 段 |
| zhwiki | 800 | 34.8% | 707 篇条目导语 | 2096 段 |
| 合计 | 2300 | 100% | | |

配比理由：Tatoeba 是唯一口语/日常语料，给最大份额；UD GSD 的 genre 同样是
wiki 文本，与 zhwiki 合计（书面语）控制在约一半。

### tatoeba

- URL: https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2
- 许可证: CC BY 2.0 FR（https://tatoeba.org/en/downloads）
- 上游是滚动周更导出、无版本号；本次下载文件 1261971 字节，
  sha256 `1cd5a2b08087461ca741ebc99241356d48991a667c73f67333e988426245ed7a`
  （导出文件 Last-Modified 2026-12-12）。脚本每次运行都打印实际下载的
  sha256，换了导出文件能看出来。
- cmn 语料简繁混杂（贡献者自发），靠下面的词库覆盖过滤留下简体段。

### ud-gsd

- 用的是简体版 UD_Chinese-GSDSimp，不是原版 GSD：原版是繁体树库，
  GSDSimp 是 UD 项目自己的简体转换版（OpenCC + 人工修正），与本键盘
  输入的简体一致。source 字段仍记 `ud-gsd`。
- URL: https://raw.githubusercontent.com/UniversalDependencies/UD_Chinese-GSDSimp/b79a1c2f7ba7f9b264808d91c6886a67b7f847a3/zh_gsdsimp-ud-{train,dev,test}.conllu
  （钉死 commit b79a1c2，train/dev/test 三份全用——这是评测集不是训练集，
  但若将来 gram/bigram 模型拿 UD/wiki 文本训练过，要注意污染，见偏差节）
- 许可证: CC BY-SA 4.0
- 文件 sha256: train `afa9d230acde5173c779d9a1b270a1da0c2174df47fbc74151c4c9958d113d02`，
  dev `bd494a95dc3ba35005141daf44f35f51b5bc3497c6921fc2af419313e01857b1`，
  test `5af5c5b74afb334f2d4f6e95e32764a22569c809726edaa2be59761616452f0b`
- 取 CoNLL-U 的 `# text =` 行。

### zhwiki

- 全量 dump（zhwiki-latest-pages-articles.xml.bz2）压缩后 1GB 以上，
  不适合进评测构建流程，改走官方 MediaWiki API 抽取：
  `generator=allpages` 按标题字典序开确定性窗口（起点
  U+4E00 + round*0x200 + i*0x400，i=0..31，每窗 20 篇）+
  `prop=extracts&explaintext=1&exintro=1&uselang=zh-hans` 取条目导语
  纯文本。候选池不够配额 1.3 倍时自动开下一轮错位窗口；本次跑了
  2 轮共 64 窗、707 篇有导语的条目。
- API: https://zh.wikipedia.org/w/api.php
- 许可证: CC BY-SA（中文维基百科文本，CC BY-SA 4.0 / GFDL 双许可）
- 注意：API 读的是活维基，条目被编辑后重跑结果会漂移；脚本把每个窗口的
  响应缓存下来，`--offline` 重跑与本次逐字一致（已实测 diff 无差异）。

## 过滤与抽样规则（三源一致）

1. 文本按标点与空白切段（，。！？；：、…—·「」『』（）《》〈〉【】“”‘’
   及 ASCII 标点）。Tatoeba 一行一句，切段后通常就是整句；UD/zhwiki
   句子长，切出来的是分句/片段。这一不对称是已知偏差，见下。
2. 段长 4–12 字；全为 CJK 统一汉字（U+4E00–U+9FFF）；
   每字在基础库（本次 `/tmp/natural-2026.12.14.1.db`，7896 字有码）
   有 2 字母码。
3. 与 `samples.jsonl` 已有 expect 文本重复的段排除（构建时该文件
   240 行、238 个唯一 expect），两集不重复计数。
4. 全局去重，跨源重复按 tatoeba → ud-gsd → zhwiki 顺序归属先到者。
5. 确定性抽样：候选池排序后用固定种子洗牌（20261214，三源 +0/+1/+2），
   按洗牌顺序取满配额。池与种子不变则结果不变；池不够配额时脚本
   直接报错退出，不凑数。

## 编码方式

每字取基础库中**最高分**的 2 字母码，与 `tools/eval_rank.py` 的
`load_db` 里 `char_code` 逻辑完全一致（同一查询顺序、同分先到者胜），
也与手写集 `--generate` 的编码一致。没用 pypinyin：与现有管线同口径
优先，代价是多音字偏差（见下）。

## 句长分布

| 长度 | tatoeba | ud-gsd | zhwiki | 合计 |
|---|---|---|---|---|
| 4 | 101 | 67 | 159 | 327 |
| 5 | 138 | 40 | 137 | 315 |
| 6 | 150 | 60 | 117 | 327 |
| 7 | 161 | 45 | 82 | 288 |
| 8 | 135 | 53 | 63 | 251 |
| 9 | 136 | 50 | 78 | 264 |
| 10 | 99 | 53 | 68 | 220 |
| 11 | 75 | 43 | 50 | 168 |
| 12 | 55 | 39 | 46 | 140 |

均匀抽样（不对长度分层），分布即各源候选池的自然分布：zhwiki 偏短
（导语里短分句多）、Tatoeba 峰值在 7 字。

## 构造偏差（读数字前必读）

- **多音字固定最高分读音**：编码不看上下文。2300 条里 1703 条（74.0%）
  含至少一个在基础库里有多个码（即多个音节读音）的字——这是暴露上限，
  不是错误率：最高分读音在多数上下文里恰好是对的，但「行/长/重/还/乐」
  一类字在具体句中读另一个音时，code 与真人会敲的码不同，这类条目
  对排序器是不公平的扣分，且无法靠排序改进挽回。手写集有同样的偏差，
  口径一致，但真实语料里多音字密度更高。
- **片段而非整句**（ud-gsd/zhwiki）：expect 是分句片段，可能以
  「的/有/在」结尾（如「一些英语批评者对他的贫乏」「在日语中有」），
  作为独立首选候选不自然；也没有跨段上下文，bigram/整句加成在
  真实打字中能吃到的上下文在这里吃不到。Tatoeba 段多为整句，
  三源难度不可直接横比。
- **书面语偏向**：ud-gsd + zhwiki 占 54%，且都是百科语体（定义句、
  专名、地名、物种名多）；Tatoeba 是翻译句为主（多译自英/日语，
  有翻译腔与外国人名，如「托马斯小姐教我们历史」），也不是真实
  聊天记录。日常口语覆盖仍靠手写集。
- **纯汉字 + 4–12 字过滤**：含数字、拉丁字母、内部标点的真实输入
  全部不在集内；12 字以上长句整句输入不测。混输、纠错、简拼、
  前缀等车道不在本集范围（kind 全为 rank）。
- **词库覆盖过滤的双向作用**：含生僻字/繁体字的段被整段丢弃，
  一方面保证每条都可编码、且自动滤掉繁体段；另一方面候选池偏向
  「词库已经覆盖的词汇」，对词库外文本的泛化会被高估。
- **zhwiki 窗口抽样**：按标题首字码位开窗，标题以拉丁字母/数字
  开头的条目进不来；只取导语（定义式首句偏多）；重定向/消歧义页的
  套话段（如「别名重定向」类）去重后至多留一条；`uselang=zh-hans`
  做过繁简转换，转换用词与原文可能有出入。
- **均匀抽样不按频率加权**：每个唯一段等权，真实打字里高频句式
  的权重被低估、低频专名段被高估。
- **潜在训练污染**：若 gram/bigram/重排模型用过维基或 UD 文本训练，
  ud-gsd/zhwiki 两部分（54%）的分数会虚高；比较模型改动时留意
  tatoeba 子集是否同向。

## 与旧集 samples.jsonl 的关系

旧集是手写日常句 + 回归标记（构建时 240 行：228 条 sentence-list、
6 条 regression rank、5 条 marker、1 条 user；任务背景里说的 235 条
是并行改动前的数字）。旧集管「日常句与已知回归点别退步」，本集管
「没见过的真实文本上排序泛化如何」。两集 expect 已去重互斥；
本集全是 kind=rank、无 marker。两集 top1 数字口径不同（语体、片段、
多音字密度都不同），不要拼成一个总分，也不要拿本集数字和旧集的
171/235 一类数字比高低。

## 构建时基线（仅作格式自检与量级参考）

2026-12-14，`eval_rank.py` 当时默认值（boundary=9750, keep=4,8,4,4），
只用基础库、无增量包、无 bigram：

- 全集 top1 968/2300（42.1%），top5 1403/2300（61.0%），约 14 秒跑完
- tatoeba top1 607/1050（57.8%），top5 80.5%
- ud-gsd top1 144/450（32.0%），top5 52.0%
- zhwiki top1 217/800（27.1%），top5 40.5%

书面语两源明显低于口语源，与上面的偏差分析一致（片段、专名、多音字）。
这组数字的用途是以后同集同口径对比，不是质量结论。

## 许可证归属

corpus_samples.jsonl 是上述三源文本的片段汇编：Tatoeba 部分 CC BY 2.0 FR，
UD GSDSimp 部分 CC BY-SA 4.0，zhwiki 部分 CC BY-SA。再分发时保留本文的
来源与许可证说明；含 SA 部分的衍生分发注意 share-alike。
