# 主题包推送设计（2026-12-30）

目标：新主题/新配色不用更新 App，服务器推送即可。

## 通道
- 复用词库 manifest：`https://jtcdm.xyz/shuangpin/manifest.json` 的 `dictionaries` 数组加一条 `kind: "theme-pack"`。词库目录解析会丢弃未知 kind，不会混进词库页。
- 条目字段与词库行一致（id/name/version/url/sha256/bytes/entries/description），另加可选 `previewBody`/`previewCap`（#RRGGBB，主题页卡片预览底色）。
- 主题文件是单个 JSON（几百字节），不打包不压缩。

## 主题 JSON
```json
{
  "id": "typewriter",
  "name": "复古打字机",
  "version": "2026.12.30.1",
  "subtitle": "圆键帽 · 连杆",
  "mechanism": "typewriter",
  "palette": {
    "body": "#E7E8EA", "bodyDark": "#161617",
    "cap": "#1B1C1E", "capDark": "#1B1C1E",
    "glyph": "#E8DFC8", "glyphDark": "#E8DFC8",
    "metal": "#9A9C9E", "rod": "#4A4D50", "wall": "#666666",
    "delete": "#7E1420"
  }
}
```
- `mechanism` 选内置渲染器：`typewriter`（圆键帽+连杆）/ `glass`（默认键帽换色）。主题包只带数据不带代码；新形状/新动效仍需发版加渲染器。
- palette 键：body/cap/glyph/metal/rod/holeRod/wall/delete，夜间变体加 `Dark` 后缀，缺失时夜间沿用白天值，未给的键用内置配色。`holeRod` 是洞内那段杆的亮钢色（深色杆画在黑洞上会糊成粗黑胶囊，2026-12-30 真机截图）。
- `params` 几何参数（数字，0–100，缺失用内置预览值，2026-12-30 按效果图逐项量）：`holeHeight`23/`holeTop`4（顶部槽高/顶距，pt）、`rodWidth`3.2、`hairpinStart`1.46/`hairpinSpacing`0.38（首杆位置/杆距，键距倍数，2026-12-30 按清楚参考图逐像素量：17 根在 W–O 中间带，杆粗约3.6pt）、`topInset`34（顶排上方单杆区）、`bottomInset`44（空格弹簧区；按效果图比例行距约44pt、帽径约36pt，效果图行距约43pt/帽径约35.5pt）、`rowSpacing`8、`capGrow`0/`capShrink`2、`capHeight`36、`lift`12（按下升杆行程）、`shadowOffsetY`4/`shadowRadius`6/`shadowOpacity`32/`shadowOpacityDark`45（键帽投影偏移/模糊半径 pt、不透明度百分比，按下按比例收影，2026-12-30 参数化）、`wallOffset`1.8（键帽侧壁厚度）。洞口/连杆/键帽/行距尺寸位置由此走推送，不再写死；新形状仍需发版。

## 流程
1. App 主题页打开时拉 manifest（绕本地缓存），列出 theme-pack 卡片（一行两个，预览图缩小），卡片下有明确按钮：未装「下载」、有新版「更新到 x」、最新「已是最新」、清单没拉到「检查更新（重试）」（用户 2026-12-30 亲定，不自动下载）。点卡片只切换已装主题，未装的提示先点下载。内置复古打字机卡片必须挂远程条目——2026-12-30 真机推 v4 没变化，根源就是该卡 entry 为 nil、远程行又被过滤。墨绿打字机未经用户批准推送，已于 2026-12-30 从服务器 manifest 撤下，不得再推未经批准的主题。
2. 点下载/更新按钮：下载 JSON → 验 sha256 → 解码校验（id 与条目一致、mechanism 已知、颜色合法）→ 原子写入 App Group `themes/<id>.json`（下载不自动切换，点卡片使用；更新当前主题重新弹出键盘生效）。
3. 键盘弹出时按 kb_theme 读已装文件套配色；文件缺失/损坏回退内置配色，不留无样式键盘。内置打字机带修订号（ThemeStore.builtInTypewriterVersion），已装包比内置旧时键盘忽略旧包、用内置配色（2026-12-30 真机白帽盖黑帽根源），主题页仍显示可更新；新推包版本不低于内置才生效。外观缓存签名含主题文件 size+mtime，同 id 重推也生效。
4. 主题开启时背景图不覆盖主题底色。

## 推送新主题（后置，用户 2026-12-30：先改外观）
1. 写主题 JSON 放服务器 `shuangpin/themes/<id>.json`。
2. manifest 加 theme-pack 条目（sha256/bytes 对 JSON 文件本身）。
3. 用户打开 App 主题页即见新卡片，点下载按钮安装、点卡片使用，全程不更新 App。

## 通用装饰层 decor（2026-12-30，通行方案）
主题包可声明装饰元素，App 内通用解释器（ThemeDecorRenderer）渲染，以后做主题只推文件不发包：
```json
"decor": [
  {"type": "snow", "params": {"density": 0.62, "thickness": 6, "mode": 0}, "colors": ["#FFFFFF"]},
  {"type": "leaves", "params": {"density": 0.55, "size": 11, "mode": 1}, "colors": ["#267342"]},
  {"type": "bulb", "params": {"mode": 1}, "colors": ["#DC3C3C", "#F0B432", "#46A0DC", "#5AC86E", "#E678C8"]},
  {"type": "catHat"},
  {"type": "expandIcon", "style": "christmas-tree"}
]
```
- `snow` 每键积雪：density 为带雪键占比，量/位置按键位种子稳定随机、稀疏不整齐，colors[0] 为雪色（默认白）；`leaves` 松针绿叶同理。`bulb` 每键一颗彩灯（colors 五色轮换、平时暗），按下亮起带光晕。`catHat` 小猫戴圣诞帽（随头部倾斜/下沉）。`expandIcon` 展开图标样式（目前 christmas-tree），点按仍是展开候选。
- `params.mode` 控制日夜显隐：0 只日间、1 只夜间、2 日夜都显；缺失时用元素默认（snow 日间、leaves/bulb 夜间），旧包渲染不变。mode 非 0/1/2 的包安装时拒绝。
- 未知 type、非法颜色、params 越界的包安装时拒绝；旧包无 decor 字段照常兼容。
- 圣诞主题为内置包（ThemeStore.builtInPack，mechanism glass + 上述 decor），主题页直接可选；服务器推更高版本 christmas 包可覆盖内置，旧于内置的包被忽略（同打字机修订号门）。
- mechanism 仍选基础渲染器（typewriter 连杆 / glass 基础键帽），decor 叠加其上；九宫格键同样走每键装饰绘制。
