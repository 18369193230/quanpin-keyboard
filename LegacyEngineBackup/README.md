# LegacyEngineBackup — 旧引擎备份归档（不编译）

状态：2026-12-26 切割批已执行，原文件已移出运行路径（QuanpinEngine/GramModel/DictionaryDB/SyllablePack 已删，Engine.swift 只剩学习/catalog/联想基底），本目录为切割时点原样副本，sha 已核。方案依据 `docs/ENGINE-DESIGN.md` §6.1：
旧引擎代码只做备份、与新代码零纠葛——不编译进 App、不参与构建与运行、
新代码不得引用本目录任何类型/函数/常量。

## 本目录内容（原样副本，逐字节）

| 文件 | 原位置 | 行数 | sha256（归档时） |
|---|---|---|---|
| QuanpinEngine.swift | Keyboard/ | 6449 | 06e572f866cf0bf4048910c7d8e519afb38131518069914025b606644ebee230 |
| Engine.swift | Keyboard/ | 4653 | daa7784b24205cc863dfee9dd60eb6cbc4344a67347025ebcb43fd16c4c354bd |
| GramModel.swift | Shared/ | 606 | a675c1a16d185f15f192b0cb5767e6be2bb459a930119340e9848a29636f5682 |
| DictionaryDB.swift | Shared/ | 218 | 97cd19608c142c875e7b537a06b2ca4dc1820fbce37208924aec5deb0fe4959e |
| SyllablePack.swift | Shared/ | 47 | a3fc99f23a18debe0b213ef6e497b4aa8fb7ad5338c0dca4fe040b09521ebfe8 |
| project.yml.snapshot | project.yml | — | 0b90f7b8afdad35fb74844e228019e716fc8c766a69bbf8a979950f066f14118 |

归档时点：仓 HEAD `c29c83ee3c51090e2d723b84763e04c64c947500`（git 基线
1.0.51）+ 工作树未提交改动（MARKETING_VERSION 1.0.86 / build 224 一带，
含 B 路 RimeBridge 接入中的 Engine.swift）。Engine.swift 归档时 B 路仍在
改它——**切割批必须按当时原文件重新原样拷贝覆盖本目录并更新上表 sha256**，
以切割时点为准冻结，此后只读、不维护、不修 bug、不跟新接口。

说明：
- Engine.swift 整文件入备份只是保完整：其中学习表（codeCounts/
  userPhrases/userCounts/bigrams/contextCounts）、词库 catalog/import、
  联想 substrate 是保留资产，运行路径里继续活着（§3/§5），不属于
  「退出运行路径」的部分；退出的是其旧词库查询/overlay/frequencyScore
  等旧引擎面。学习数据文件本身不在本目录、永不进备份。
- QuanpinEngine.swift 是候选生成主体（双拼解码喂全拼引擎、beam、
  纠错、qp 学习表 qp_learning.json 的读写也在内）。
- GramModel.swift 含 GramInstaller（旧 gram 包安装）；DictionaryDB.swift
  是 SQLite 查询层；SyllablePack.swift 是音节打包（PrewarmGate 与引擎
  无关，恢复时可留在 Shared/ 不必回退）。
- 依赖清单（恢复编译所需，均为保留资产不入备份）：Shared/EngineShared.swift
  （Candidate 相关常量/CacheRegistry/HalfEvictingCache/QwertyNeighbours）、
  Shared/CandidatePipeline.swift、Shared/CoverageDiscipline.swift、
  Shared/LearningStore.swift、Shared/DictionaryDownloader.swift、
  Shared/PackageInstall.swift、Shared/Settings.swift、
  Shared/SharedContainer.swift、Shared/PerfLog.swift、
  Keyboard/EnglishWords.swift、Keyboard/PoetryLines.swift，
  以及 VC 层对 Engine/QuanpinEngine/GramModel 的全部调用点
  （Keyboard/VC+*.swift、KeyboardViewController.swift、Panels.swift、
  App/ViewController.swift 的 GramInstaller 调用）。
- 旧词库 kind：base/addon/poetry/enwords（manifest 通道保留，
  rime-* 新 kind 与旧 kind 同通道，见 Shared/RimePacks.swift）。

## 为什么原文件现在还在原位置

§6.1 定的是**交付切割批同批**：摘除 VC/合并层/设置/日志对旧引擎的
全部引用并接新接口的同一批，把原文件移出运行路径。C 路施工时 B 路
正在接 RimeBridge、引用尚未摘完，此时移走原文件会直接打断构建。
所以本批先落原样副本+本说明（备份目录不在 project.yml 任何 target
的 sources 里，天然不编译）；切割批执行最后一步：

```
cd ~/workspace/quanpin-1040
# 先按切割时点原文件刷新副本并核 sha256，再移出原文件
cp -p Keyboard/QuanpinEngine.swift Keyboard/Engine.swift \
      Shared/GramModel.swift Shared/DictionaryDB.swift \
      Shared/SyllablePack.swift LegacyEngineBackup/
sha256sum LegacyEngineBackup/*.swift   # 更新上表
rm Keyboard/QuanpinEngine.swift Shared/GramModel.swift \
   Shared/DictionaryDB.swift Shared/SyllablePack.swift
# Engine.swift：保留学习/catalog/substrate 部分留在 Keyboard/，
# 只摘旧引擎面；整文件删除仅当保留部分已迁出。
# project.yml：删 Shuangpin target sources 里的
# Keyboard/QuanpinEngine.swift（及 Engine.swift 若已迁出），
# ShuangpinKeyboard 的 Keyboard/Shared 整目录 sources 不用改
# （文件已不在目录里）。LegacyEngineBackup/ 不得加入任何 target。
```

切割验收：构建全绿（证明零残留引用）+ 构建产物符号/字符串检查无
旧引擎符号（QuanpinEngine/GramModel/DictionaryDB/qp* 缓存名）。

## 恢复步骤（新方案行不通、整套复用回来时，单独一批）

1. 把本目录 QuanpinEngine.swift 放回 Keyboard/，GramModel.swift、
   DictionaryDB.swift、SyllablePack.swift 放回 Shared/；
   Engine.swift 以备份版覆盖 Keyboard/Engine.swift（注意：覆盖会
   丢掉切割后保留部分的新改动，恢复批须先 diff 学习/catalog 部分
   并合并，学习数据文件不受影响、原表不删）。
2. project.yml 按 project.yml.snapshot 恢复 Shuangpin target 的
   sources（Keyboard/Engine.swift、Keyboard/QuanpinEngine.swift
   两行）与 OTHER_LDFLAGS -lsqlite3；摘除新引擎引用
   （Keyboard/RimeBridge.swift 及 VC 对它的调用、ThirdParty/librime
   链接），同样零纠葛地切，不留双引擎开关。
3. manifest：旧 kind 条目（natural-standard 等）若已下线，从服务器
   /opt/shuangpin-dict 的 manifest 备份（manifest.json.bak-*）
   恢复；rime-* 条目可留（旧代码未知 kind 安全忽略）。
4. 词库包：旧 base/addon 包文件在服务器 /opt/shuangpin-dict 未删
   （增量链纪律），App 内 dict_versions 记录未清即可直接续用；
   已清则走词库页重新下载。
5. 构建+单测全绿后打包；版本号按打包成功才增的规则走。

期间备份只读冻结：不随新代码演进同步改动；真要复用，以归档时点为准。
