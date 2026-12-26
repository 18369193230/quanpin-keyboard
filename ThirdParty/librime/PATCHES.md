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
