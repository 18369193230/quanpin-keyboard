# 统一内存管理方案

2026-12-14 立。背景：长句打字真机日志 mem 35.7→61.8MB、peak 37.0→64.1、
frag 64.5→83.8、avail 141→115。根源不是某个缓存涨了，而是没有统一预算：
各子系统各自决定常驻与上限，叠加后靠 malloc arena 碎片兜底。本文是唯一口径，
新代码的常驻分配先对预算，再写代码；不许再「哪里出问题堵哪里」。

## 1. 内存来源盘点（2026-12-14 真机日志 + 代码）

| 来源 | 常驻形态 | 量级 | 备注 |
|---|---|---|---|
| 本地模型 small 档（score+prefix+step） | ANE 模型 + KV prefill 缓存 | 基线 mem 35.7MB 的主要部分 | 懒加载，只驻留一档 |
| 本地模型 large 档 | 同上，更宽 prefix/suffix | 升级后 mem +26MB、frag +19 | 粘性不降档；加载 5–9s 尖峰。**碎片第一来源** |
| 词库 entries | SQLite mmap + page cache | 文件 12MB，不计 heap | 只读 |
| wordFreq 索引 / overlay 索引 | mmap 二进制（overlay 1494KB mapped） | clean 页可回收 | 不计 heap footprint |
| gram 语法模型 | mmap | 同上 | 查询 3.81ms |
| 引擎缓存 seg/corr/cand/fuzzy/fuzzyV/pair/assoc/shortPrefix | HalfEvictingCache ×8 | 日志实占合计约 0.4MB（fuzzyV 2972 条/239KB 最大） | 旧字节上限合计 8MB，远超实占，上限形同虚设 |
| 学习数据 learn/bigram/context | 字典常驻 | bigram 1830 组 | 随使用增长，persist 逐表编码 |
| 候选全集 + beam dp | 每键临时分配 | yi 全集 155 条；beam dp 状态池 | 临时分配 churn 是 frag 第二来源 |
| 面板与按钮池 | views 444、candBtn 池 70 | 池只增不减（压力时才清） | 展开全集后池可涨到 155+ |
| 剪贴板 | items 0、text 82KB、loaded 0 | hide 时 unload | 已有生命周期 |
| 云端大模型/云端词库缓存 | llm/sentence/cloud 字典 | 日志 0KB | trimMemory 统一清 |

结论：压内存的顺序是 ①不触发 large 档 ②临时分配与池的上限 ③缓存配额。
缓存本身不是大头，但没有统一配额时每个子系统都按「我这点不算什么」扩容。

## 2. 总预算与子系统配额

目标：长句打字稳态 mem ≤ 40MB、peak ≤ 45MB（17 Pro Max 基线 35.7/37.0），
13 Pro Max 同口径（avail 更紧，靠压力分级提前动作）。

| 子系统 | 配额 | 规则 |
|---|---|---|
| 模型档位 | small 常驻；large 仅 suffix>8 token 时升级 | prefix 长只截断到 small 宽度，不升级（2026-12-14 落地）。升级须 avail>64MB（2026-12-14 按 large 常驻 +26MB、frag +19 实测校准：升级需常驻量加同量级峰值/碎片余量，约 2.5x 28MB 加载门；13 Pro Max avail 更紧、提前动作是保守方向，rerank 仍 small 档照常跑）。粘性不降档，避免反复加载尖峰 |
| 引擎缓存合计 | 字节上限总和 ≤ 4.5MB | seg 1.0 / corr 0.75 / shortPrefix 0.5 / cand 1.0 / fuzzy 0.25 / fuzzyV 0.5 / pair 0.25 / assoc 0.25（MB）。条数上限不变。cost 估算须含结构体与字符串堆开销，不许只算 utf8 |
| 候选全集 | 单次 ≤ 约 800 条（1 字母补全峰值 726） | 生成层有界（exact/partial fetch 512、fuzzy 20、beam 剪枝）；候选条窗口 20、rerank 头部 16，不为展示截断生成 |
| 展开按钮池 | hide 后保留 ≤96 按钮 / 32 行 / 32 分隔 / 16 侧栏 | 压力时全清。池是复用不是常驻仓库 |
| 面板 | letters 常驻；numbers 压力可拆；clipboard hide unload | 新面板须声明常驻/可拆与重建成本 |
| 学习/bigram | 全部表硬上限（见下） | userCounts/lastLearned/codeCounts 各 4000→3000；bigrams prev 2200→1800、行 48→32、叶 24000→18000；context 叶 5000→4000、行 16→12；userPhrases 码 3000→2500、行 10、叶 12000→9000；Times 表随主表过滤+每次 persist 孤儿清扫；persist 防抖最长推迟 10s，剪枝不被连续打字无限推迟；phrase 文本 ≤20 字、bigram 词 ≤8 字字节守卫 |

## 3. 池化与临时分配规则

- 每键路径（computeCandidates/beam/fuzzy）禁止无界临时集合：每个 lane 有
  fetch/keep 上界，写在代码注释并注明审计依据，不许拍脑袋数字。
- 大块临时分配（ANE buffer、KV、模型加载）释放后必须
  `malloc_zone_pressure_relief`，且不在持有旧块时分配新块（prefill 已如此）。
- 视图一律池化复用（候选条/展开格/行/分隔），池有上限（见配额），
  超限部分在 hide/压力时释放，不等系统警告。
- 缓存统一 HalfEvictingCache：条数+字节双上限、淘汰最旧一半、
  hide trimHalf、压力全清。禁止新造无界字典缓存。

## 4. 内存压力分级（avail = os_proc_available_memory）

| 级别 | 触发 | 动作 |
|---|---|---|
| 正常 | avail > 64MB | 全部功能照常；large 档仅 suffix>8 可升级 |
| 紧张 | avail ≤ 64MB | 不升级 large（suffix>8 的行不评分、保引擎序）；不触发新模型加载 |
| 警告/压力事件 | 系统警告或 pressure source | trimMemory(full)：清全部引擎缓存、释放模型（60s 冷却）、拆 numbers 面板、清展开池、拆闲置 VC、剪贴板 unload、arena relief |
| hide | viewWillDisappear | trimMemory(非 full)：缓存 trimHalf、清 prefill、展开池裁到配额、剪贴板 unload、arena relief；模型与温缓存保留保 reappear 手感 |

功能保留原则：压力动作只降常驻与缓存，不砍联想/rerank/候选全集功能本身；
紧张级 rerank 仍跑（small 档截断上下文），联想仍跑（28 字上下文 small 档）。

## 5. 生命周期规则

- VC：viewWillAppear 建树、viewWillDisappear 拆树（1.1.14/15 已落地），
  系统预创建 VC 不建树；闲置 VC 压力时拆。
- 面板：声明常驻或可拆；可拆面板压力时释放、按需重建。
- 模型：懒加载、单档常驻、释放带冷却防加载峰叠压力峰。
- 缓存：随词库切换/学习失效定向清理，不全清（全清冷启动卡顿）。

## 6. 度量与日志

每份真机日志必看：mem/peak/avail/frag、vc/keys/candBtn/views、
caches 各条数与 KB、tier 与 loadMs、key/strip/compute p95。
验收线：长句场景 mem 回到 40MB 内、frag 不再随句长爬升、
key p95 ≤1.5ms、strip p95 ≤4ms。超线先查档位（tier 行）与池（candBtn），
再查缓存，不许先砍功能。

## 7. 落地顺序

已落地（2026-12-14）：
1. large 档只由 suffix 宽度触发，prefix 长截断 small 宽度。
2. 候选全集统一（生成不按展示窗口截断），lane 上界有审计依据。
3. 缓存字节配额总和 8MB→4.5MB，candidateCache cost 含结构体开销。
4. hide 时展开池裁到配额上限。
5. 候选生成分头部/全集两档（1.1.22 真机复盘）：每键只生成
   头部（exact keep 32、partial keep 24/长度、单字母 keep 32，
   头部前 20 与全集前 20 一致），展开层打开才取全集。
   离线 lane 行数/buffer：全集 avg 24.4、p95 47、max 155，
   头部 avg 20.6、p95 29、max 44；单字母 y 补全 726→32。
   去重键改值类型（不再每行拼字符串），protectedTexts 不再
   并入全部 exact 文本。
6. beam/fuzzy 临时集合复用第一批：pairMemo scratch 跨调用
   保留容量、rows/pool 改长度索引数组、dp 剪枝单次排序
   分区、fuzzy variants 预留容量、缓存成本插入时存好
   （淘汰不再重算 costOf）。

7. beam dp 回指针（2026-12-14）：状态只存分数/arena 节点号/
   末词/已取 bonus/纠错标记，节点为 parent+word，整句文本
   只在终局 ≤36 个状态重构。每扩张一次的字符串拼接分配
   （统一 beam 2463 次/句）归零，arena 预留容量、增量复用
   上限 12000 节点。评测 top1/top5 与改前一致（171/217，
   后缀搭配同轮落地后 top5 +1）。
8. 学习/bigram 增长审计落地（2026-12-14）：lastLearned
   独立上限（原剪枝挂在已迁移为空的 userCounts 上、永不
   触发）且停写死表；bigram 叶上限 24000→18000（原最坏
   2200×48=105600 叶）；userPhrases 叶上限 12000→9000
   （原最坏 30000 叶）；Times 孤儿每次 persist 清扫；
   persist 防抖最长推迟 10s；字节守卫。全部表最坏叶数
   与内存估算见配额表，理论最坏合计约 7MB 量级。
9. 13 Pro Max 阈值保守校准（2026-12-14）：stay-small
   avail 门 56→64MB，依据 large 常驻 +26MB、frag +19
   实测与 28MB 加载门；真机复测为验证点（看 tier/loadMs/
   mem/peak/frag），阈值只决定是否升级 large，不砍功能。
10. gram/wordfreq 冷页 fault 治理（2026-12-15，1.1.25 真机
    compute p95 61ms / beam-expand p95 50ms）：beam 每键
    gram 探针离线实测 96–970 次/句（erbldowjtcde 970），
    哈希散布在 55MB 表上逐页 fault；pairMemo 只 bound
    单次 beam，增量打字每键重探同批词对。落地：gram
    片段跨键缓存（8192 条上限、半淘汰、最坏约 0.4MB，
    配额计入缓存总账，hide 半裁/压力全清）、键盘出现时
    MADV_WILLNEED 预读 gram 表、wordfreq 索引加载后同样
    预读、pair 词频缓存对 mmap 索引常开（原只 SQL
    fallback 用）、joined 字符串只拼一次、展开池关闭
    展开层时即裁到配额（原只 hide 裁，candBtn 149/
    views 640 常驻）。排序行为不变（纯缓存/预读/池）。
11. 长用爬升治理（2026-12-15，1.1.27 长用 mem 57.6/peak
    62.6/frag 77.2，短用 41 已达标）：分解为双玻璃树
    isHidden 常驻（iosurface 12.7）、展开关闭不清空隐藏
    网格树（池配额被 superview 架空）、arena 只在
    hide/压力归还（allocated 104 vs inUse 27）、缓存字典
    桶容量停在峰值、落叶粒子/图缓存常驻。落地：隐藏面板
    detach（对象缓存复用、surface 释放）、展开关闭清空
    网格+侧栏再裁池、打字停顿 4 秒且 buffer 空时 arena
    归还（30 秒节流、按键取消）、trimHalf 重建字典释放
    桶容量、teardown 清 expandFullCache 与 pending work、
    落叶粒子懒建/stop 释放/图缓存压力清理。目标长用
    mem ≤45/peak ≤50，真机 vmtags iosurface 与 frag 对照
    验证；step 模型闲置释放待测重加载耗时，未动。
12. large 档退役（2026-12-15，1.1.28 切 App 打字后
    peak 81.8/settings mem 80.5/iosurface 31.1）：
    宽 suffix（整句候选 >8 token 是常态）+ avail>64MB
    门在 17 Pro Max 上永不触发，large 一升粘性常驻
    +26MB 不回落，叠加切屏双 VC 玻璃树与 settings
    重面板。落地：rerank/联想永不加载 large（长
    prefix 截断 32、宽 suffix 按共同头扩展共享
    prefix 分组评分、仍宽者保引擎序 nil，rerank
    本身照常跑；存量 large 常驻在下次 ensure 时
    释放换 small）；viewWillAppear 先拆其他 VC 的
    视图树再建自己的（切屏叠加）；隐藏面板 detach
    已在第 11 条。13 Pro Max 同样永不升 large，
    不再依赖 avail 门。验证：loadMs 无 large 行、
    subsys model 只有 t8/p32、切屏打字 peak 回落、
    settings 场景 iosurface 不再 30 量级。
13. 内存收尾（2026-12-15，1.1.29 mem31.5/peak36.7
    大头已治，续日志 settings->letters 瞬时峰54.6/
    frag70.6）：settings 关闭 relief 原在 next-runloop
    快照，letters 玻璃树已叠在 settings 残页上再扫，
    瞬时峰即由此；改重面板关闭/打开时先 detach+同步
    relief 再建/贴新面板。空闲归还原只挂打字路径，
    提交/切面板结束的会话永不扫；改三处都武装（仍
    4秒空闲+buffer空+30秒节流+按键取消）。展开网格
    全量同步重建是 strip-expand 22.8ms 单尖峰，改
    60格分片、签名守卫过期 chunk。tail-sentence
    avg8.3 是单字母前缀范围扫描全长码排序，改26个
    二字母码索引直查。
14. 重面板峰与 tail 冷查（2026-12-15，1.1.30 mem36.6/
    peak49.3/frag73.8，settings->clipboard before56.0）：
    峰不在切面板瞬间，进 settings 时 36 量级、离开时
    56——settings 里复制日志触发 diagnoseComputePlan，
    MLComputePlan.load 逐函数物化模型图，plan 释放后
    arena 页不归还成碎片。改 plan 作用域内释放+每函数
    后 relief；剪贴板解码合并的临时分配在 finishLoad
    后同样归还。tail-sentence avg2.42/p95 10.45 是
    每个新首字母冷扫 26 码+全单字 frequencyScore+
    mmap 散页 fault，暖首字母是缓存命中；改 overlay
    落地后 utility 队列预热 26 首字母（逐个拿锁放锁
    让打字插队，词库切换世代守卫中止），常驻在
    shortPrefix 既有 500KB 配额内。
15. 长用爬升续治（2026-12-15，1.1.31 长用 mem47.8/
    peak53.2/frag70.9/allocated96 vs inUse25）：空闲
    归还每键 cancel+重排 4 秒，连续打字永不到点；
    到点遇 buffer 非空/30 秒节流直接丢弃不重武装。
    改武装一次、到点自检（buffer 非空或距上键<4 秒
    重武装，节流未到重武装），真正空闲时 trimCaches
    半裁重建字典桶解开碎片页钉住再 relief。打字路径
    只多一次 nil 判断。
16. 长用 frag 续治（2026-12-15，1.1.32 长用 mem41.7/
    peak44.4/frag73/allocated96 vs inUse23）：空闲归还
    武装一次已落地但仍要 buffer 空才扫，长句打字思考
    停顿 buffer 非空、提交后立刻下一句，扫永远等不到；
    改只看距上键 4 秒（relief 不碰 buffer/候选），
    节流仍 30 秒。idle 扫范围只含 Engine 缓存，VC 侧
    stripWidth/展开池与 gram fragmentCache 桶在外钉页；
    改一并裁，gram trimHalf 后重建字典存储释放峰值桶。
    不砍功能、不调配额上限。验证：长用停手几秒后
    mem/frag 对照 41.7/73 降，peak 不爬。
17. 长用 arena 平台（2026-12-15，1.1.33 长用 mem46.0/
    peak56.8/frag69.6/allocated96.1 与修前同一平台、
    live vc=5）：连续聊天使用时爆发间停顿 <4 秒，空闲
    扫仍落不了地，arena 停峰值。落地：提交清空 buffer
    的句子边界加扫（next runloop、不进按键路径、30 秒
    节流，与空闲扫共用 performArenaRelief，含
    cloudTitleCache）；teardown 清 per-VC 缓存
    （stripWidth/cloudTitle/llm/llmSentence/calc/
    llmConfig），系统保留的约 5 个 VC 不再各自常驻缓存
    钉页。不砍功能、不调配额。验证：长用 mem/frag
    对照 46.0/69.6 降，peak 不再 56 量级，打字 p95
    不变。
18. trimHalf 空转（2026-12-15，1.1.33 长用 mem55.3/
    peak59/frag71.5/vc=7/candBtn108/allocated108 vs
    inUse36.6）：HalfEvictingCache.trimHalf 淘汰到
    limit/2，而长用缓存多在 limit/2 以下（seg360/1500、
    corr255/1000、cand131/250），扫等于没扫；gram
    fragmentCache 同门。改按实际常驻量半裁。句子边界
    扫节流 30→8 秒（30 秒内 arena 涨回峰值、日志永远
    采在峰上）且先 drain candidateQueue 再 relief
    （in-flight 计算的临时分配钉页）；sweep 时展开池
    只留 32 按钮并清 expandFullCache（池配额 96 是
    复用上限不是常驻目标）。不砍功能。验证：长用
    mem/frag 对照 55.3/71.5 降、candBtn 回落、打字
    p95 不变。
19. churn 治理（2026-12-15，1.1.34 长用 mem57.0/peak61.7/
    frag75.1/allocated108.1 vs inUse33.0、blocks161k，
    缓存合计 <1MB）：根源不是常驻量，是 alloc/free 循环
    与常驻对象交错钉页。①联想 beam 每调用分配约 7MB
    scratch（16 个 KV box 各 221KB + step key/value 数组
    各 1.77MB + allowed 表）解码完即释放；改跨调用池化
    （box 池上限 17、step 数组与 allowed 常量表复用、
    首 hyp box 清零保语义），hide（trimPrefill）与
    release 丢池，离屏不常驻。②8 秒句子边界 sweep 每
    次 trim 半全部缓存、下几键回填，trim/回填循环本身
    散布活桶；改 sweep 只 relief+展开池裁 32，缓存 trim
    只留 hide/压力（trimMemory），配额上限不变。猫图改
    分层包缩 192px 宽（三图常驻约 330KB 解码）。不砍
    功能。验证：长用 mem/frag 对照 57.0/75.1 降、peak
    不再 61 量级，联想照出、打字 p95 不变。

## 2026-12-15 全拼子系统进统一预算（长用 22.8→53.7MB 审计）

根源：全拼引擎四缓存是裸字典（只有 key 数上限、无字节上限、不在日志里），
trim 阈值在插入上限之上等于没裁，满了 removeAll 清仓回填 churn 钉页；
letterKeyButtons 强引用数组 teardown 没清，闲置 VC 各钉 26 个玻璃键；
phrase 池约 7MB 常驻未计入预算。

- 全拼缓存换 HalfEvictingCache（与双拼同一机制）：qpQuery 1.0MB /
  qpEdge 0.25MB / qpCand 0.5MB / qpPair 0.25MB，半淘汰、hide 真 trimHalf
  （含 pairMemo），日志 cacheLine 增加全拼四项。引擎缓存总账：
  双拼 4.5MB 配额实占约 0.4MB，全拼 2.0MB 以内，合计仍按 ≤4.5MB
  量级管理，新增常驻先对账。
- tearDownViewTree 清 letterKeyButtons，keys 与 vc 脱钩。
- phrase 池（box 17×221KB + step scratch 约 3.4MB ≈ 7MB）计入预算：
  hide 释放已落地，在屏常驻按模型子系统计，长用稳态目标据此重校，
  不再用池化前的 ≤40MB 口径判读。
- 全拼 learning 补叶上限 12000（只裁 key 数时内层行无界）。

## 2026-12-15 全拼统一回收审计（candBtn 312 / mem 49.6 / compute p95 50ms）

逐条对全拼新增/改动业务路径审计（基线 = 双拼已验证治理）：

| 路径 | 走统一机制 | 绕过点 | 修法 |
|---|---|---|---|
| 候选按钮池 | 部分 | 池配额（96）只在关闭/hide/sweep 裁；展开打开时全集 300-400 候选全部物化按钮/图层/手势，分配 ∝ 候选数而非视口 | 展开网格懒物化：首建 120 格（覆盖可见行+恢复偏移），滚动接近底部才续建（每 pan 事件 ≤2 chunk）；池与配额裁剪不变，复用同一机制 |
| 展开面板 | 是 | 分片构建/签名守卫/关闭清树都在；但续建无条件跑到全集 | 同上，续建改滚动驱动，pending 在关闭/teardown/重建时清 |
| 候选条 | 是 | strip ≤20 常驻复用 | 不动 |
| 面板切换/重面板 | 是 | 基线 detach+同步 relief | 不动 |
| 玻璃键树 | 是 | teardown 清 letterKeyButtons、appear 拆其他 VC（f56f700）；vc=5/keys=33 证明只有一套树活着，vc 是系统保留骨架 | 不动 |
| 背景图层 | 是 | 一张 ≤900px 解码图，teardown/压力释放，签名重置可重载 | 不动 |
| 色轮 | 是 | 宿主 App 单 sheet，键盘进程无常驻 | 不动 |
| 联想栏/phrase 池 | 是 | 池化计入预算，hide 释放，准入统一（f56f700） | 不动 |
| 全拼引擎缓存 | 是 | HalfEvictingCache 字节配额 + trimMemory 接线（f56f700） | 不动 |
| 空闲归还 | 是 | 武装一次、到点自检重武装，无每键 cancel 老病 | 不动 |
| teardown 清引用 | 是 | 池/缓存/键数组/背景图全清 | 新增 pending 续建一并清 |
| 候选生成量 | 否 | beam 负分尾巴全量准入展开全集（按钮物化源头）；typo 车道在长简拼 buffer 每键跑 ~50 变体 spanWords+8 beam（compute 尖峰+垃圾候选同源） | beam 准入窗（最佳分-2600，exact/fuzzy 豁免）；typo 车道按音节覆盖率门控（简拼意图不进纠错） |

预期真机数字（待验，不得称已修好）：展开打开 candBtn ≤ 约 140（120 格+strip 20）除非用户深滚；关闭后回 ≤116、sweep 后 ≤52；vc 仍约 5（骨架）但 keys 只剩一套；长简拼 compute 尖峰回落（typo 变体海选消失）；mem/frag 长用对照 49.6/66.3 降。

## 2026-12-15 全拼 compute/churn 与组字脱节审计（1.0.5 mem43.8/frag73.4/compute<=8 p95 36.67）

根源不是回收机制缺失（idle 武装一次/自检重武装、commit sweep、hide trim、
teardown、展开关闭清树裁池都在），是全拼每键临时分配绕过双拼已落地复用：
非 beam spanWords 不进 edgeCache（整串+最长前缀每键重跑 tokenizations/
mixed 扫描，前缀 span 正是上一键整串）、mixedWords 每 tokenization 拼接
320 行+去重字符串集+逐行 split pinyin、compositionBonus 每字重查、
beam 剪枝排序逐比较重算 norm 且逐状态拼 group/prefix 字符串、
segmentations/coverage/isSegmentable 同 buffer 多 lane 重复 DP。
落地：spanWords 双深度同进 edgeCache（配额 qpEdge 0.25→0.5MB、
qpCand 0.5→0.25MB，总账不变）、mixed 两页迭代不拼接/单 key 不去重/
Substring 匹配、syllableCount 免 split、charScore 进 HalfEvictingCache
（16KB，trim/clear/换库全接线）、beam norm 预计算+位置数组+打包 group key、
segmentations 可达性剪枝（输出不变）、buffer 特征一次计算多 lane 共用、
fuzzyKey 每 call 一次。idle 武装中央化到 textDidChange（英文/数字/标点/
宿主删除会话原先永不武装）；teardown 补清 modelAssocCache；malloc 行加
reliefs 计数区分「sweep 没跑」与「跑了页仍被钉」。
iosurface 12.2 在 vc=1/keys=33 下是一棵玻璃树的量级（33 玻璃键+候选条+
全尺寸 backdrop），非双树残留；frag 73.4/allocated 96.1 是 arena 平台，
relief 只能归还未被活对象钉住的页，churn 降下来平台才降。
组字脱节（宿主 mkmk/组字 shi wo）：buffer 无 marked text、无宿主绑定，
收起/切字段后旧组字残留。落地宿主上下文指纹（组字开始/部分上屏后捕获，
appear/textDidChange 不匹配则丢弃组字不提交；宿主隐藏上下文时不猜）。
commitBuffer 部分上屏后原用旧候选表二次上屏，改重算余段+无进展守卫。
展开左侧栏：单音节/>8 音节/简拼三类数据为空只剩「全部」，分别修为
单音节给标签、segmentBoundaries 放宽 36 音节、简拼按字母标签走同一
渲染/过滤机制。验证线：compute<=8 p95 36.67→≤18、avg 9.20→≤5；
停手 5 秒后 reliefs 增加且 frag 73.4→≤60、mem 43.8→≤41（同场景对照）。

## 2026-12-15 双拼/共享路径审计（1.0.5 日志全量对账，用户主力双拼）

全量归属：mem 45.7/peak 50.5、mallocInUse 29.7、allocated 100.1/frag 70.4
是 arena 平台（relief 只能归还未被活对象钉住的页；钉页者为模型 phrase 池
约 7MB、玻璃树 views、引擎缓存桶、lastBeam dp/arena、学习表）；iosurface
12.7 在 vc 1-3/keys 33 下是一棵玻璃树（33 玻璃键+候选条+backdrop，背景图
启用时另加一张 ≤900px 解码图），非双树残留；external 为 mmap（词库、
overlay 187737/1660KBmap、wordFreq 335990 条×16B≈5.4MB mapped、gram），
clean 页可回收不计 heap；clipboard textKB=82 loaded=0 是 unload 后保留的
last-known 计数，解码历史不在内存。panelClose settings->letters
47.6->49.5：before 是 settings 打开态（letters 已 detach、玻璃面已释放），
after 是下一 runloop（letters 玻璃面重分配、settings 面未必经 CA 排空），
旧口径分不清泄漏与面重贴；改记 settled(+0.6s) 三值，settled 高于开面板前
letters 基线才算泄漏。panels viewsNow=156 是一棵树量级，vcDeinit=13 是
进程累计回收数、live vc 1-3 才是常驻。

模式隔离漏点（qp 缓存在双拼会话有数据）：候选/预览/学习调用点都有
isQuanpin 门控，漏在生命周期——①viewWillAppear 无条件
QuanpinEngine.reloadIfDictionaryChanged()，双拼模式也开第二个 sqlite
连接；②同进程先用过全拼后切双拼，qp 缓存只在 hide trimHalf、从不清，
整段双拼会话常驻；③scheduleCandidateRefresh 在 candidateQueue 上重读
isQuanpin，模式切换落在按键与搜索之间时用另一引擎算当前 buffer。
落地：双拼 appear 走 releaseIfResident（清五缓存+关句柄，无常驻时 no-op）、
reload 只在全拼模式、搜索捕获 mode 快照与 buffer 一起传。验收：双拼会话
qp* 全 0、counters qpModeRelease 只在切模式后出现一次。

阶段归属缺口：compute n=465 而 beam/exact+fuzzy/tail n=6/13，根源是
QuanpinEngine 零阶段埋点 + compute 不分模式 + candidateCache 命中不进
车道。落地：compute-sp/compute-qp 分档、qp-span/features/tail/beam/
prefix/typo/finish/single 阶段、sp/qp candHit/Miss 计数、full-sp/full-qp
全集计时、strip-expand 只记展开态。每键新增约 6 次时钟读+封顶数组追加，
与双拼既有阶段同量级。尖峰归属以新日志为准，不预判 lane。

arena 续治：sweep（idle/commit）在 buffer 空时释放 Engine
releaseTransientScratch（lastBeam dp/arena ≤12000 节点 + pairMemo 桶表），
句间 scratch 不再钉页；句中暂停不释放，保增量 beam 复用。展开首 chunk
60->30 格（strip max 27.70 == strip-expand max，同步首 chunk 是尖峰；
可见约 25 格，其余预算随后 runloop 补，懒物化/全集可达不变）。

## 2026-12-16 全部复用批（未打包，未真机验）

机制合并（用户原话：代码没有重复而是重复写的，全部复用；键盘可用内存
很低，优化到极致）：

- 词库单连接：Shared/DictionaryDB 一条 SQLite 连接供双模式（mmap
  64MB、page cache 512KiB、stmt cache 上限 64、一份 entries SQL 模板、
  LIMIT/音节数/词长全部绑定参数）。此前双拼/全拼各开一条、全拼无 mmap、
  各一份 page cache（512KiB×2）与 stmt cache（全拼上限 128）；现在省
  一份 page cache + 一份 stmt cache + 重复 OS 页缓存压力。词库文件被
  替换时任一引擎重开共享连接并通知另一引擎清派生缓存（generation
  同步），不再有切模式出旧候选。导入/合并/打补丁/wordFreq 建索引的
  临时句柄操作的是非活跃文件，仍为局部句柄。
- 缓存注册表：Shared/CacheRegistry。Engine（11 项）、QuanpinEngine
  （4 项）、VC（10 项）各自注册一次，clear/trim/stats/模式释放全走
  注册表，不再手写清单（手写清单曾漏清 pairFreq、pairMemo、modelAssoc、
  settingsLogo、cachedContext）。新增缓存只加一行注册。
- 合并去重：Shared/MergeTable 一份机制，胜出策略作参数（双拼
  first-wins、全拼 max-wins，语义不变）。邻键表、7000 日常带上限、
  4000 联想地板、HalfEvictingCache 全部单点定义（Shared/EngineShared）。
  同值不同义的 4000（单字压缩锚、学习 key 上限）分别命名，不合并。
- gram pair bonus：GramModel 共享 shaped memo（8192 条/0.25MB 配额，
  key 含模式常数），删全拼 pairMemo；双拼 beam 总 bonus 的 per-beam
  scratch 保留（它含词库搭配+用户 bigram 学习，不能跨选词持久化，
  gram 分量已走共享 memo）。
- 模式释放对称：双拼模式全拼缓存全清 + 学习表刷盘后卸载（懒重载，
  刷盘失败保留驻留不丢数据）；全拼模式双拼独有车道缓存
  （seg/corr/cand/fuzzy/fuzzyV/shortPrefix/bestSent/lastBeam/
  pairMemoScratch，配额合计约 4.06MB）释放，共享基底（pair/assoc/
  overlay/wordFreq/学习/单连接）保留。全拼缓存配额合计约 1.77MB
  （query 1.0/edge 0.5/cand 0.25/char 0.016），pair memo 移入
  GramModel 共享 0.25MB。配额是上限估算，非实测 RSS；真机日志前
  不称达标。
- 日志口径变化：PerfLog query 账本现在计全部词库查询（此前
  prefix/联想 fetch 不计）；qpPair 改报共享 memo 占用，双拼会话
  qpQuery/qpEdge/qpCand/qpChar/qpLearn 须全 0，qpPair 可有数据
  （双模式共享）。
- 模式释放边界 relief（2026-12-16 真机混合会话 mem 36.0→47.2、
  frag 61.7→66.1、allocated 84→92、qp 缓存已清零、vc=4/keys=33）：
  vc 是系统保留骨架、只有一棵树活着（keys/candBtn/panels 证明），
  治理没被绕过；平台涨幅是全拼会话 churn（query 25005 次）+
  模式释放只清缓存不 relief——重面板关闭有「先 relief 再贴新面板」，
  模式释放这条边界漏了，释放的页留在 arena、新模式在其上分配、
  平台逐次切换棘轮上升。修：两引擎模式释放返回是否真释放，
  appear 时释放过就 relief（同一边界规则）。另三处并回统一机制：
  DictionaryDB.query 预留容量封顶 64（LIMIT 到 300 全预留是每查询
  约 17KB 临时数组 churn）；cursorDrag 宿主上下文缓存进 VC 注册表
  （拖动被 hide 打断时整份上下文留在闲置 VC 上）；arena sweep 的
  展开池裁剪改走 trimExpandPoolsToQuota(buttonCap:) 单点（原手写
  只裁按钮池、行/分隔/侧栏池 sweep 永不裁），expandFull 改走
  注册表 group 清。未真机验。
- 长用平台续治（2026-12-16 1.0.14 长用 mem 51.3/peak 53.7/
  frag 48.8/allocated 80.1 vs inUse 31.3/reliefs 12，冷启 26.7）：
  逐项归属——caches 合计 <1MB、vc=2/keys=33/panels=1/views=156
  一棵玻璃树（iosurface 12.7）、学习表与 overlay/wordFreq mmap
  正常；平台是 arena 碎片 + 在屏常驻 transient 钉页，其中
  phrase scratch 池约 7MB 只在 hide/release 释放，长用不 hide
  就整段常驻、每次 relief 都归还不了它钉住的页。修：idle
  sweep（4 秒无键、8 秒节流）走同一 trimPrefill 机制释放
  phrase 池（保留 cachedPrefill 免重预填，commit sweep 不释放
  免联想紧接着重分配），释放后 counted relief；联想照常跑、
  下次解码按需重池。另 HalfEvictingCache.touch 热条目每键
  追加 order 对是纯 churn 且 order 容量停峰值，改半窗口内
  不重复记账（淘汰语义不变）。未真机验，验证看长用停手
  5 秒后 mem/frag 对照 51.3/48.8 降、联想照出。
