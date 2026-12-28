# Upstream lock: librime (upstream original)

本文记录导入来源、裁剪范围与依赖清单；与上游的全部剩余
差异（平台裁剪+候选查询薄壳）逐条见 `PATCHES.md`。
2026-12-27 用户拍板用开源原样：fork 纠错/定价已删，
14 个文件恢复上游原样，对比数字见 PATCHES.md。

## 锁定版本

| 组件 | 版本 | 来源 | 许可证（已核原文） |
|---|---|---|---|
| librime | 1.17.0（2026-06-05） | rime/librime tag `1.17.0`，2026-12-26 原型工件导入；2026-12-27 对 `~/.cache/rime-upcmp/librime-1.17.0` 上游原码逐文件核对恢复原样 | BSD-3-Clause（`LICENSE`） |
| librime-octagram | 与 1.17.0 同期原型工件内 `plugins/octagram`（上游 tag 未在原型工件中记录，导入时无据可查，不臆造；需要时以文件内容对上游比对） | rime/librime-octagram | BSD-3-Clause（`plugins/octagram/LICENSE`） |
| darts-clone | 随 librime `include/darts.h` | 上游 vendored | BSD（`include/COPYING.darts-clone`） |
| utf8-cpp | 随 librime `include/utf8*` | 上游 vendored | Boost Software License 1.0（头文件内） |

锁定纪律（ENGINE-DESIGN §1.1）：不整版升级；上游安全/崩溃修复按需
cherry-pick 并在此登记；升级只在实测证明某上游修复解决过不了的门、
且同集对照不回退时走完整验收。

注：librime tag `1.17.0` 对应 commit SHA 原型工件未记录，本次导入
以 tag + 定版工件文件内容为准；后续 cherry-pick 时先临时拉上游
比对再登记 SHA，不常驻 submodule。

## 裁剪范围

导入（2.0MB，266 文件）：`CMakeLists.txt`、`LICENSE`、`rime.pc.in`、
`src/`、`include/`、`cmake/`、`plugins/`（仅 octagram +
plugins 构建胶水）、`patches/`（定版补丁存档）、`scripts/`（构建）。

未导入：`data/`（preset 词库，词库走 manifest 通道）、`test/`、
`tools/`、`sample/`、`doc/`、`share/`、`deps/`（上游 submodule
占位，依赖改由构建脚本钉版下载）、各平台 README/脚本。
静态构建（BUILD_SHARED_LIBS=OFF）本就不编 tools/test/sample；
octagram 的 tools 以 BUILD_TOOLS=OFF 关掉。

## 依赖（构建脚本钉版下载，sha256 校验，静态链入）

版本与 2026-12-26 原型定版桌面构建一致（prefix 实测），
不另选新版。下载与构建见 `scripts/build-librime.sh`。

| 依赖 | 版本 | 用途 | 许可证 |
|---|---|---|---|
| Boost | 1.83.0 | 头文件（algorithm/dll/interprocess/signals2/uuid 等）+ regex 编译件（唯一编译组件，脚本直编 `libs/regex/src/*.cpp`，不走 b2） | BSL-1.0 |
| yaml-cpp | 0.8.0 | schema/配置 YAML | MIT |
| LevelDB | 1.23 | 用户词典 userdb | BSD-3-Clause |
| marisa-trie | 0.3.1 | table/prism 索引 | BSD-2-Clause（选此许可，COPYING.md 双许可） |

明确不带：

- **glog/gflags**：`ENABLE_LOGGING=OFF`，走上游 `no_logging.h`，
  LOG 宏为空操作。引擎日志归现有 PerfLog（ENGINE-DESIGN §3.1），
  不在键盘扩展里写 glog 文件。
- **OpenCC**：`ENABLE_OPENCC=OFF`（ios-trim 补丁，见 PATCHES.md），
  simplifier 简繁转换滤镜不编、组件不注册；词库本身简体，
  schema 不得引用 `simplifier`。桌面默认仍为 ON 以保上游行为。
- librime-lua / predict / legacy / charcode：不带（ENGINE-DESIGN §1.1）。

## 构建产物

- CI：`scripts/build-librime.sh ios` → `build/librime.xcframework`
  （iphoneos arm64 + iphonesimulator arm64，各为 librime+octagram+
  四依赖合并的单一静态归档 + `rime_api.h` 等四个头文件）。
  `build/` 不进仓（本目录 `.gitignore`），CI 按 ThirdParty 内容
  哈希缓存。
- 桌面：`scripts/build-librime.sh desktop` → `build/desktop/librime.a`，
  离线评测/脚本验证用，与 iOS 同源同补丁同依赖版本。
- App 与键盘扩展各链一份静态归档（project.yml），不用动态
  framework。当前无 Swift 引用，靠 `-force_load` 保证真链入并在
  CI 暴露未定义符号；桥接层引用 rime_api 后可评估摘除。
