# libime 整套换引擎离线原型（2026-12-28）

用户拍板整套换 libime，先原型实测、不过门不集成。本文只报数字与代价，不估工期。

## 原型构成（桌面 Linux，官方原样）

- libime 1.1.18（fcitx）+ fcitx5-utils + kenlm（子模块）+ Boost 1.83 头文件/iostreams + zstd，手动编子集通（C++20）。
- 数据用官方发布：词典 dict-20261226（sc 309718 条 + extb 17960 条，构建后 sc.dict 4.5MB、extb.dict 160KB）、语言模型 lm_sc.arpa-20260629（trigram，量化 trie 构建后 sc.lm 34MB）。sha256 与上游 CMake 清单一致。
- 配置按上游测试口径：NBest=2、ScoreFilter=1.0、Fuzzy=Inner+CommonTypo+AdvancedTypo+Correction、Qwerty correction profile、自然码双拼 profile（带 correction）。
- 工件：`~/workspace/libime-proto/`（probe/eval 程序、data/、build.sh）。

## 样本（双拼自然码）

| 输入 | libime 前列 | 现行 1.0.98 |
|---|---|---|
| uiyidm | 十一点 / **是一点** / 时一点 | 十一点首选，是一点不出现 |
| jqco | 纠错首选 | 纠错首选，后排垃圾（1.0.97） |
| muzi | 母子首选 | 母子靠 rerank |
| hwmulj | 花木兰首选 | 分类包后首选 |
| ckxtqn | 曹雪芹首选 | 分类包后首选 |
| vkui | 招式 / 肇事 / 昭示 | 正是/正式压本身词（旧 fork） |
| lcysvs | 了臃肿，廖永忠不在前列 | 采用中压廖永忠 |
| xmbxjivedabk | 先别急着大宝 / 先别急着打包 | 先别急着打包首选 |
| zfmeyedziuxm | 怎么也得出现首选 | 怎么也得出现首选 |

组句问题解决：是一点进第二、与十一点分差 0.04 log10，上下文可翻。代价样本：lcysvs 廖永忠缺失——官方词典只有 31 万条，万象 163 万条，专名覆盖差一截；补万象词条进 libime 词典格式是数据工程，权重口径要对齐 LM，不能照搬。

## 同集评测（与 librime 上游对比，桌面）

| 集 | libime top1 | librime 上游（纠错关）top1 | librime 纠错第二档模拟 |
|---|---|---|---|
| eval_merge 228 | 181 | 194 | 194 |
| 语料整句 2300 | 1269 | 1293 | 1293 |
| inject clean 390 | 360 | 360 | 360 |
| inject neighbor 390 | 101（top5 118） | 13（top5） | 149（top5） |
| inject delete 390 | 64（top5 80） | — | — |
| inject insert/confusion/transpose | ~0 | — | — |

读法：正常打字 libime 略输 librime（merge −13、语料 −24），主因词典小；纠错只纠邻键（Qwerty correction），漏键/多键/颠倒/混淆基本不纠——这是上游原样能力，不是配置没开。换整套解决组句与候选表干净，纠错面比自创 fork 窄、比 librime 关纠错宽。

## 速度与内存（桌面量级，非真机）

- 每键增量：merge 集 avg 2.42ms、p95 3.17ms；语料 avg 2.70ms、p95 4.06ms；注入 avg 2.35ms、p95 3.78ms。桌面 CPU 与 iPhone 不可直比，只说明量级不爆。
- RSS：加载后 46MB，评测后约 50MB（桌面进程含 LM mmap 页）。真机扩展内存须集成后实测，桌面数不作承诺。
- 数据体积：词典 4.7MB + LM 34MB，远小于万象语法模型 366MB；走 manifest 云端包不内置，与现行通道兼容。

## 授权（上架收费相关）

- libime、fcitx5-utils、kenlm 均为 LGPL-2.1-or-later。静态链接进闭源收费 App：LGPL 要求用户能替换该库重新链接，iOS App Store 分发下实际无法满足，业界通行判断是静态链接 LGPL 与 App Store 闭源收费冲突；动态框架在 iOS 上同样受签名与商店规则限制。librime 是 BSD，无此问题——这是换 libime 最大的非技术代价，须用户明确接受或另寻授权（联系作者商业授权未核）。
- Boost（BSL）、zstd（BSD/GPLv2 双选）无障碍。官方词典/LM 数据授权未在发布包内核到明确许可证文本，集成前须核来源授权。

## iOS 集成路径

- 无现成 iOS 集成。代码是标准 C++20，无平台专有调用挡路（fcitx-utils 子集可裁剪：log/fs/utf8/stringutils 等，event/standardpaths 等桌面件可剥离）。
- 依赖面：Boost 头文件为主（iostreams 需编三文件）、zstd、kenlm。都可进 ThirdParty 源码构建，与 librime 现行方式同类。
- 学习/用户词：libime 有 UserLanguageModel + history bigram + 用户词典槽位，现有学习记录需一次性导入映射，pin 语义需在保留层实现。
- 黄云/联想/计算器/剪贴板/UI 保留层不变，只换码→候选数据源，与上次换引擎同口径；旧 librime 归档备份零纠葛。

## 门槛判断

- 过门项：组句（是一点）、候选表干净、整句量级、数据体积、速度量级。
- 不过/待决项：①LGPL 上架冲突；②词典覆盖（31 万 vs 163 万，廖永忠类专名缺失，补万象数据是额外数据工程）；③纠错只邻键；④真机内存/速度未测。
- 结论：技术原型成立，集成前用户须先定 LGPL 与词典补齐两件事。数字如上，不估工期。

## 补万象词典原型（2026-12-28，用户批准）

万象基础/单字/多音+分类表去重补入 1680722 条，权重 0 对齐（libime 权重为小幅修正、LM 主打分），补词包 29MB。同集：merge 181→187，语料整句 1270→1312（librime 上游 1293），clean 360→363，邻键纠错 101→100，每键 2.49→2.62ms。样本：uiyidm 十一点/是一点、jqco 纠错首选、muzi 母子、花木兰/曹雪芹首选。廖永忠万象源缺失，未补。过门，进集成；LGPL 授权先放着（用户定）。

## 集成落地（2026-12-28，1.0.99）

- ThirdParty/libime 源码构建（libime 1.1.18 + fcitx-utils 子集 + kenlm + zstd 子集 + Boost 1.83 iostreams，CI 编 xcframework，同旧 librime 方式）；桥接壳 bridge/libime_bridge.cc 唯一自写 C++，配置与原型一致，导出分数为同 consumed 组内名次（原始分跨车道不可比）。
- Swift 桥 LibimeBridge 替换 RimeBridge 数据源，UI/黄云/联想/pin/计算器/剪贴板保留；学习走 libime user dict + history，旧学习表一次性 TSV 导入（新 marker，原始表不删，pin 仍读旧表）。
- 数据走 manifest 云端包不内置：kind engine-data 主词库（sc+extb+supp+lm+version，dicts/engine/）、engine-pack 软词库（旧增量 dual 源与主集去重 17887 条，dicts/engine/packs/engine-soft/）；font-pack 不变；旧 rime-* 条目留 manifest 供旧版回滚、本版忽略。学习数据 dicts/engine-user/ 独立于包目录。
- 旧 librime 整套归档 LegacyEngineBackup/librime-1.0.98/，零纠葛；CI 终二进制验 libime 符号在、无 librime 符号。
- 待真机：首选/组句/纠错手感、速度内存（桌面每键约 2.6ms、RSS 约 105MB 含 mmap）、数据包下载导入、软词库首选。
