# 词库发布说明（增量模式）

目标：以后更新词库，用户只下载变化的那部分，不再整包重下、
也不再把之前的包重新合并一遍。

云端目录：`https://jtcdm.xyz/shuangpin/manifest.json`，文件都放在
`jtcdm.xyz/shuangpin/` 下。条目分四种：

- 基础库（无 `kind` 或 `kind=base`）：整包是 `.db` 文件。
- 增量包（`kind=addon`，如成人词库）：整包是 JSON
  （`{from:"", to:版本, upserts:[[code,word,score]...], deletes:[...]}`），
  合并进基础库。
- 诗词包（`kind=poetry`，id `natural-poetry`）：整包是
  `poetry_lines.txt`（锚点<TAB>下一句，锚点排序），不合并进
  基础库，原样存共享容器 `dicts/poetry_lines.txt`，键盘 mmap
  读取；无补丁链，每次整包。安装包不带诗词数据（主 App 与
  键盘扩展都没有），没下载过诗词联想不出；诗词包单独更新、
  不用发新版 App。全量包含著名源后缀锚点+2 字锚点。
- 英文包（`kind=enwords`，id `natural-english`）：整包是
  `en_words.txt`（一行一词、原大小写、按小写严格递增），
  不合并进基础库，原样存共享容器 `dicts/en_words.txt`，
  键盘 mmap 读取，中文模式直接出英文候选（carplay→CarPlay），
  不用切英文键盘；无补丁链，每次整包。安装包内置旧
  `en_words.txt` 作未下载/包损坏时的兜底。

两种条目都支持 `patches`：从旧版本到新版本的增量补丁链。
键盘端行为：

- 本地版本能沿 `patches` 链到新版本 → 只下载补丁文件，
  逐个校验 sha256 后应用到本地库副本，成功才换入。
- 基础库打补丁时，已合并的增量包行只恢复被补丁碰到的那几行，
  增量包保持「已最新」，不重新下载、不整包重合并。
- 增量包打补丁时，删掉的词若基础库本身也有，会恢复基础库
  原行（本地保存了被覆盖的基础行），不会把词彻底删没。
- 兜底整包下载只在这些情况触发：首次安装、本地库损坏、
  本地版本没有补丁链能到达新版本、补丁文件校验失败
  （网络错误不兜底，直接报错等重试）。所以整包文件也要照常
  上传，manifest 里的 `url/sha256/bytes` 必须指向新整包。

## 发新版基础库

1. 用 `build_dict.py` 生成新版 `.db`，版本号定好（如 `2026.12.20.1`），
   文件名带版本号（如 `natural-standard-2026.12.20.1.db`），
   不要用不带版本的名字原地替换已发布文件。
2. 生成补丁（旧版 `.db` 要留档，没有旧版文件就没法做补丁）：

   ```sh
   python3 tools/make_patch.py natural-standard-旧版本.db \
       natural-standard-新版本.db 旧版本 新版本 \
       natural-standard-旧版本-新版本.patch.json
   ```

   脚本会校验两输入同为 `.db`、表结构和行合理、行数没有
   异常跳变；校验不过直接报错退出，先查清原因再发。
3. 上传新整包 `.db` 和补丁 JSON 到 `jtcdm.xyz/shuangpin/`。
4. 更新本地 manifest 副本并上传（`sha256/bytes/entries`
   由脚本从文件自动计算，不用手填；补丁的 from/to、与新整包
   的一致性都会校验，校验不过不写 manifest）：

   ```sh
   python3 tools/update_manifest.py manifest.json natural-standard \
       --version 新版本 --file natural-standard-新版本.db \
       --url https://jtcdm.xyz/shuangpin/natural-standard-新版本.db \
       --patch-from 旧版本 \
       --patch-file natural-standard-旧版本-新版本.patch.json \
       --patch-url https://jtcdm.xyz/shuangpin/natural-standard-旧版本-新版本.patch.json
   ```

## 发新版增量包（成人词库）

1. 生成新版整包 JSON（`from` 留空、`to` 写新版本，
   `upserts` 是全量行），文件名带版本号
   （如 `natural-adult-2026.12.20.1.json`）。旧版 JSON 同样要留档。
2. 生成补丁（输入换成两个 JSON，脚本自动识别；JSON 里的
   `to` 必须与传入的版本参数一致，不一致报错退出）：

   ```sh
   python3 tools/make_patch.py natural-adult-旧版本.json \
       natural-adult-新版本.json \
       旧版本 新版本 natural-adult-旧版本-新版本.patch.json
   ```

3. 上传新整包 JSON 和补丁 JSON。
4. 更新 manifest（`--file/--url` 指向带版本号的新整包 JSON，
   其余同上，id 用 `natural-adult`）。

## 发新版诗词包

1. `python3 tools/build_poetry_lines.py` 重建全量包
   `dict-src/poetry_pack.txt`（全量收集+著名源锚点，源与
   优先级见脚本头；`dict-src/poetry_famous.txt` 是著名源
   子集，仅供核对，不进安装包）。
2. 把 `dict-src/poetry_pack.txt` 复制为带版本号文件
   （如 `natural-poetry-2026.12.20.1.txt`）
   上传到 `jtcdm.xyz/shuangpin/`。manifest 里先要有
   `{"id":"natural-poetry","kind":"poetry",...}` 条目
   （首次手动加，字段同其他条目）。
3. `python3 tools/update_manifest.py manifest.json natural-poetry
   --version 新版本 --file natural-poetry-新版本.txt
   --url https://jtcdm.xyz/shuangpin/natural-poetry-新版本.txt`
   （校验锚点排序与格式，sha256/bytes/entries 自动算）。
4. 最后上传 manifest。用户在 App 点「更新词库」即下载，
   下次打开键盘生效。

## 发新版英文包（natural-english）

1. 备好带版本号的整包 txt（如
   `natural-english-2026.12.18.1.txt`，一行一词、原大小写、
   按小写严格递增）上传到 `jtcdm.xyz/shuangpin/`。
   manifest 里先要有
   `{"id":"natural-english","kind":"enwords",...}` 条目
   （首次手动加，占位 version 写 0）。
2. `python3 tools/update_manifest.py manifest.json natural-english
   --version 新版本 --file natural-english-新版本.txt
   --url https://jtcdm.xyz/shuangpin/natural-english-新版本.txt`
   （校验格式与排序，sha256/bytes/entries 自动算）。
3. 最后上传 manifest（服务器文件记得 chmod 644）。
   用户在 App 点「更新词库」即下载，下次打开键盘生效。

## 发新版符号包（natural-symbols）

打符号的中文名出符号候选（摄氏度→℃、平方米→㎡、
大于等于→≥、箭头→→），走现有增量包通道
（`kind=addon`，双键行），不内置、不新开 kind。
数据源全部下载现成开源表，禁止自拟：雾凇拼音
opencc/others.txt（数学/单位/笔画标点/音乐/键盘符号
段）+ Unicode CLDR 中文注释（箭头/货币等）+ 雾凇
symbols_v.yaml 类别表（星号→★ 等，及 °C→℃ 这类
NFKC 等价合字）；拼音取统一词库读音。构建：

```sh
python3 tools/build_symbol_addon.py --version 新版本
# -> dict-src/natural-symbols-addon-新版本.json
```

上传带版本号的 JSON，manifest 里先要有
`{"id":"natural-symbols","kind":"addon",...}` 条目
（首次手动加，字段同其他条目），再用
`update_manifest.py manifest.json natural-symbols
--version 新版本 --file ... --url ...` 更新，最后
上传 manifest。用户点「更新词库」即下载合并，
双拼/全拼/简拼同一包。符号行 stored score 是
源内优先级，引擎 `frequencyScore` 对无汉字行给
中性地板+小偏移，符号排在名称词本身之后。

## 铁律

- **旧补丁条目和旧补丁文件不要删。** 还停在旧版本的用户靠
  补丁链一节一节升上来；删了任何一节，那批用户就只能整包
  重下（功能不受影响，但违背增量初衷）。
- 每次发版先上传文件、最后上传 manifest，避免用户拉到指向
  不存在文件的目录。
- 版本号只增不改：已发布的版本文件不要原地替换内容，
  改了就发新版本号，否则本地已是该版本的用户永远拿不到修正，
  sha256 也对不上。
- 所有发布文件命名都带版本号：整包带自己的版本、补丁带
  from/to 两个版本。`update_manifest.py` 会强制校验文件名
  和 URL 都带版本且互相对应，不带版本的名字过不了。

## 词频重排（2026.12.14.1 起）

基础库 2026.12.14.1 = 2026.12.08.1 经 `tools/rescore_dict.py` 重排分数，
行不增不减，只改分数：

- 原因：雾凇 base 把手选常用词放在 500000+小偏移 的人工档，
  `log10(weight+1)*1000` 后约 2100 个词（含约 1670 个两字词）挤在
  5695–5710，常用词之间的频率差别全丢了（设计 5700 / 涉及 5699）。
- 做法：2 字及以上、wordfreq 'zh' 有收录的词，最佳读音新分 =
  `round(0.3*旧分 + 0.7*(688*log10(freq)+8560))`，上限 7000；
  688/8560 是单字 8105 分数对 wordfreq 的拟合线（与单字同一尺度，
  引擎常量不用改）；其他读音保持与最佳读音的差值；单字和
  wordfreq 未收录的词不变。
- 词频来源：wordfreq 3.1.1（https://github.com/rspeer/wordfreq ，
  代码 Apache-2.0，数据 CC BY-SA 4.0：维基百科、字幕、新闻、
  Google Books、网页、Twitter、Jieba 词表）。CC BY-SA 4.0 单向兼容
  GPLv3，随雾凇（GPL-3.0）数据一起发布，保留此署名。
- 复现：`pip install wordfreq==3.1.1`，然后
  `python3 tools/rescore_dict.py natural-standard-2026.12.08.1.db natural-standard-2026.12.14.1.db`，
  再按上面「发新版基础库」做补丁和 manifest。

## 发全量合并包（2026.12.18.1 起）

用户定版：中文词库至少百万级、存量包合并成一个大包推送。
新版基础库 = 旧基础包 + 扩容包 + 符号包 + 英文专名行 +
全量补充（雾凇 ext/tencent 网络流行语、白霜 ext/tencent/领域
词库、万象方言/地名/名人/艺人/化学/药品/医学/物种、THUOCL
十一类、AIME 热词；来源授权见 tools/build_full_addon.py 头）。
诗词包独立不并（106MB 整句联想、mmap 机制不同）。

构建：

```sh
python3 tools/build_full_addon.py --version 新版本 \
    --db-out dict-src/natural-standard-新版本.db
python3 tools/build_en_pack.py --version 新版本
```

manifest 迁移：

- `natural-standard` 条目更新为新版整包（无补丁链：增量
  占大头，补丁≈整包，不做）。已装用户点「更新词库」整包
  下载一次，本地已合并的扩容/符号 overlay 由
  downloadFullDictionary 本地重合并，不重复下载。
- `natural-expand`、`natural-symbols` 条目从 manifest 删除
  （内容已并入基础库；旧设备上的 overlay 状态文件保留，
  重合并无害，后续版本再清理）。删除前先确认新版基础库
  已上传且 sha 对得上，顺序：先传整包、最后传 manifest，
  上传后 chmod 644。
- 英文：`natural-english` 条目 kind=enwords（txt 整包，
  同诗词包的下载/原子换入机制，键盘优先读下载文件、
  回退内置 en_words.txt；代码侧 loader 改动随下一版）。
  英文专名行已并入基础库，CarPlay 等在 loader 上线前
  也能经 exact 车道出候选。
- 旧版基础包/扩容/符号文件留在服务器不删，老版本用户
  仍可下载；只是 manifest 不再指向它们。
