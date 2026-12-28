# ThirdParty/libime — vendored engine

整套换引擎（2026-12-28 用户拍板）：librime 上游原样
（1.0.98）换 libime 上游原样。旧 librime 整套归档
`LegacyEngineBackup/librime-1.0.98/`，与新代码零纠葛
（不编译、不引用、无兼容开关）。

## 构成（官方原样，内存补丁除外）

内存补丁（2026-12-28，1.0.101，真机 1.0.100
mem 134.4/allocated 171.1/avail 42.6 定位）：
只改数据驻留方式，不改候选/纠错/排序方法。
① kenlm 默认 POPULATE_OR_READ 在 Darwin（无
MAP_POPULATE）回退 malloc+read 整份 sc.lm
（34MB 堆驻留）→ languagemodel.cpp 设
load_method=LAZY，文件 mmap 懒分页。
② 系统/扩展词典 DATrie 原为 zstd 解压后整份
进堆（supp 168 万条量级数十 MB）→ 新增
DATrie::loadMappedFile/transcodeMappedCache：
首次加载流式转码为原生布局缓存文件
（user dir/mmap-cache/，源 size+mtime 校验、
pid 唯一 tmp 原子 rename），此后数组 mmap
PROT_READ 只读驻留，naivevector 非拥有 wrap、
变更时 materialize 拷贝出堆；用户词典仍堆上
可写。压力 trim 时 madvise 丢映射页。
缓存失败逐词典回退上游堆加载，字典不丢。
离线 harness（40 万条 trie）：堆/mmap 候选
等价、foreach 等数、缓存命中/过期拒绝、
COW 变更/删除/拷贝/clear 复用全过。

- `src/libime/` — libime 1.1.18 core+pinyin
  （含 kenlm 子模块 lm/util/double-conversion），
  LGPL-2.1-or-later（kenlm 见 LICENSES/kenlm-*）。
- `src/fcitx-utils/` — fcitx5-utils 5.1.20 子集：
  原型实测编通的 21 个 .cpp + 全部头文件，
  LGPL-2.1-or-later。
- `zstd/` — zstd common/compress/decompress/
  dictBuilder 子集，BSD/GPLv2 双选（LICENSES/）。
- Boost 1.83 不入库：构建脚本按固定版本下载、
  sha256 核验，只编 iostreams 三个文件
  （BSL-1.0）。
- `bridge/` — 唯一自写 C++：C 接口壳
  （libime_bridge.h/.cc），配置与原型实测一致
  （NBest=2、ScoreFilter=1.0、fuzzy
  Inner+CommonTypo+AdvancedTypo+Correction、
  Qwerty 纠错 profile、自然码双拼 profile）。
  不自创候选/纠错方法；导出分数是同 consumed
  组内名次（libime 原始分跨车道不可比，壳内
  注释写明），排序本身是上游序。
- `scripts/build-libime.sh` — CI 编
  xcframework（iphoneos+simulator arm64），
  与旧 librime 同方式；`desktop` 模式本地验。

## 数据（manifest 云端包，不内置）

- kind `engine-data`（主词库）：sc.dict +
  extb.dict + supp.dict + sc.lm + version.txt，
  装 `dicts/engine/`。sc/extb/lm 为 libime 官方
  发布（dict-20261226、lm_sc.arpa-20260629
  量化 trie）；supp.dict 为万象
  jichu/zi/duoyin+分类表（CC-BY-4.0）去重补词
  1680722 条、权重 0（原型实测过门，见
  docs/ENGINE-LIBIME-PROTOTYPE.md）。
- kind `engine-pack`（软词库等）：额外 .dict，
  装 `dicts/engine/packs/<id>/`，主集之后加载。
  软词库源为旧增量词集 dual 行（双拼码解码
  拼音），与主集去重后 17887 条、权重 0；
  其余词已在 supp 内，覆盖不丢。
- 学习数据在 `dicts/engine-user/`
  （user.dict + history.bin），包交换永不触碰。
- 旧 rime-* kind 条目留在 manifest 供旧版回滚，
  本版解码时忽略。

## 代价（已告知用户并拍板）

- 纠错只纠邻键（Qwerty correction）：漏键/多键/
  颠倒/混淆基本不纠，上游原样能力。
- LGPL-2.1 静态链接与上架闭源收费冲突，
  授权先放着（用户定），上架前须再定。
- 真机速度/内存未测：桌面每键约 2.6ms、
  RSS 约 105MB（含 mmap 页），扩展内存以
  真机日志为准。
