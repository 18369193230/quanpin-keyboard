# Fork patches

源码树已含以下全部补丁（定版工件原样导入）；`patches/` 存档原始
diff 供审计，顺序即应用顺序。每条：改了什么、为什么、对应方案节。
新补丁在此登记，清单外文件改动须先说明必要性（ENGINE-DESIGN §0.1）。

## 1. correction-edges（`patches/correction-edges.patch`）

纠错融进音节图匹配层（ENGINE-DESIGN §2.1/§2.2）：

- `dict/prism.h/.cc`：trie 子节点枚举接口。
- `algo/syllabifier.h/.cc`：`BuildSyllableGraph` 加四类编辑转移
  （邻键/混淆替换、漏键、多键、相邻颠倒），边带
  `is_correction` + credibility 扣编辑代价；状态/边硬上限防爆炸。
- `dict/dictionary.cc`、`dict/table.h/.cc`、`dict/vocabulary.h`：
  纠错边贯穿词典查询与词图。
- `dict/user_dictionary.h/.cc`：纠错边查到的用户词不享优先权、
  学习回写用意图码。

## 2. decoupling（`patches/decoupling.patch`）

`gear/script_translator.h/.cc`：新增配置键
`translator/enable_correction_edges`，与上游 `enable_correction`
解耦——关上游纠错、开 fork 编辑边（原型第二轮定版口径；
键缺省时回退跟随 `enable_correction`）。

## 3. gate（`patches/gate.patch`）

纠错边门控（原型第三轮）：`algo/syllabifier.h/.cc` +
`gear/script_translator.h/.cc`。exact 整句 parse 存在时分 kind
抬边价 + 长度斜率、abbrev parse 时制造全拼节边、全拼 abbrev
delta 定价——区分 clean 整句与真错输入，压纠错边抢正常首选。

## 4. abbrev-prior（`patches/abbrev-prior.patch`）

简拼先验重加权（原型第三轮）：`dict/dictionary.h/.cc`、
`dict/table.h/.cc`、`dict/vocabulary.h`、
`gear/script_translator.h/.cc`。候选经 abbrev 拼写到达时词重向
先验表靠拢（`translator/abbrev_prior_lambda/_file/_frac_pow`
配置，仅全拼 schema 开）。先验表数据不在本目录（词库通道下发，
来源与授权边界见 ENGINE-PROTOTYPE 第三轮：SUBTLEX 限非商用，
上架前换源）。

## 5. ios-trim（本次 iOS 集成新增，无存档 diff，改动如下）

OpenCC 可关（ENGINE-DESIGN §1.1「先试 CMake 关掉」），默认 ON
保上游/桌面行为，iOS 构建脚本传 OFF：

- `CMakeLists.txt`：新增 `option(ENABLE_OPENCC ... ON)`；
  OFF 时跳过 `find_package(Opencc)`，ON 时定义 `RIME_ENABLE_OPENCC`。
- `src/CMakeLists.txt`：OFF 时从 gear 源列表移除 `simplifier.cc`。
- `src/rime/gear/gears_module.cc`：simplifier 头文件与组件注册
  以 `#ifdef RIME_ENABLE_OPENCC` 包裹。

影响面：schema 引用 `simplifier` 滤镜时组件不存在（我们的 schema
不用简繁转换）；其余组件/排序/词库格式零改动。glog 不需补丁：
上游已有 `ENABLE_LOGGING` 开关，构建脚本传 OFF。

## 6. candidate-query（本次集成新增，无存档 diff）

结构化候选 C API（ENGINE-DESIGN §3），`src/candidate_query.cc`
（aux_source_directory 自动收录）：

- `rime_query_candidates/free/learn/forget/trim_memory/
  sync_userdb/deploy/has_dictionary/preedit/
  sentence_aligns/engine_version/dict_version` +
  内部 `rime_resolve_reading`（学习迁移读音解析）。
  骑 librime session API（一 schema 一缓存 session，
  set_input 后读 composition menu 的 genuine
  candidates）；logScore=DictEntry.weight（nat，
  词频+octagram 语法+学习+码道 credibility，纠错
  已定价），source/editKind/editCost 由
  corr_edits/corr_sig/corr_first_cost 导出，
  consumed/coverage 由 candidate span 导出，
  learnInScore/learnPinned 由 commit_count 导出
  （pin 判定在 Swift 合并层读学习表，§5）。
- `dict/vocabulary.h`：DictEntry 加 `intended_code`
  （意图音节，空格连接的带调拼写）；`dict/dictionary.cc`
  Peek 时由 table syllabary 填，`dict/user_dictionary.cc`
  由 userdb key 填。学习回写与展开码标用它。
- 用户数据目录经环境变量 `RIME_USER_DIR` 传入
  （桥接层从 App Group 容器设置，C 契约不带路径）；
  deploy 以 schema/bin/gram 的 stamp 判变化，
  grammar .gram 缺失时 octagram 无模型、poet 回退，
  不崩。sync_userdb 恢复学习迁移快照
  （`<dict>.userdb.txt`，max-merge 后改名退役）。

## 7. compute-cut（2026-12-27，无存档 diff，改动如下）

奇数长度音节图膨胀与组句准备重复查询（真机 compute-sp<=8
p95 23.94ms、allocated 平台爬升的 fork 侧机制）：

- `algo/syllabifier.cc`：尾部 abbrev cover（normal/fuzzy 前缀 +
  末音节 abbrev，如双拼奇数长）时剪枝按 fuzzy 口径，只保留尾部
  abbrev 边与「单 abbrev 全覆盖」边（normal 前缀 + 一 abbrev +
  normal 后缀，漏第二键恢复形状）；omission/extra 生成窗口化
  （输入 ≤10 字全开，长输入只开尾部/断裂前沿前 6 字，漏第二键
  靠单 abbrev 解析不受窗口限制）。简拼/混输无 normal 前缀
  cover，森林不动。env 扫参旋钮 `RIME_CORR_LC_WINDOW/_SHORT`、
  `RIME_CORR_NO_TAIL_PRUNE`。
- `gear/script_translator.cc`：PrepareForMakingSentence 复用
  Evaluate 的 start=0 phrase/user 查询（clone + exact/深度过滤，
  不再重走最宽的表查询）；其余起点 Lookup 带每终点 chunk 上限
  （4×max_homophones）、accessor 上限 64、table pops 上限 3000。
  env 旋钮 `RIME_PREPARE_NO_REUSE/_MAX_POPS/_MAX_ACCESSORS`、
  `RIME_CHUNK_MULTIPLE`、`RIME_PHRASE_MAX_ACCESSORS`（缺省 0=
  不限，phrase 候选多样性不截）。
- `dict/dictionary.h/.cc`：DictEntryIterator::Clone（深拷贝
  chunk 表）/TruncateChunks（每终点 top-k，截后恢复 best-first）；
  Lookup 透传 chunk/accessor/pops 上限；abbrev 先验表 reserve。
- `dict/table.h/.cc`：Query 带 max_pops/max_accessors_per_end
  （每终点 accessor 按 credibility+head weight 留 top-k）；
  visited 键由 string 改打包整数键（原每 pop 一次堆分配，
  喂碎片）。
- `dict/level_db.cc`：LevelDB 显式 block_cache 1MB +
  write_buffer 1MB + max_open_files 32（默认 8MB+4MB/库常驻，
  双 schema userdb+reverse 多库叠加 allocated 平台；用户词库
  工作集远小于此）。cache 所有权在 wrapper，关库后释放。

离线守门（proto-work 同集，set_input）：merge196 rank202
简拼23 混输5 长简拼4/4 与基线持平，注入 clean355 邻238
混314 颠270 持平、漏192 插340 各 +1。桌面计时（merge/rank
句前缀，2 趟取后趟）：双拼奇数 ≤8 avg15.3→3.1ms
p95 60.4→10.7，奇数 9–15 avg138.8→16.1 p95 378→47.7；
全拼全长 avg28.0→3.8。奇数 9–15 每查询堆分配量
29.3MB/476k 次→3.65MB/71k 次（LD_PRELOAD 计数）。保留边奇数 9–15 avg1458→716。

## 8. aux-exact + corr-margin（2026-12-27，无存档 diff）

真机 1.0.91 compute-sp<=8 p95 37.25ms（1.0.89 为 23.39）+
纠错占候选头 12/16。根源：纠错图走法是图大小驱动、与表大小
无关，分类包挂载后三张表（主/生僻/分类）每键各走一遍全图；
桌面三表模拟 avg 1.72→6.57ms、p95 5.4→27.2。

- `dict/dictionary.cc` + `dict/table.h/.cc`：辅助包表只走
  exact/abbrev/fuzzy 边（分阶段纠错，fcitx libime 口径），
  纠错生成只在主表；包词 exact 竞争、上下文 rerank 决定。
  三表模拟 avg 2.28、p95 6.92。env `RIME_AUX_FULL_WALK` 关。
- `dict/table.cc`：beam margin 剪枝——纠错 accessor 只保留在
  同终点最佳 exact 头分 6 nat 内（上下文 rerank 有界摆幅
  ~5.5 nat 内仍可翻盘），无 exact 头的终点不剪（真打错全开）；
  纠错状态上界剪枝同 margin。纠错头占比 11.9→10.1/16，
  离线 merge/rank 首选各 +1，注入 neighbor top1 239（关剪枝
  243）、clean 357（356）。env `RIME_CORR_MARGIN/_NO_PRUNE`。
- `dict/table.h/.cc`：TableQuery 状态改固定数组，拷贝零分配
  （原每状态 4 个 vector 堆分配，喂 compute 与碎片）。
- `gear/script_translator.cc`：Evaluate 主查询 chunk 上限
  32/终点（与组句准备同口径，原不限）。env
  `RIME_PHRASE_MAX_CHUNKS`。
- Swift 侧（非 fork）：rerank head 保底半数非纠错候选，
  exact 不被纠错埋出上下文评分窗；成对符号光标后有字不补全。

## 9. correction pricing to open-source scales (2026-12-27)

真机 vkui（zhao shi）首选正是/正式压 exact：gk 声母混淆对被用在
双拼韵母键（k=ao、g=eng），总价仅 2.3 nat。对照开源：fcitx
libime 纠错 factor10×log10(0.5)=2^-10/音节（6.93 nat）、
advanced typo factor5（3.47）、fuzzy factor1（0.69），且
fuzzy/correction 按音节声母/韵母定义、邻键只同行紧邻；
librime 上游纠错一口价 log(0.01)=4.61 nat。落地：混淆对只限
声母位（intended==0）；exact parse 存在时混淆总价抬到上游
4.61（gate floor 2.61）、颠倒总价抬到 libime advanced 3.47
（gate floor 0.94×2 边）、邻键总价 5.7 本在两套之间不动
（floor 1.41）。离线同口径：merge 197→198、rank 204→205、
clean 358→360、neighbor top5 310→322；confusion 注入
132/369→66/182（注入集韵母键互换非语音混淆，libime 亦不纠
远键）。vkui 首选肇事、正是/正式退出前五。
