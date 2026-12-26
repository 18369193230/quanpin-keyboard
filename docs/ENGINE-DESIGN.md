# 新引擎代码方案：自维护 librime + 纠错融进匹配层

> 状态：方案定稿待用户确认（2026-12-26）。用户拍板：基于 librime 自己维护一份、
> 把纠错融进去；维护改过的无所谓，要功能不追新；先定方案，不急着开工。
> 2026-12-26 增补代码要求：不铺摊子、与旧引擎完全切割、日志标引擎（§0.1/§3.1/§6.1）。
> 2026-12-26 纠正：旧引擎代码不是不留，是不要和新代码发生纠葛——只做备份归档，
> 不编译进 App、不参与构建与运行；备份保持完整可恢复编译，新方案行不通再复用回来，
> 期间零纠葛（§6.1）。
> 本文只定方案，不改任何生产代码。选型依据见 `ENGINE-REPLACEMENT.md`；
> 需求/纪律见 `REQUIREMENTS.md`、`DESIGN.md`、`DEVELOPMENT.md` 第 9–11 节、
> `regression-checklist.md`。与旧文档冲突处以本文为准（引擎部分），其余不变。

## 0. 一句话方案

**锁定 librime 1.17.0 自维护 fork，只换「码→候选」一层：在 librime 的
音节图（syllabifier）匹配层加编辑边，邻键/漏键/多键/颠倒四类纠错与
exact/简拼/模糊音在同一张图、同一 log 量表里竞争；UI、手感、联想、云端、
rerank、学习 pin、计算器、剪贴板、词库 manifest 通道全部保留，引擎通过
一个结构化候选接口喂现有合并层。旧引擎代码只做备份归档、与新代码零纠葛
（不编译进 App、不参与构建与运行，§6.1），验证靠离线同集对照门+真机，
不靠开关回退。**

前提假设（地基审查，先写明，错了方案作废重议）：

1. librime 的音节图+词图（syllable graph → dictionary lookup → poet 组句）
   能承载我们的候选生成，纠错只需在图上加边，不需要改词库格式和组句算法。
   若离线原型证明加边后 poet/用户词典路径绕不过纠错边，此假设错。
2. 万象词库+octagram 语法模型的质量 ≥ 现合并大包（同集对照验，不预设）。
3. librime+万象在键盘扩展内的常驻内存能压进现平台（allocated 68.1MB 一带）。
   Hamster 在 App Store 跑着是存在性证明，但我们的词库规模和外壳
   （rerank 模型、联想、展开池）叠加后要实测，超了裁词库层、不砍功能。
4. 候选接口能拿到结构化特征（分数、覆盖、编辑类型、学习量），
   现合并层/rerank/展示纪律不用推倒重写，只换分数尺度标定。

### 0.1 代码硬约束（用户 2026-12-26 亲定）

1. **不铺摊子**：本仓自有代码（Swift 桥接+合并层改动+fork 补丁）
   净行数目标不增反降——旧引擎主体退出运行路径（备份归档、不编译，
   §6.1）的量级远大于新增桥接与补丁；行数口径按参与构建的自有代码计，
   备份目录不计入也不许借归档藏新代码。逐批汇报行数增减，
   净增与修复规模不相称即停下先评审删铺。
   fork 补丁只改 §2.1 清单内的文件，清单外改动须先说明必要性。
2. **复用优先**：候选合并去重、展示序纪律、内存回收/trim、缓存注册、
   学习存储、联想准入、黄云合并、rerank 执行线、词库下载/manifest
   通道全部复用已验证机制，只换数据来源；平行实现一律删掉改复用，
   不加适配层。双拼/全拼共用一套机制，差异只在 schema 与常数表。
3. **新方法/新状态必要性证明**：新增方法、新状态、新缓存、新设置键
   逐项写明现有机制为什么不够，汇报时列行数与理由；能用现有字段/
   机制表达的不新增。引擎选择开关这类兼容状态明确不新增（§6.1）。
4. **日志打好**：每份日志必须能看出用的什么引擎（§3.1 字段清单），
   引擎名+版本+词库包版本进日志头与 owners 行，候选来源可区分；
   阶段样本量与 compute 同量级对账，归属缺口先补测量再谈优化。

## 1. 版本锁定与 fork 形态

### 1.1 锁定版本：librime 1.17.0

- 选 1.17.0（2026-06 发布）的理由：功能够用且已沉淀半年。纠错需要的
  地基它都有——1.16 起 calculus 拼写运算有容错规则、script_translator
  有 is_correction 边标记与「首选为纠错则启动造句」、用户词纠错取消优先权；
  1.17 有多句候选、上下文造句。1.18/1.19 的大改（CachedLevelDb、
  CompactVocabulary、flat syllable graph、CacheDb）是性能重构，
  收益未在我们的负载上量过，风险是词库/用户库格式与内存行为变化——
  用户已定「要功能不追新」，不跟。
- 锁定方式：导入时记录 tag `1.17.0` 对应 commit SHA 写进
  `ThirdParty/librime/UPSTREAM.md`，此后只合我们自己的补丁；
  上游安全/崩溃修复按需 cherry-pick 并在该文件登记，不整版升级。
  升级触发条件只有一个：实测证明某上游修复解决我们过不了的门，
  且同集对照不回退——走完整验收，不顺手升。
- 插件只带一个：librime-octagram（万象语法模型 .gram 的运行时，
  与万象词库同源调校）。锁定与 1.17.0 兼容的 tag，导入时核许可证原文
  （官方插件系，预期 BSD 口径，未核前不写死）。
  不带 librime-lua（方案逻辑全在 schema 配置+我们的 C++ 补丁里，
  不引入脚本运行时）、不带 librime-predict（联想是现有机制，
  见 §3）、不带 librime-legacy（GPL）、不带 librime-charcode（已弃用）。
- 依赖锁定：Boost（只用 header-only 部分+regex/system 等必需件，
  导入时逐个列）、LevelDB、marisa-trie（选 BSD-2 许可）、yaml-cpp。
  OpenCC：简繁转换我们用不上（词库本身简体），导入时先试
  CMake 关掉；关不掉就静态链但不加载任何转换数据、不进每键路径，
  体积账在 §1.3 量。darts-clone（prism 双数组 trie，BSD）随源码。
  全部依赖版本与许可证清单进 `UPSTREAM.md`，上架前复核（非法律意见）。

### 1.2 fork 放哪：源码进本仓，不用 submodule

- 位置：`ThirdParty/librime/`（裁剪后的源码树：`src/`、`include/`、
  `cmake/`、必需的 `deps/`；删 sample/tools/文档站等无关部分），
  我们的改动直接改在树里，每个补丁一个 commit 级别的说明写进
  `ThirdParty/librime/PATCHES.md`（改了哪个文件、为什么、对应本文哪节）。
- 不用 git submodule：本仓推送走 GitHub Git Data API 脚本
  （`push_api.py` 只推文件 diff），submodule 指针和 CI checkout
  都要另趟；源码进仓与现有流程同构，审 diff 也在一处。
  代价是仓体积涨（librime 源码约数 MB 量级，导入时实测记录），接受。
- 不另开 fork 仓：单人维护、单仓单线，避免两仓版本对不齐；
  上游对照靠 `UPSTREAM.md` 的 SHA，需要时临时拉上游比对，不常驻。

### 1.3 进 iOS 构建：CI 现编静态库，不提交二进制

- 构建法：CI（macos runner）里 CMake 交叉编译
  librime+octagram+依赖为静态库（iphoneos arm64 必需；
  simulator arm64 供 CI 单测），合并成一个 `librime.xcframework`
  （静态）供 XcodeGen 工程链接，App 与键盘扩展各链一份
  （静态库进两个 binary，IPA 体积账双份，见下）。
  不用动态 framework：扩展嵌入/签名/App Group 的坑不趟。
- 不把预编译二进制提交进仓：源码是唯一真相，CI 按
  `ThirdParty/` 内容哈希缓存构建产物，哈希不变不重编
  （macOS runner 排队是常态，缓存是刚需不是优化）。
- 体积预算（门，不是预估）：IPA 增量（双 binary 合计）以
  1.0.85 的 8.17MB 为基线，集成骨架阶段实测报告；
  超过 +6MB 必须先裁（关 OpenCC、裁 Boost 件、-Os、strip）
  再谈交付。词库不进 IPA（走 manifest 下载，§4），App 体积不背词库。
- 内存预算（对照现平台）：2026-12-25 长会话 mem 48.0、
  allocated 68.1、inUse 29.0、avail 129.0。新引擎交付门：
  同口径长会话 allocated ≤ 68MB 一带、mem ≤ 50MB、avail 不劣化，
  且停手回落、hide trim 后不钉高。预算分配（常驻增量）：
  librime 代码+静态数据 ≤ 4MB；table/prism/gram 走 mmap
  （干净页进 external/resident，不进 allocated，不要误归因）；
  用户词典 LevelDB block cache 设上限（导入时定值，初始 2MB）；
  候选/词图 scratch 池化复用、进现有 CacheRegistry 两档回收；
  旧引擎退出运行路径后其缓存配额（qp* 池合计约 1.5MB 量级）与
  GramModel 不再运行，账面相抵（代码本体备份归档，§6.1）。fork 暴露 `rime_trim_memory`
  接口：hide/内存压力时清候选缓存、用户库缓存、scratch 池，
  与现有 trimMemory 同一调用点，不新开回收机制。

## 2. 纠错融合设计（核心）

### 2.1 现状与改点总览

librime 匹配链（1.17.0 源码结构，导入时逐文件核对行号）：

```
输入码 → Syllabifier::BuildSyllableGraph（src/rime/algo/syllabifier.cc）
         在 Prism（src/rime/dict/prism.cc，双数组 trie：
         拼写 → 音节 id + SpellingProperties{type, credibility}）上
         走出音节图：顶点=输入位置，边=(跨度, 音节 id, credibility)
       → Dictionary::Lookup（src/rime/dict/dictionary.cc）
         Table::Query 沿音节图走词表（.table.bin），
         UserDictionary 同图查用户词（LevelDB）
       → ScriptTranslator（src/rime/gear/script_translator.cc）
         候选生成、Poet（src/rime/algo/poet.cc）组句、
         octagram 语法分、候选 quality 排序
       → Menu/候选列表给前端
```

拼写代数（`src/rime/algo/calculus.cc`，schema 的 `speller/algebra`）：
`xform/derive/abbrev/fuzz/erase/xlit` 在**部署编译 prism 时**把变体拼写
预展开进 trie，每条拼写带 credibility（log 尺度罚分：abbrev/fuzz 为负，
derive 为 0，导入时核常数）。双拼、简拼、模糊音全是这层配置。

纠错融合 = **在 BuildSyllableGraph 走 prism trie 时加编辑转移**，
不预展开（预展开邻键变体等于把每个音节乘几十个拼写进 prism，
体积和歧义都爆），不外挂生成器查多次（那是被否的薄壳路）。
改点清单（文件/类级，全部在 fork 内）：

| 改点 | 文件 | 改什么 |
|---|---|---|
| prism 子节点枚举 | `dict/prism.h/.cc` `Prism` | 新增只读遍历接口：给定 trie 节点，枚举子字符+子节点、节点是否为终结拼写及其音节映射。双数组 trie 本就支持按字符转移，缺的是枚举 API。 |
| 音节图编辑边 | `algo/syllabifier.h/.cc` `Syllabifier::BuildSyllableGraph` | 走图状态扩为 (输入位置, trie 节点, 已用编辑预算, 待颠倒字符)；新增四类编辑转移（§2.2），产出的边写 `EdgeProperties.is_correction=true`、credibility 扣编辑代价、新增 `edit_kind/edit_cost` 字段随边走。 |
| 边属性扩展 | `algo/syllabifier.h` `EdgeProperties` | 加 `edit_kind`（枚举）、`edit_cost`（nat，正值）；SpellingMap 同 (跨度,音节) 去重保留 credibility 最高者，exact 边天然胜出。 |
| 候选特征贯穿 | `gear/script_translator.cc`、`dict/dictionary.cc`、`algo/poet.cc` | 词图边携带的 credibility 已含编辑罚分（现有链路）；补：候选对象记录其路径的 edit_kind/edit_cost 总和与覆盖跨度，供 §3 接口导出。poet 组句路径同理（纠错句靠它进候选，不只单词）。 |
| 用户词典纠错纪律 | `dict/user_dictionary.cc` | 纠错边查到的用户词不享用户词优先权（上游 1.16 已有此行为，核对保留）；学习回写用**意图码**（纠正后的音节序列），不把错码学进用户库。 |
| 配置面 | schema YAML + `gear/translator_commons` 读取处 | `translator/correction:` 配置块（开关、四类代价、预算上限），全拼/双拼两 schema 各一份常数，机制一处。 |
| 结构化查询 API | `include/rime_api.h` + 新增 `src/rime/gear/candidate_query.*`（或等价位置） | §3 的 `rime_query_candidates` 等 C API：绕开 Menu/编辑器状态机，直接「喂码取结构化候选」。这是 fork 新增面最大的一块，但只做导出，不改排序。 |
| 内存回收接口 | `include/rime_api.h` | `rime_trim_memory(session)`，清缓存/池（§1.3）。 |

不改：词库编译格式（table/prism/reverse.bin）、dict_compiler、
calculus 规则语义、userdb 存储格式、octagram 接口。
改动面收在「图怎么建 + 候选怎么导出」，这是选 librime 而非自研的意义。

### 2.2 四类编辑转移（在原始键位层，不在拼音层）

编辑发生在**用户实际敲的字母**上，与现引擎码位纠错同层：
双拼一键错 = 整声母/韵母错，拼音层编辑距离够不着，所以必须在键位层。
音节图边跨度因此可变：正常边跨度=该音节的码长（双拼 2、全拼 1–6），
纠错边跨度 ±1。图顶点仍是输入位置，奇数码、错位后重同步由图自然处理
（漏一键后后续音节边从错位位置继续匹配，不需要奇偶特判）。

四类转移（状态机在 trie 行走中执行，`i`=输入位置，`node`=trie 节点）：

1. **邻键替换**（含混淆对）：输入字符 c 与 trie 子字符 c'≠c，
   c' 在 c 的 QWERTY 邻居集内（或声母混淆对 t/d、b/p、g/k、
   zh/z、ch/c、sh/s、l/n、f/h 在键位层的对应字母对），
   消耗 1 输入、沿 c' 前进。非邻居的任意替换**不生成**
   （现引擎同纪律；任意替换是爆炸源且误伤 exact）。
   系统性双替换（同一映射错两次，gkkt 型）作为同一编辑事件的
   第二次发生放行，代价打折（§2.3），不算两个独立编辑。
2. **漏键**（用户少敲一键，意图码多一字母）：不消耗输入，
   沿任一 trie 子字符前进（插入意图字母）。只允许插入后
   能在 ≤ 该音节剩余码长内到达终结拼写的路径（trie 本身剪枝）。
3. **多键**（用户多敲一键）：消耗 1 输入、不动 trie 节点（跳过该键）。
   跳过的键计入候选 consumed（选词后整段消掉，不留残码）。
4. **相邻颠倒**：输入 c1c2 与 trie 路径 c2c1 匹配时，
   消耗 2 输入、沿 c2→c1 前进；跨音节边界的颠倒
   （上一音节末键与下一音节首键互换）由状态机携带
   「待颠倒字符」跨边处理，预算只计一次。

约束（防爆炸与防误伤，全部是计算预算不是排序门）：
- 每音节至多 1 次编辑；整串编辑事件至多 2 次
  （第二次仅限系统性同映射，或长串 ≥6 音节时的第二个独立编辑，
  离线注入定版前先按此实现、数字说话）。
- 编辑边只从**正常拼写**路径展开：abbrev（简拼）拼写和 fuzz
  （模糊音）拼写是 prism 里已定价的意图变体，不在其上再叠编辑
  （简拼+错键、模糊音+错键的组合需求离线量，量出真需求再议，
  不预先叠加爆炸面）。
- 单字母输入不跑纠错（需求 3.2.3 单字母只出单字；
  1 字母的编辑邻域全是噪声）。
- 纠错边产出的音节与 exact 边同音节时去重保 exact；
  纠错候选不设位置宣称、不设车道隔离，只按分数排
  （DEVELOPMENT 第 11 节统一量表纪律在新引擎继续有效）。

### 2.3 定价：一个 log 量表（nat）

候选总分（导出给合并层的 `logScore`，nat 尺度）：

```
logScore = log P(词|上下文)      ← 词库权重 + octagram 语法分 + 用户学习
         + log P(码|词)          ← 音节图路径 credibility 之和
                                    （exact=0，模糊音/简拼/纠错为负）
         + 覆盖项                 ← 部分覆盖/补全的既有定价（translator 内）
```

librime 内部本就是这个形状：词条 weight 是 log 频度口径、
credibility 是 log 罚分、poet 按权重和组句、candidate quality
做跨 translator 合并。fork 要做的是**把常数对齐成一尺**并导出，
不是发明新量表：

- `initial_quality` 各 translator 统一归零或折算进 logScore，
  禁止再出现「位置分」式货币（万象 schema 里 script 3.0、
  english 2.1 这类 initial_quality 是跨车道对齐补丁，
  在我们的 schema 里逐项改写为 log 先验或删除，同集对照守）。
- 编辑代价初始值（nat，离线注入集 fit 半拟合、test 半验收，
  不是拍脑袋定版；锚点是现引擎纠错罚分 900–1300 分 ÷ 434 分/nat
  ≈ 2.1–3.0 nat，且注入 top1 现水平为验收线）：
  混淆对替换 1.8、邻键替换 2.2、颠倒 1.6、漏键 2.4、多键 2.4、
  系统性第二次同映射 +0.8。代价随位置微调（首键错比尾键错贵）
  只在注入集证明有收益时加，不预写。
- 模糊音（fuzz）代价：每音节 0.7 nat 初始值。模糊音是用户
  主动开启的意图变体，必须比纠错便宜、比 exact 贵；
  九项开关映射为九组 fuzz 规则（不用 derive，避免 0 代价冒充 exact，
  这是现引擎 fuzzy 冒充 exact 教训的对应纪律）。
- 简拼（abbrev）代价：保留上游 credibility 口径并核常数，
  目标是「信息越少越贵」：单字母简拼边罚分须使长简拼组句
  靠词频+语法分竞争，不靠位置。长简拼现弱项（top5 1/140）
  是新引擎必须实测翻盘的项，不过门不交付（§6）。
- 学习先验：用户词典动态权重（dee 衰减，`algo/dynamics`）
  本就是 log 尺度增量；pin 不进分数（产品规则，§3 合并层硬保）。
  导出 `learnInScore`（该候选分数中学习贡献的 nat 值），
  rerank 扣减口径与现 P0 身份贯穿一致，不重查。
- 云端/英文/计算器等外源候选进合并层时同样折算 nat 先验（§3），
  全系统只剩一种货币。rerank blend 改为
  `logScore + w_model · boundedLogp`，w_model 初始 0.46
  （现 200/434 比例换算），离线拟合后定版；gram 项不再单列
  （octagram 已在 logScore 内，GramModel 退役防双计）。

### 2.4 计算预算（compute p95 ≤ 18ms 不变）

分段预算（双拼 ≤8 键档 p95，13PM 校准；全拼同线）：

| 段 | 预算 | 说明 |
|---|---|---|
| 音节图构建（含纠错展开） | ≤ 3ms | 本节防爆炸上限保证 |
| 词典查询+组句+语法分 | ≤ 8ms | librime 本体，词库规模决定 |
| 桥接导出+合并+展示纪律 | ≤ 2ms | Swift 侧，候选 ≤1600 展开档另计 |
| 预留（冷页、抖动） | ≥ 5ms | 现 compute 超线主因是冷页，不吃满 |

防爆炸硬上限（确定性上限，不靠超时截断——超时截断在不同机器上
结果不同，评测不可复现）：

- 输入 ≤36 字母（需求 2.7 连打上限不变）。
- 图构建状态数上限：每输入位置保留状态 ≤ 256
  （按 (trie 节点, 编辑数) 去重后按已付代价剪枝，留最便宜者）；
  全图边数上限 4096。超限时丢弃代价最高的纠错边，
  exact/简拼/模糊音边永不丢（覆盖纪律优先于纠错召回）。
- 纠错展开用优先队列按代价增序推进，预算耗尽即停；
  计数器进 PerfLog（states/edges/correctionEdges/截断次数），
  阶段样本量与 compute 同量级对账（日志看全纪律不变）。
- 候选生成懒迭代：候选条只取头部（现 20/rerank 16 口径），
  展开层打开才取全集（上限 1600，yi 876 字不截断）；
  禁止每键物化全集（回归清单既有纪律）。
- 双拼/全拼共用同一图构建机制，差异只在 schema algebra
  与纠错常数表（复用原则）；模式隔离验收改为：
  双拼会话不加载全拼 schema 的 prism（反之亦然），日志可查。

## 3. 现有资产接口边界

引擎对外只有一个结构化接口（fork 新增 C API，Swift 桥接
`RimeBridge` 一层，跑在现有 candidateQueue 串行执行器上，
主线程零引擎调用）：

```c
// 喂码取候选（不走 Rime 编辑器/Menu 状态机；组字、选词、上屏归现有 VC）
rime_query_candidates(session, input, options{limit, offset,
                      preceding_text, fuzzy_mask, correction_on},
                      out_candidates[], out_count)
// 选中回写学习（意图码+文本+前词）；长按重置
rime_learn(session, intended_code, text, preceding_text)
rime_forget(session, text)
// 全集/单字过滤（展开层）
rime_query_candidates(..., options{full_set, single_char_only})
// 生命周期
rime_trim_memory(session); rime_deploy(pack_dir) // 词库包切换，§4
```

候选结构（Swift 侧 `EngineCandidate`，替换现 `Candidate` 的引擎来源，
字段只增不减地承接现有合并层）：

```swift
struct EngineCandidate {
    var text: String
    var consumed: Int          // 消耗输入字母数（含多键跳过）
    var logScore: Double       // nat，§2.3 统一量表
    var source: Source         // rimeExact/rimeSentence/rimeCorrection/
                               // cloudDict/english/calculator/learnedPhrase
    var editKind: EditKind?    // neighbor/omission/extra/transpose/confusion
    var editCost: Double       // nat，已含在 logScore 内，导出供日志/rerank
    var coverage: Double       // consumed/buffer 长，展示纪律用
    var learnInScore: Double   // nat，学习贡献，rerank 扣减用
    var learnPinned: Bool      // 合并层按现有学习表判定后回填
    var intendedCode: String   // 意图音节序列，学习回写与展开码标用
    var lowEvidence: Bool      // 地板词标记，rerank 定价用
    var cloudConfirmed: Bool   // 黄标，现有语义不变
}
```

逐资产边界（保留=不动，接口=只换数据来源）：

| 资产 | 边界 |
|---|---|
| 候选条/展开网格/手势/面板/小猫/落叶/背景/三色 | 保留。只吃 `[EngineCandidate]` 排序后列表；展开全集走 `full_set` 查询，单字页签是全集过滤视图不另查（回归清单）。禁区项（UIGlassEffect、手势阈值、previewLabel、自动补空格、insertText）不碰。 |
| 展示序纪律 CoverageDiscipline | 保留一处实现。输入改为 coverage+logScore；exact 全覆盖整体压部分覆盖、纠错不被压到单字后等不变量单测原样守。 |
| 联想（词库搭配+学习 bigram+诗词整句） | 保留现有机制与数据源，触发时机不变（上屏后）。不启用 librime-predict、不恢复本地模型 phrase 联想。诗词包 kind=poetry 通道不变。 |
| 云端黄云 | 保留请求/合并/黄标。服务端分数不信任：按名次+覆盖折算 nat 先验并封顶（本地 exact 全覆盖占首选时云词不夺首选，buxy/佑灰教训）；质量门改连续定价，不再有三档门+index 宣称。 |
| 云端大模型联想（绿 ✦）/本地模型 rerank（蓝 ◆） | 保留。rerank 吃头部 16 的 logScore+上下文，blend 按 §2.3 换尺重标定；模型 ANE 包、冷加载、执行线纪律不变；本地模型仍只 rerank 不联想。 |
| 学习 pin | 保留产品规则：同码选满 3 次硬保首选、部分覆盖不压整词、长按重置。判定仍在现有学习表（§5），合并层放置；引擎只导出 learnInScore。 |
| 计算器 | 保留 Shared/Calculator 与续算逻辑，作为 source=.calculator 的候选进合并层，定价为确定性候选（算式成立即头部可见，现有行为不变）。不接 Rime Lua 计算器。 |
| 剪贴板 | 保留全部（历史/墓碑/第一次弹出展示/API Key 不进历史）。与引擎无关。 |
| 词库 manifest 驱动 | 保留通道与词库页，新增 pack kind（§4）；未知 kind 安全忽略的现有纪律承接。 |
| 生僻字包 | 转 Rime pack 表（§4），独立小包单独推的模式不变；单字全集可达（yi 876）为交付门。 |
| 英文混排/英文模式 | 保留现有 EnglishWords 准入与混排尾巴机制（原大小写、第二位可见性靠分数+展示纪律复验），候选折算 nat 进合并；英文词表换干净源（§4）。不依赖万象英文层先行，量出收益再议。 |
| 诗词 | 联想侧保留；诗词整句进候选生成不做（现行为如此，不借换引擎扩功能）。 |
| 设置 | 保留 Settings.cachedKeys 纪律；模糊音九项→fuzz 规则开关（改开关触发 prism 重建，§4）；双拼/全拼切换→schema 切换；不新增引擎选择开关（§6.1 完全切割，旧引擎只做备份），新键同步 cachedKeys。 |
| PerfLog | 保留全量口径；日志头与 owners 行带引擎标识（§3.1）；compute 分段换为 graph/dict/poet/bridge 四段+纠错计数器；seg/rerank detail 带 source/editKind/editCost。 |

### 3.1 日志字段清单（每份日志能看出用的什么引擎）

- **日志头**（导出首行区）：`engine=librime-fork`、引擎版本
  （librime 锁定版+fork 补丁集版本，如 `1.17.0+patchN`）、
  schema 名（全拼/双拼）、词库包 id+版本逐包列（主词库/生僻字/
  成人/符号/诗词/英文/grammar）、octagram 启用与否、纠错开关与常数集版本。
- **owners 行**：`engine=` 同上简写、`dictIdx=` 改为词库包版本简写、
  prism 编译版本/时间、userdb 条目数；与现 skel/rrThreads 并列，
  一眼可判引擎与数据版本，不靠推断。
- **compute 分段**：`graph`（音节图含纠错展开）/`dict`/`poet`/`bridge`
  四段样本量与 compute 同量级；计数器：图状态数、边数、纠错边数、
  截断次数、四类编辑各命中数、exact/简拼/模糊音边占比。
- **候选来源标识**：seg 与 rerank detail 每候选带 `source`
  （rimeExact/rimeSentence/rimeCorrection/cloudDict/english/
  calculator/learnedPhrase），纠错候选另带 `editKind/editCost`；
  黄云带合并定价与本地最佳分对照（佑灰类可直接归属）。
- **学习/迁移**：导入计数、跳过计数、pin 命中数进日志；
  学习回写意图码与错码不入 userdb 可查。
- **词库包**：下载/校验/prism 编译/原子切换/回滚事件带包 id+版本+结果，
  失败原因可见（词库页与日志一致）。
- 旧引擎字段（qp* 缓存、qp-span 等分段）随旧引擎退出运行路径而停发，
  不保留兼容字段；日志口径变更在交付汇报里明说对照关系。

## 4. 词库：万象为主，四包转换与推送

### 4.1 词库构成

- 主词库：万象（jichu+duoyin+zi+cuoyin 分层，CC-BY-4.0 署名），
  权重与 octagram 语法模型同源，不混搭现大包权重
  （混搭发挥不全是万象官方口径，也是量表一致性要求）。
  规模档位（全量/Lite/Pure）由离线评测+内存实测选，
  选型标准写进 §6 门，不预先拍。
- 现四包去向：
  - 中文大包（280 万行，含雾凇/白霜 GPL 数据）：**退役**，
    只保留其增量价值审计清单（成人词、符号名、现代热词层）
    逐层核来源后转附加 pack；GPL 来源层不进新包。
  - 生僻字包（万象 zi 源）：转 pack 表，与主词库同一 syllabary，
    独立小包推送不变。
  - 诗词包：不变（kind=poetry，联想侧）。
  - 英文包：换干净源重建（现包含雾凇 GPL 数据），
    kind=enwords 通道不变；来源清单上架前补齐。
  - 成人词：随附加 pack 默认带入、无单独开关的现行为不变，
    是否加开关仍是待拍板项（§7），不借换引擎改。
- 词库补充禁止自拟纪律不变：全部现成源注明出处，
  转换脚本只做格式/权重映射，不造词、不拼词。

### 4.2 格式与编译

- 服务端离线编译：词表 YAML → `.table.bin`（+`.reverse.bin`
  仅反查需要时带，默认不带省体积），编译工具用 fork 同版
  dict_compiler，保证格式与引擎锁定版一致。
- prism 不随包推：prism 依赖 schema algebra（全拼/双拼×模糊音
  组合），组合数爆炸。改为**宿主 App 在装包/改设置时本地编译**
  prism 进 App Group 缓存，键盘扩展只 mmap 现成 prism；
  编译期间旧 prism 继续服役，编完原子切换，失败保留旧的并报错
  （词库页可见）。纠错不在 prism 里，改纠错常数不触发重编。
- pack 表与主表共享 syllabary（音节 id 空间）：编译时以主词库
  syllabary 为准，生僻字/成人/符号等 pack 只加词条不加新音节
  （新读音先入主 syllabary 再编译 pack，流程写进推包脚本）。
- octagram `.gram` 作为独立 pack kind 推送，版本与主词库绑定
  （manifest 里声明兼容的主词库版本，不匹配不启用、回退无语法分
  而不是崩）。

### 4.3 manifest 推送与增量

- 通道不变：`https://jtcdm.xyz/shuangpin/manifest.json`，
  手动检查更新、不自动检查、逐包显示状态，全部保留。
- 新增 kind：`rime-base`（主词库 table）、`rime-pack`（附加表）、
  `rime-grammar`（.gram）。老版本 App 见未知 kind 安全忽略
  （d374c27 已落地纪律）；旧 kind 条目随旧引擎退出运行路径同批下线
  （§6.1），不留兼容。
- 增量策略：附加 pack 本身就是增量（小包单独推、单独更新）；
  主词库更新走整表下载（table.bin 体积离线实测后定门：
  若整表 > 现大包 66MB 量级，必须先做分层拆包再推，
  不许让用户整包重下几十 MB 成常态）。文本类小文件
  （schema、algebra 常数）走现有 patches 链。
  旧补丁条目和文件不删（增量链依赖，现有纪律）。
- 原子切换与回滚：新包下载校验（sha256）→ App 编 prism →
  写版本指针原子切换 → 旧包目录保留一份可回滚；
  校验/编译失败恢复旧包且不记新版本（现有词库回滚纪律平移）。
  键盘扩展运行中切包：generation 递增、候选缓存失效，
  不重启扩展、不丢组字 buffer（切包只发生在词库页操作后，
  组字中不触发）。

## 5. 学习数据迁移（不丢）

现有学习表（Engine.swift，JSON 文件，LearningStore 持久化）：
`userCounts`（词级旧表）、`codeCounts`+`codeCountTimes`
（码→词→次数/时间，pin 判定源）、`userPhrases`+`userPhraseTimes`
（码→自组词→次数/时间）、`bigrams`（前词→后词）、
`contextCounts`+`contextCountTimes`（上下文→码→词）、`lastLearned`。

迁移原则：**一次性导入、原表不删、pin 判定不迁**。旧引擎已退出运行路径、
只做备份（§6.1），不存在双写过渡；迁移读取的是学习数据文件，不是调用旧引擎代码。

1. pin 与自组词的判定/注入继续读现有表（合并层），
   保证切引擎当天 pin 行为逐字不变；Rime 用户词典只接管
   「调频」这一件事。长按重置同时清两边（现有表+Rime userdb 对应条目）。
2. 一次性导入（新引擎首次启用时，宿主 App 或扩展后台执行，
   幂等、带完成标记、失败可重试不丢原表）：
   - `codeCounts`：码是双拼码或拼音码（按记录时模式，
     历史 codeCounts 未迁移问题 D7 在此一并清）→ 解码为音节序列
     → 写 Rime userdb（code=音节序列，commits=次数，
     dee 按次数+最近时间折算初始动态权重，tick 按相对序）。
     解码不出合法音节序列的条目跳过并计数进日志，不猜。
   - `userPhrases`：同法导入为用户词条（整词记住）；
     原表注入路径保留（合并层机制），候选去重靠
     (text, consumed) 一处机制，不双份占位。
   - `userCounts`（词级、无码）：按词查主词库读音导入，
     多音词只导最高频读音并计数；查不到跳过。
   - `bigrams`/`contextCounts`：不进 Rime（Rime 无对应结构），
     继续服务联想与合并层上下文定价，原样保留。
3. 选词回写：调频写 Rime userdb，pin/自组词/bigram 写现有表，
   各写各的职责不双写同一事实；现有表保留不删
   （删用户数据须用户拍板）。
4. 验收：迁移前后同码 top1 对照（抽样用户真实学习表脱敏副本
   离线跑）、pin 样本逐个验（选满 3 次的词换引擎后仍首选）、
   自组词样本验（wuanan/bibi 类回归清单项）、导入计数与跳过计数
   进日志可查。学习数据格式带 schema 版本号+旧格式样本单测
   （DESIGN 既有目标，借此次落地）。

## 6. 完全切割与交付门

### 6.1 完全切割：旧引擎只做备份，与新代码零纠葛（用户 2026-12-26 亲定/纠正）

旧引擎代码**不是不留，是不要和新代码发生纠葛**：只做备份用。

- **归档位置**：交付批把旧引擎代码本体原样移入仓根独立目录
  `LegacyEngineBackup/`（含 `QuanpinEngine.swift`、`Engine.swift` 中
  候选生成部分、`GramModel`、SQLite 查询层、qp* 缓存与旧日志分段代码，
  及归档说明 `README.md`：备份时点对应的版本/commit、只做备份、
  不得被新代码引用）。移入时只搬文件，不为新引擎改旧代码一行；
  此后旧代码冻结，不维护、不修 bug、不跟新接口。
  学习数据文件与学习表结构不属于旧引擎代码，按 §5 迁移/保留，不进备份目录。
- **备份保留可复用状态**：归档的不是残片，是完整可恢复编译的一套——
  旧引擎全部源文件、其依赖清单（引用的 Shared 类型、词库 kind、
  project.yml 原 target 配置摘录）与恢复步骤一并写进备份目录 `README.md`；
  归档时在独立检出上验证过「按 README 能编回旧版」再冻结。
  新方案行不通时，复用回来是单独一批：整套移回运行路径、摘除新引擎引用，
  同样零纠葛地切，不在新方案期间预埋开关/兼容层为复用留后门。
  期间备份只读冻结，不随新代码演进同步改动；真要复用，以归档时点为准。
- **隔离方式（零纠葛，逐条可查）**：
  - 不编译进 App：`LegacyEngineBackup/` 不在 `project.yml` 任何 target 的
    sources 里，不参与构建与运行；CI 构建产物中不得含旧引擎符号
    （交付批以符号/字符串检查验收）。
  - 不共享接口、不互相调用：新代码不 import/引用旧引擎任何类型、函数、
    常量、缓存、日志字段；旧代码不调用新引擎。候选结构、分数尺度、
    学习回写全部按 §3 新接口，不为迁就旧代码留字段。
  - 不留兼容层/适配层：不写旧→新或新→旧的转换垫片；§5 学习迁移是
    一次性数据导入（读数据文件），不是代码兼容层，导入代码归新引擎侧、
    完成后不保留双写。
  - 不开关切换、不并行运行：没有引擎选择开关，运行路径里只有新引擎；
    备份代码在运行时不可达，靠它救不了也不要靠它救（见下验证口径）。
  - 旧 manifest kind 条目同批下线（§4.3），新代码不解析旧 kind。
- **交付批移除的是运行路径引用，不是删代码本体**：同批把 VC/合并层/
  设置/日志对旧引擎的全部引用摘除并接 §3 新接口，旧文件移入备份目录；
  摘引用后构建必须全绿（证明零残留引用），这也是切割完成的验收法。
- 验证不靠开关回退：靠 §6.2 离线同集对照门（交付前全过）+
  真机验收。任一门不过就不交付、停在离线/集成阶段定位，
  线上继续用现版 1.0.85，不把未过门的引擎发到用户手里再靠开关救。
- 离线评测跑真引擎：桌面端编 fork 的离线查询工具
  （同 `rime_query_candidates` API），评测集与现口径完全一致，
  Python 镜像退役（镜像漂移问题随之消失）。
- 切割批次与新引擎接入同批走评审→CI 全绿→打包；行数按参与构建的
  自有代码报增减（旧引擎约 1.1 万行退出构建、新增 fork 补丁+桥接
  约千行量级，实测报告，不预先承诺），备份目录行数单列、不计净增减。

### 6.2 同集对照门（全部同集、改前改后、任一回退不切）

基线（现引擎，词库包 2026.12.24.1+生僻字包）：
eval_merge top1 184–185/228、top5 209/228；
eval_rank 双拼 top1 191/238、top5 224/238；
eval_quanpin 句 23/33、简拼 23/31、exact 10/10；
eval_audit 逐类 test（typo 165/214、typo-vowel 134/165、
full-vs-partial 315/358、exact-vs-prefix 94/120、
short-jianpin 24/69、mixed 30/111、jianpin-units 11/38、
en-mixed 320/323），partialAboveFull=0；
注入五类 top1（390 常用词，1.0.83 R1 后记录，改后未重跑——
交付前必须先补跑现引擎同集基线，不许拿旧数比新引擎）：
邻键 250、混淆 305、颠倒 288、漏键 145、多键 348，clean 386/390；
eval_long_jianpin top5 1/140（已知弱项，新引擎须显著翻盘）。

交付门（逐项，数字进汇报）：

1. eval_merge/eval_rank/eval_quanpin/eval_audit 逐类
   top1/top5 不低于基线（容忍带 ±2，超出即不交付）；
   partialAboveFull=0 硬门。
2. 注入五类 top1/top5 不低于现引擎同集基线 −5pt/类，
   clean 守卫不回退（纠错不许抢正常首选）。
3. 长简拼 top5 显著高于 1/140（目标量级 ≥70/140，
   达不到说明简拼定价/词库层有问题，停下来定位不交付）。
4. 单字全集：yi 展开 ≥876 字含乙、ba 31 字、龘/靐/麤/䲜 可达；
   单字母只出单字；候选永不为空兜底全扫。
5. regression-checklist 全项过（含 nihk/ne/dmha/jibuvu/
   diyipirf/yuglhkys 等具名守卫，只作验收不作特判）。
6. 性能：真机长会话 compute-sp/qp p95 ≤18ms、key/strip 不劣化、
   allocated ≤68MB 一带、mem ≤50MB、thermal 不长期 fair、
   冷启（prism 已编译态）首键候选时延有数且不劣于现引擎。
7. 功能对齐清单逐项验：pin、计算器续算、英文混排可见、
   黄云可见且不夺 exact 首选、联想出词、模糊音九项、
   零声母双打法、连打 36 字母、展开全集不截断。
8. 用户真机日常打字验收（打未报告同类词为准，不催日志）；
   数字过门但用户判打字变差，不交付。

### 6.3 交付条件

- §6.2 全部过门 + 用户真机验收，才打包交付；
  交付批即 §6.1 的完全切割批：摘除旧引擎运行路径引用、
  代码本体同批移入 `LegacyEngineBackup/` 备份归档（不编译、不运行）。
- 任一门不过：不交付，停在当前阶段定位修复，
  现版继续服役；纠错缺口补不齐时如实报数字由用户定
  （不悄悄降、不回退功能、不靠开关把未过门版本发出去）。

## 7. 风险清单与未定问题

### 7.1 风险（按杀伤排序）

1. **纠错融合的图爆炸/误伤**：编辑边让音节图边数涨一个量级，
   长串+简拼歧义叠加时 compute 或候选污染先爆。
   对策已写进 §2.4 硬上限与「只从正常拼写展开」；
   残余风险靠注入集+clean 守卫+长串边界审计集守，
   原型阶段先量边数分布再定上限常数。
2. **键盘扩展内存**：librime+万象全量+octagram+rerank 模型
   叠加 footprint 未实测。对策：词库分档、mmap、LevelDB cache 上限、
   trim 接口；阶段门量不过就裁词库层，不砍功能、不调上限糊弄。
3. **候选质量换尺波动**：词库权重、initial_quality 清理、
   rerank 重标定、云定价四处同时换尺，过渡期首选可能波动。
   对策：同集对照逐项守、fit/test 分开、真机案例只验收不拟合。
4. **prism 本地编译**：宿主 App 编译耗时/失败/与键盘扩展
   版本不一致。对策：旧 prism 服役到新编完、原子切换、失败回滚、
   编译只在装包/改模糊音时触发且进度可见。
5. **构建管线**：C++ 依赖交叉编译进 XcodeGen+CI 首次趟通最费时，
   Boost 件裁剪、simulator 切片、缓存哈希都要趟。
   Hamster 的 LibrimeKit 构建法可参考（只学构建法，不抄其代码）。
6. **学习迁移丢数据**：userdb 导入折算错位会让常用词排序倒退。
   对策：原表不删、pin 不迁、导入幂等可重试、对照验收（§5）。
7. **上游锁定漂移**：锁 1.17.0 后万象新版词库/语法模型可能要求
   新版 librime 特性。对策：词库/模型版本与引擎版本在 manifest
   绑定声明；要升引擎走完整验收门，不追新但不锁死数据更新。
8. **授权残余**：万象 CC-BY 署名、octagram 许可证、依赖清单
   须导入时逐个核原文；VimeML 模型授权与引擎无关、按原拍板放着。
   成人词/符号层来源清单上架前补齐。

### 7.2 需用户拍板（方案内已给默认，拍板即改默认）

1. **万象词库规模档**：全量 / Lite / Pure——默认先离线量
   全量质量与内存，超预算自动降档并报告；若用户要体积优先可预先定 Lite。
2. **纠错强度**：编辑代价定版决定「错键多容易抢首选」。
   默认以注入集+clean 守卫双过门为准（纠错进前五、正常首选不被抢）；
   用户体感偏激进/保守可在真机验收时调一档常数，不改机制。
3. **成人词开关**：随包默认带入（现状）还是加单独开关——
   旧待拍板项，换引擎不自动决定，上架前须定。
4. **九宫格排期**：默认新引擎交付后再做（Rime schema 层加
   九宫格映射，输入方式页「模糊音→配置」+九宫格/全键盘切换随之落地，
   原拍板不变）；不在旧引擎上投入。

### 7.3 明确不做（防范围蔓延）

- 不引入 Lua 方案生态、不做用户自定义 schema/词库导入 UI
  （上架后另议）、不做语音、不做账号同步（需求 7.7 未定项不预留代码）。
- 不借换引擎改手感阈值、候选条布局、小猫、计算器行为。
- 不预写九宫格代码，只保证 schema 层留得出口。

## 8. 实施顺序（方案确认后执行，每步过门再下一步）

1. **离线原型**：桌面编 fork（锁 1.17.0）+纠错边+万象词库，
   跑 §6.2 全部离线集与注入集，量边数/时延分布。
   门：离线数字达 §6.2 第 1–5 项量级；不过停在此步重议，
   不投入 iOS 集成。
2. **iOS 集成骨架**：CI 静态库管线+RimeBridge（开发期验证，不做双引擎运行路径），
   真机量 compute/内存/冷启。门：§6.2 第 6 项。
3. **功能对齐**：§3 逐资产接回+学习迁移+词库包切换，
   regression-checklist 全项。门：§6.2 第 7 项+同集复跑不回退。
4. **完全切割交付**：§6.3，摘除旧引擎运行路径引用、代码本体移入
   `LegacyEngineBackup/` 只做备份。九宫格排在其后。

工期不预估：每步以过门数字为准汇报进度，
原型步的实测（边数、时延、离线质量差）出来后才给后续量级判断。
