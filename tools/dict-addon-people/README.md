# 人名增量包（已上线 2026.12.15.1）

文件：`natural-people-addon-2026.12.15.1.json`，25657 行，789276 字节。
格式与现有增量包一致：`{from:"", to:"2026.12.15.1", upserts:[[code,word,score]...], deletes:[]}`，
自然码双拼编码，合并进基础库，不整包替换。

## 来源（全部现成公开词库，未自拟）

- 万象拼音数据 `amzxyz/rime-wanxiang-data`（CC-BY-4.0）`dicts/mingren.dict.yaml`
  名人词库 22285 条（历史人物/学者/作家/政治家/企业家/公众人物），带声调拼音+词频。
- `aineer/My-Rime-IME-Thesaurus`（MIT）`king.dict.yaml` 历代帝王名字称号 1389 条，无词频。

转换：去声调后用 `tools/build_dict.py` 的自然码 convert 转码；
分数进 exact 高位带（king 8600，mingren 按源词频 8100–8800），
与成人增量包 8100–9200 同口径——全码打人名时 exact 车道靠前；
beam/前缀等频率车道仍走 shadow/中性分，不污染组句。

## 覆盖与重叠（本地旧库口径，仅供量级）

- 与本地 natural-standard.db（268502 行）重叠 2258 行，新增 23399 行；
  与 natural-extended.db（768376 行）重叠 6038 行，新增 19619 行。
  本地库是旧版（2026.12.08.1），真机现行库更新，实际新增更少。
- 颙琰 ysyj、胤禛 ynvf、弘历 hsli、载淳 zlip、刘彻 lqie 均覆盖（king 源）。
  本地标准/扩展库这几个整词全缺，单字咏/颙/琰都在。
- 咏琰不在本包（源词库无此写法）；真机日志实证咏琰在现行库 exact e=6100、
  rerank 前第 3，是模型分 m=-27 压埋，不是缺词——词库扩充治不了埋底，
  需 rerank exact 保护或学习 pin（选过一次后已 pin 第一）。

## 体积与内存

JSON 0.79MB 下载；合并后 overlay 索引约 25.6k 行（约 0.4MB 量级），
SQLite 行增量约 1–2MB。相对现有 overlay 104918 行，增量约 +24%。

## 单字表评估（未准备）

万象 `zi.dict.yaml` 43328 字/51458 行（CC-BY-4.0），相对现行单字
8828 行/7896 字，新增 42700 行/35432 字。整表接入会淹没单字候选、
涨内存，不建议整表；按源词频门槛 100 只新增 4494 行、门槛 10 新增
8992 行，可作后续增量包选项，等用户拍板。

## 上线步骤（等用户发话）

按 `tools/README.md` 增量包流程：上传整包 JSON → manifest 加
`natural-people` addon 条目（update_manifest.py 校验）→ 用户在键盘
设置点检查更新合并。旧包与补丁链不动。
