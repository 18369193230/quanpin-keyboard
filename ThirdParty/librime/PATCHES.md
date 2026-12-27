# Patches on upstream librime 1.17.0

2026-12-27 用户拍板：用开源原样。自创纠错/定价全部删除，
引擎恢复上游原文件。离线同集对比（上游+万象配方 vs fork）：
clean 359 vs 355，merge 179/196、rank 185/202，注入纠错
上游基本不纠（混淆/多键 0、颠倒 9、邻键 54、漏键 152），
简拼 20/23，整句 28=28。纠错代价明知并接受。

已删除（源码树不再含，`patches/` 仅存档历史 diff、不再应用）：
correction-edges、decoupling、gate、abbrev-prior、compute-cut、
aux-exact/corr-margin、correction pricing。恢复上游原文件的
14 个：algo/syllabifier.cc/.h、dict/dictionary.cc/.h、
dict/prism.cc/.h、dict/table.cc/.h、dict/user_dictionary.cc/.h、
dict/vocabulary.h、gear/poet.cc、gear/script_translator.cc/.h
（5928→4334 行）。与上游的全部剩余差异只有下面四项平台裁剪
与候选查询薄壳，均不改排序/纠错/词库格式。

## 1. ios-trim（平台裁剪）

OpenCC 可关，默认 ON 保上游/桌面行为，iOS 构建脚本传 OFF：
`CMakeLists.txt` 新增 `option(ENABLE_OPENCC ... ON)`；
`src/CMakeLists.txt` OFF 时移除 `simplifier.cc`；
`src/rime/gear/gears_module.cc` simplifier 注册以
`#ifdef RIME_ENABLE_OPENCC` 包裹。schema 不得引用
`simplifier`。glog 走上游 `ENABLE_LOGGING` 开关，传 OFF。

## 2. leveldb-cache（平台裁剪）

`dict/level_db.cc`：LevelDB 显式 block_cache 1MB +
write_buffer 1MB + max_open_files 32（默认 8MB+4MB/库
常驻，双 schema userdb+reverse 多库叠加 allocated 平台；
用户词库工作集远小于此）。cache 所有权在 wrapper，
关库后释放。不改数据格式与查询语义。

## 3. octagram-anchor（平台裁剪）

`src/rime_api.cc`：`rime_declare_module_dependencies`
调用 `rime_require_module_octagram()`，防静态链接
dead-strip 掉 grammar 模块注册（1.0.93 gram=n/a 根源）。
CI nm 检查最终二进制含该符号。

## 4. candidate-query（薄壳，非引擎改动）

`src/candidate_query.cc`（aux_source_directory 自动收录）：
结构化候选 C API，骑上游 session API（一 schema 一缓存
session，set_input 后读 composition menu genuine
candidates，菜单序即上游序、原样导出）。
logScore=DictEntry.weight（nat，词频+octagram 语法+
学习+上游拼写 credibility）；source 只有 word/sentence；
intended_code 由 entry.code 经上游
Table::GetSyllableById 拼出（userdb 条目用其 key），
供学习回写与展开码标。learn/forget 走上游
UserDictionary UpdateEntry；deploy 以 schema/bin/gram
stamp 判变化；sync_userdb 恢复学习迁移快照
（max-merge 后改名退役）。用户数据目录经
`RIME_USER_DIR` 传入。engine version 返回上游
`get_version()` 原样（日志标识 librime-upstream/1.17.0）。
