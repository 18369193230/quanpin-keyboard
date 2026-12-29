> 状态：草案（2026-12-16），待用户拍板项见需求文档 docs/REQUIREMENTS.md。

# 输入法设计文档（草案）

> 状态：草案。依据《输入法项目需求-草案.md》（最新需求，待拍板项见需求第 8 节，本文标不假定结论）。
> 现状基线：1.0.17 / build 155（仓库 `18369193230/quanpin-keyboard` main，本地副本 `~/workspace/quanpin-memfix` HEAD `79d0267`）。
> 标注口径：= 代码在现行版且机制如述；= 工作区已有未提交改动、未打包未真机验；= 目标设计，代码尚无；= 需求未定，设计留口。
> 已知缺陷不在本文，见《输入法已知缺陷清单.md》，两文互相引用。
> 旧文档说明：`ARCHITECTURE.md` 写的是旧分支 `rewrite/candidate-engine`（基于 1.0.55）候选引擎重写，其三通道评分（频率/来源优先/个人）思想仍在现行引擎中，但分支、版本、单引擎合并等口径已过时；`MEMORY-MANAGEMENT.md` 的统一预算/压力分级/生命周期口径仍为现行依据（第 5 节引用），其中 large 档升级条款已被「large 退役永不加载」覆盖。定版后本文取代 ARCHITECTURE.md 的总述地位，两份旧文保留作专题记录（需求 8.10 待拍板）。

## 1. 总体架构与模块边界



```
宿主 App (App/) 键盘扩展 (Keyboard/) Shared/
ViewController 设置/词库/个性化 KeyboardViewController 7770 行 DictionaryDB 单连接 mmap
AppDelegate/SceneDelegate Engine 双拼解码+学习+基底 GramModel 万象搭配
QuanpinEngine 全拼引擎 4317 行 LearningStore 学习持久化
VimeMLReranker 本地模型重排/联想 EngineShared CacheRegistry 等
Panels/Keys/CatPaw/FallingLeaves Settings/SharedContainer
EnglishWords 英文词表 KeyboardBackground 背景图
ClipboardStore LLM 云端联想客户端
ModelInstaller/PerfLog
```

- 边界原则：App 管配置与下载（词库包、模型、背景图选图降采样、API Key 配置），扩展管每键路径；两者经 App Group（SharedContainer）共享词库文件、学习数据、设置。扩展内存额度小，一切常驻分配在扩展侧对预算（第 5 节）。
- 复用原则（需求 2.3）：双拼/全拼/未来九宫格共用一套机制——候选合并去重、rerank 分组、内存回收/VC 治理/视图拆树、缓存（CacheRegistry 统一注册回收）、按钮池/展开、学习存储、联想准入、pairBonus 形状；只有输入方式独有语义（双拼码解码、全拼音节切分/简拼、九宫格键位映射）单独写。平行实现删掉改复用、不加适配层，常数按模式传入。
- 单引擎：双拼不是独立引擎。`Engine.decode`（Engine.swift:3595）把自然码双拼码逐对解码成拼音串并给出音节边界（boundaries），喂 `QuanpinEngine` 同一套切分/beam/纠错/排序；边界已知时引擎走已知边界路径（不枚举简拼歧义），这是双拼 compute 的主要优化面。英文混排在同一管线内保留（需求 2.2）。
- KeyboardViewController 7770 行是全仓最大文件，面板/手势/候选合并/云词/联想调度都在里面；目标是按机制拆分（候选合并、云词车道、联想调度各自成文件、只经共用接口进 VC），拆分只搬家不改行为，靠单测（第 8 节）守。未排期，不为拆而拆。
- 九宫格（需求 2.4，1.0.106 落地）：键位映射层在 libime 内——T9 profile 把每个音节的数字 pattern 作精确条目进同一张音节图（另加声母条目给简拼/未打完音节），解码/LM/词库/学习与全拼同一套，候选/内存/联想零新写。声母条目使 lattice 大一个数量级，桥里两段查询：数字已能整音节解析时走全音节 profile（快），短输入/简拼/尾巴才走声母 profile；展开全集恒走声母 profile。buffer 存数字串（+分词符），consumed 语义不变；预览显示首选音节串；学习按 intendedCode 音节串写。英文切全键盘；黄云服务端无数字键，九宫格暂缺。键面用户亲定（1.0.112）：左列可上下滑动标点列（与数字键盘左侧共用 makeSymbolScrollColumn，， 。 ？打头）+123底左，#?!（符号键）/ABC/DEF/删除、GHI/JKL/MNO/0、PQRS/TUV/WXYZ/换行、空格/拼音（中英）/换行，换行L形大键（右侧段+底栏右段+填缝）；展开侧栏九宫格歧义音节全列（nineAlternatives）并按音节身份过滤；标点列首键，组词时兼分词，中英/换行/空格复用 makeToggleKey/makeReturnKey/makeSpaceKey。

## 2. 输入管线

每键路径：

```
按键 touchDown → buffer 追加（字母即时进 buffer，marked text 全拼展示）
→ 候选计算延后合并（防抖，快速连打不漏词；空格/回车先 flush 同步算）
→ 模式解码：双拼 Engine.decode → 拼音+boundaries；全拼 buffer 即拼音
→ QuanpinEngine：音节切分/简拼/beam 组句/纠错变体/span 取词
→ 候选合并：exact/beam/correction/cloudDict/pin/英文 raw 按车道规则合并去重（第 3 节）
→ 展示序纪律 CoverageDiscipline 一处（第 3 节）
→ 候选条窗口 20 / rerank 头部 16（异步，本地模型重排后同样过展示序纪律）
→ 展开层打开才取全集 fullCandidates（单字全集可达，需求 3.2.4）
上屏 → 学习记录（LearningStore）+ 联想触发（第 7 节）
```

- 时序约束：按键手感路径（key/strip）与候选计算解耦，compute 慢不许拖按键；rerank 异步、防抖 120ms，结果回来只重排头部且不得违反展示序纪律。
- 每键预算（需求 5.2，13PM 校准）：compute-sp/compute-qp p95 ≤ 18ms；key p95 ≤ 1.5ms、strip p95 ≤ 4ms（MEMORY-MANAGEMENT 验收线）。阶段计时（beam/span/single/tail/typo/features/finish）样本量须与 compute 同量级对账，归属缺口先补埋点。
- 连打上限 36 字母（18 音节）；新探针/新枚举必须带长度上限证明（需求 6.5），长串边界进审计集。
- compute 分档预算表（≤8/≤16/≤24/>24 各档 p95 线）只有 ≤8 档有 18ms 线，其余档靠场景对照；目标是补成完整预算表并进 CI/评测门（与需求 8.7 验收数字表一并拍板）。

## 3. 候选车道与纪律

车道与来源标识（Candidate.source）：

| 车道 | 证据 | 排序口径 |
|---|---|---|
| exact | 整串/整词精确命中统一词库 | 频率分（wordfreq 重排）+ 学习加分；增量包来源优先分只在 exact 全码车道生效 |
| beamClean | beam 组句干净切分 | 统一打分模型（特征进模型、权重离线拟合，FITTING.md）；gram 搭配、pairBonus |
| corrected/fuzzy | 邻键/模糊音纠错变体 | 只在自己车道内重排、不越过 exact（需求 3.2.6）；统一进 beam，不设平行纠错车道 |
| cloudDict | 云端词库查回（黄云朵） | 质量门：强云词才进头部、地板词只补覆盖缺口，位置服从质量；与本地候选共用合并 |
| pin | 学习短语/学习 pin | 全覆盖纪律约束：有全覆盖 clean 候选时部分覆盖 pin 不得抬过整词 |
| 英文 raw/mixed | 整串命中英文词表或混排尾巴 | 原大小写、排第二位、空格仍上屏中文首选 |

- 展示序纪律（一处实现）：`CoverageDiscipline.disciplined`（Shared/CoverageDiscipline.swift，由 VC 内函数抽出以便单测）是引擎序、展开全集、rerank 序三处共用的唯一最终序保证：稳定两层分区——tier0 为全覆盖且有词典/刻意证据者（exact 整词、correction 整词、云整词、英文 raw/mixed、学习 pin，及最佳 exact/clean-beam 锚点），tier1 为部分覆盖（单字、前缀词、补全）与非锚点 beam 拼凑；层内保持原排序不动。保证：exact 全覆盖整词整体排在单字之前、最佳整词不被部分覆盖压、correction 不被压到单字后、beam 拼凑不借分区上位、刻意位置（英文第二位、pin）靠稳定性保留。
- 英文准入（一处判断）：`EnglishWordList.wholeBufferEnglish`（）为双拼/全拼共用的整串英文判断——先查 en_words.txt（mmap 二分、原大小写，ios→iOS、wifi→WiFi），再查手写常用集 commonEnglish（ok/iphone 等词表缺的）；命中给 raw 候选第二位。混排尾巴（hfnice→很nice）走引擎 mixed 车道、同一词表 lookup。禁止往手写集逐词加词修案例。
- 兜底纪律：任何输入候选为空/只剩原始字母是事故（需求 3.2.8），查不到整词退前缀/分段/单字；单字母只出单字；简拼长串组句与分段候选头部可见。
- 排序方法论：统一算法、特征进模型、离线拟合、同类全扫、评测不回退；禁止具名案例特判（需求 3.2.7）。离线审计口径含 partialAboveExactFull=0（2/3/4 音节 fit/test × 无学习/强学习）。
- rerank 模型分翻盘（引擎序对、模型压错）目前靠展示序纪律兜底整词层，模型分与引擎分的融合权重（bl=m×200+e）无离线拟合依据；目标是融合权重进离线拟合、翻盘率进评测指标。

## 4. 词库与学习数据



- 统一词库：单文件 SQLite，`entries(code, word, score, pinyin, initials)` 双键——code 供双拼、pinyin/initials 供全拼/简拼，一套库两模式共用；DictionaryDB 单连接 mmap，查询走统一 entriesSQL 模板、LIMIT 绑定在最后。score 经 wordfreq 重排（频率口径），增量包来源优先分与频率分分通道（见 ARCHITECTURE 三通道，口径仍有效）。
- 分发：云端 manifest + 基础包 natural-standard（旧五包+人名+古诗词整合）+ 扩容包 natural-expand（雾凇/白霜开源源）；设置里手动检查更新、增量合并（基础包+增量包合并，不整包替换、不重下），不自动检查。成人词随基础包默认带入。
- 云端词库候选：服务端 entries 带 pinyin/initials 列，接口 mode=shuangpin/quanpin；线上库含 slang 层，重跑 build_cloud 覆盖会丢 slang 须合并（运维约束，写进构建脚本注释与本文）。
- 词库补充禁止自拟（需求 7.3）：全部现成源、注明来源；新源进包前核授权（上架口径需求 8.1）。
- 学习存储：LearningStore 统一持久化（userCounts/codeCounts/codeCountTimes/userPhrases/bigram/context 等表，各有硬上限与衰减，见第 5 节配额）；选词学习调频、自组词整词记、长按重置词频。学习失效走 CacheRegistry 声明式失效，不全清缓存。
- 历史双拼 codeCounts 引擎合并后未迁移、靠双写积累（需求 8.6）：设计上迁移是一次性键空间映射（双拼码→解码拼音），做不做待定；不做则常用词排序靠双写慢慢恢复，属已知取舍。
- 词库/学习数据格式版本号与迁移框架：现靠字段兼容与守卫加载（loadGuarded）；目标是显式 schema 版本 + 迁移函数 + 单测覆盖旧格式样本，上架前必须（用户数据不可丢）。

## 5. 内存设计

统一内存管理为唯一口径（MEMORY-MANAGEMENT.md），核心机制：

- 预算：长句打字稳态 mem ≤ 40MB、peak ≤ 45MB（17PM 基线；13PM 同口径、avail 更紧靠压力分级提前动作）。子系统配额：引擎缓存合计字节上限 ≤ 4.5MB（各池条数+字节双上限）、候选全集单次 ≤ 约 800 条、展开按钮池 hide 后 ≤96 按钮/32 行、学习/bigram 各表硬上限、面板声明常驻/可拆。新常驻分配先对预算再写代码。
- 回收机制：CacheRegistry 统一注册（Engine/VC/QuanpinEngine 各一份注册表、同一机制），缓存统一 HalfEvictingCache（条数+字节双上限、淘汰最旧一半、hide trimHalf、压力全清）；arena relief 统一单点（malloc_zone_pressure_relief 只经一处调用）；idle 4 秒走同一 trim 机制释放 scratch 池。
- 压力分级（avail=os_proc_available_memory）：正常 >64MB 全功能；紧张 ≤64MB 不触发新模型加载；警告/压力事件 trimMemory(full) 清缓存/释模型（60s 冷却）/拆面板/清池/拆闲置 VC/arena relief；hide 时 trimMemory（非 full）保模型与温缓存。功能保留：压力只降常驻与缓存，不砍联想/rerank/候选全集。
- 生命周期：VC viewWillAppear 建树、viewWillDisappear 拆树，系统预创建 VC 不建树，闲置 VC 压力时拆（vc 骨架累积与泄漏的区分靠 live vc/keys/candBtn 与 vcDeinit 对账）；切屏只留一个玻璃树；面板 letters 常驻、numbers 压力可拆、clipboard hide unload。
- 图片管线：背景图 App 侧 ImageIO 降采样 ≤900px 存一份 JPEG（keyboard-bg.jpg），扩展侧同一 thumbnail 路径解码、只驻留一张、clear/teardown/pressure 释放，常驻约 2.7MB 封顶；猫图只驻留当前一只、绕开 UIImage named 缓存；落叶进 VC CacheRegistry trim 组。图片关闭/删除路径与打开路径同等审计（释放链完整性见缺陷清单）。
- 冷启：substrateReady 就绪门——词库基底（wordfreq 索引/overlay 解码）建完才放行模型预热（VimeMLReranker.schedulePrewarm 轮询、同一 generation 取消语义），逐文件 autoreleasepool 排空；联想不等待预热、懒加载不变。
- 度量：PerfLog 全量日志（mem/frag/allocated vs inUse、live、caches、vmtags、lifecycle、panelClose、thermal、阶段计时、seg、rerank detail），整份归属（需求 6.8）。
- frag/arena 平台的机制级治理：现靠 relief+trim 缓解，allocated 与 inUse 差长期 60MB 量级；目标设计是分配类隔离（大块临时分配与常驻对象分区分池、scratch 池化复用不交错钉页）+ 平台水位进验收表。现状与证据见缺陷清单。
- mem/peak/frag 各档数字线（需求 8.7）：现为场景对照口径，定表后进第 8 节质量门。

## 6. 性能设计



- 索引与查询：统一库双键索引；byPinyinPrefix 带 initials 约束（防 pinyin 范围全扫排序）；corrected 变体 chunked IN 批量预取、不写 queryCache 防污染；模糊音走原 spanWords 不白预取；已知音节边界贯穿 beam/span（双拼路径不裸枚举）。
- 缓存：query/edge/cand/char/pair 等池进 CacheRegistry，recency touch、模式隔离（双拼会话 qp 缓存全 0、qpPair 共享 memo 除外；appear 时 release 对侧缓存）；fetch 深度修剪、去冗余音节过滤。
- 冷启预热：substrateReady 门控 + 模型间 relief + 加载日志可见；模型 small 档常驻、large 退役永不加载、不回退 CPU 包（ANE 版）。
- 计时对照硬门：合并类改动离线双路径（双拼输入/全拼输入）compute 计时对照、超线不推（需求 6.5）。
- beam/span 剩余大头的机制优化（枚举剪枝/索引/批量查询复用）与全拼长句 beam 百毫秒级问题；现状数字与归属见缺陷清单。优化只许动统一机制，禁止砍候选/纠错/联想换速度。

## 7. 联想与模型

三来源分开记死（需求 3.3.2）：

- 本地大模型（蓝 ◆）：VimeML ANE 版 small 档，rerank 头部 16 + 联想生成；发完消息清栏、句尾不续写、联想词 ≤4 字、去泛化（空上下文重评分算条件增益）；预热门控见第 5 节；诊断摘要持久化（模型+iOS 版本为 key）防复制日志重复物化。
- 云端大模型（绿 ✦）：OpenAI 兼容接口，用户在 App 填地址/Key/模型名；新请求取消旧请求、同刻最多一个在跑；Key 剪贴板/UserDefaults 逻辑不碰（需求 7.2），配置不得进剪贴板历史。
- 云端词库（黄云朵）：见第 4 节；防抖 120ms、长串分段查、条带/展开共用合并、质量门。
- 准入与取消：联想统一准入（上下文、时机、词频门），必须跑、不许以内存紧关闭（需求 3.3.1），压力时只降上下文长度/频率；打字继续即取消未完成联想/云查，结果不回填过期 buffer（generation 守卫）。
- 万象语法模型 RIME-LMDG：gram 搭配分进 beam/rerank 融合（GramModel，pair memo 跨键缓存），长句纠错与组句证据。
- 联想质量的离线评测（贴上下文率、泛化词占比）尚无指标体系，现靠真机样例；目标是建联想评测集进第 8 节门。

## 8. 测试设计



- 现状：无 Swift 单测、CI 只有 build job；离线 Python 评测在跑（tools/eval_audit.py、eval_quanpin.py、eval_long_jianpin.py、eval_rank.py 双拼、eval_merge/eval_prefix_curve），审计集 fit/test 分开、真机案例不进拟合集。project.yml 已加 ShuangpinTests target 与 CI test job 改动（工作区未提交），落地后 test 红不出包（需求 6.1/6.2）。
- 单测分层（目标）：①纯函数层——展示序纪律（CoverageDiscipline 已抽 Shared 供测）、双拼解码、音节切分、packSyllable 长串边界、英文准入判断；②机制层——CacheRegistry 回收/失效声明、学习存储读写与上限、预热门控状态机、背景图删除释放链（引用置空/图层拆除可断言部分）；③集成层——引擎候选基础行为（整词压单字、单字母出字、简拼头部、纠错不越 exact）在小词库 fixture 上跑。不可测的内部逻辑先抽纯函数，不为测试加平行实现。
- 离线评测（现状+目标）：改候选必跑 eval_audit+eval_quanpin+eval_long_jianpin+双拼 eval_rank，数字进汇报，超时如实说；审计按输入类全扫（2/3/4 音节、简拼、混输、typo、长串边界、强学习模拟），partialAboveExactFull=0 为硬指标。
- CI 门：test job 先于 build，build 成功 test 失败=失败不交付；打包只在用户说「打包」时（需求 7.1），版本号打包成功才增。
- 真机验收：以用户打未报告同类词为准（需求 6.7）；日志整份归属；双拼回归同批列数字、模式隔离验缓存全 0。
- 单测覆盖范围与离线评测分工（需求 8.11）：建议口径——单测守基础行为与机制不变量，排序质量归离线评测，待用户确认。

## 9. 待拍板对设计的影响

| 需求待拍板 | 影响的设计面 | 未定时的设计姿态 |
|---|---|---|
| 8.1 上架授权（GPL 词库/万象/VimeML） | 词库源、模型、en_words 可否闭源收费；可能换源/开源 | 词库构建保持来源可替换（build 脚本分源），不写死单一源假设 |
| 8.2 目标用户与定价 | 功能分层、默认开关 | 不预设免费/付费分界 |
| 8.3 九宫格 | libime T9 profile 键位映射，引擎解码零改 | 已落地 1.0.106 |
| 8.4 其他双拼方案 | 解码表参数化（现自然码写死） | decode 表结构可换、暂不抽象 |
| 8.5 成人词开关 | 基础包拆分与设置项 | 现随包默认带入 |
| 8.6 学习数据迁移 | 一次性映射+单测 | 双写积累中 |
| 8.7 验收数字表 | 第 5/6 节预算表与 CI 门 | 场景对照口径 |
| 8.8 语音 / 8.9 账号同步 | 新子系统（录音权限/网络同步） | 不预留代码 |
| 8.10 README/ARCHITECTURE 更新 | 文档地位 | 本文定版后取代总述 |
| 8.11 单测范围 | 第 8 节分工 | 按建议口径先行 |
| 8.12 云联想默认/内置服务 | Key 管理、服务端成本、隐私 | 现状用户自填 Key |
