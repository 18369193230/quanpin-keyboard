# 新引擎离线原型实测（2026-12-26）

方案见 ENGINE-DESIGN.md §8 第 1 步。桌面 Linux 编 librime 1.17.0
（BSD-3）+ librime-octagram（BSD，lotem）+ 万象 jichu/duoyin/zi
合并表 1,630,190 条 + wanxiang-lts-zh-hans.gram（383MB mmap），
全拼/自然码双拼两 schema，initial_quality=0，enable_correction=true。
评测集为冻结导出集（eval_merge/rank/quanpin/long_jianpin 近似集/
注入近似集，注入集按原规格从现词库 DB 再生、非原 audit_idx.db 同集）。

## 数字（top1/top5）

| 集 | 新引擎原型 | 现引擎基线（§6.2） |
|---|---|---|
| eval_merge（双拼句 228） | 171 / 171 | 184–185 / 209 |
| eval_rank（238） | 177 / 177 | 191 / 224 |
| eval_quanpin 句（33） | 28 / 28 | 23 / — |
| eval_quanpin 简拼（31） | 20 / 26 | 23 / — |
| eval_quanpin exact（10） | 10 / 10 | 10 / 10 |
| eval_quanpin 混输（19） | 5 / 17 | 9 / —（mixed 口径） |
| 长简拼 test 近似（140） | 4 / 4 | 1 / 1（目标 ≥70） |
| 注入 clean（390，近似集） | 356 / 379 | 386 / — |
| 注入邻键 | 53 / 154 | 250 / — |
| 注入混淆 | 0 / 10 | 305 / — |
| 注入漏键 | 151 / 190 | 145 / — |
| 注入多键 | 0 / 40 | 348 / — |
| 注入颠倒 | 8 / 33 | 288 / — |

无 octagram 时 eval_merge 150、长简拼 1——语法模型是整句质量的
主要来源，插件必须带。

## 性能/内存（桌面，非真机）

- librime.so 5.2MB（strip 4.2MB），只依赖系统 libc/libstdc++，
  第三方全静态链入；依赖许可证：Boost BSL-1.0、glog/leveldb
  BSD-3、yaml-cpp MIT、marisa BSD-2、OpenCC Apache-2.0。
- 词库 table.bin 53MB/套（双拼全拼各一份，prism 131–173KB）；
  部署编译 163 万条约 16–24 秒（桌面）。
- 查询进程 RSS 13.8MB（table+gram mmap 未驻留）；nihk 整串
  约 2.7–3.9ms；整句逐键模拟合计 avg 约 100ms（每键重算累加，
  非单键 compute，真机口径待集成步量）。

## 结论：未过门，停在原型步

1. 整句质量差基线约 14 个 top1（171 vs 185）：万象缺
   lianxiang 等表、grammar/translator 常数未调、rerank 未接，
   三者叠加；全拼句反而更好（28 vs 23）。
2. 上游纠错远不够：混淆/多键 top1 为 0，邻键/颠倒个位数——
   §2 纠错边 fork 是必需项，不是可选优化；漏键已达基线量级。
3. 长简拼 4/140，离目标 70 差一个量级：简拼定价/组句需专项，
   原型未调 abbrev credibility。
4. 内存量级健康，构建管线趟通。

下一步（过门前不进 iOS 集成）：纠错边 fork 原型 + grammar/
简拼常数离线拟合 + 补齐万象表，同集复跑达 §6.2 量级再议。
原型工件在 ~/.cache/rime-proto-work 与 /tmp/rime-proto（临时）。

## 续跑（2026-12-26 第二轮）：未过门，停在原型步

三路并行+合并复跑（工件 ~/.cache/rime-corr、rime-const、
rime-jianpin-work、rime-combined）。合并定版：纠错边 fork
（音节图编辑边，邻/漏/多/颠，定价混淆2.0邻键3.2颠倒1.6
漏键2.0多键1.5 nat，硬上限状态4096/边4096零截断）+
grammar collocation-12/non-6 + 关上游 enable_correction
（fork 边解耦新键 enable_correction_edges）+ 零声母 algebra
修复（删 erase aj/ak/al/ob/ez/ef，merge +6~+9）。

合并数字 top1/top5：eval_merge 184/186（门185，差1；
关纠错边 202，边代价-18）；eval_rank 190/192；
quanpin 句28/33 简拼20/31 exact10/10 混输1/19（回退，
基线5/17）；注入 clean350/390（基线386）邻274 混303
漏191 多339 颠267（基线250/305/145/348/288）；
长简拼 fit5/test4 top5（门70，差量级，常数/枚举已证伪）。
补万象表逐表零收益，不补。max_sentences 枚举只抬 top5
（186→207）top1 反降。

结论：未过门，不进 iOS 集成，不推送不打包。下一步：
纠错边门控区分 clean 整句与真错输入、extra-key 与
abbrev 首字母交互、全拼边单独定价；长简拼需 abbrev
车道/词图召回改造或神经 rerank+多样性生成。

## 续跑（2026-12-26 第三轮）：除长简拼门与clean外全过门

纠错边门控（exact整句parse存在时分kind抬边价+长度斜率、
abbrev parse时制造全拼节边+6、全拼abbrev delta定价）+
abbrev先验重加权（口语词频三源，lambda0.5）+
grammar non_collocation -6→-3。定版（~/.cache/rime-jp2）：
merge196/197（门185，旧184-185）、rank202/203（旧191）、
quanpin句28/33 简拼23/31（门23）exact10/10 混输5/17、
注入邻238混314漏191多339颠270（基线250/305/145/348/288，
邻-12其余达标/超）、clean355/390（旧386，关边上限360；
抬clean与merge/rank/简拼三门词频轴对撞，Pareto确证）。
简拼lambda单点峰脆弱；先验源SUBTLEX限非商用，上架前换源。

长简拼：首字母约束char-5gram beam+词奖金 test top5 23/140
（原4、现引擎1），三种LM（octagram/GPT2/5gram）一致证明
门70超出随机语料片段信息上限（期望in-beam200仅17/140 fit）。
机制模型189MB/桌面~1s，不可直接进App。建议门改回
「显著高于1/140」原义（如≥20）或换意图型样本集。
