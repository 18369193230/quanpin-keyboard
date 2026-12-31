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
- palette 键：body/cap/glyph/metal/rod/holeRod/wall/delete，夜间变体加 `Dark` 后缀，缺失时夜间沿用白天值，未给的键用内置配色。`holeRod` 是空格铰链铆钉/连杆的亮钢色。打字机机身白天浅灰、夜间深炭灰（2026-12-31 用户真机判「夜间模式不能是白底」，推翻此前浅机身口径），读包的 `body`/`bodyDark`，包缺 `bodyDark` 时夜间回退内置深炭灰、绝不沿用浅色 `body`；夜间黑帽+铬圈、候选条深底浅字，删除键白天亮红、夜间深红。连杆金属为拉丝钢：中灰基色+左缘亮高光带+右缘深边（3D 几何带/2D 描边同式），夜间光照对比更强、高光更锐；槽孔近黑带钢圈边，昼夜都与机身拉开层次。
- `params` 几何参数（数字，0–100，缺失用内置预览值）：`rodWidth`/`hairpinStart`/`hairpinSpacing` 已废弃不读（2026-12-31 定版：扁条宽约 5pt 写死、W–O 带 17 根竖直扁条，旧包带了忽略）、`topInset`34（顶排上方槽孔/杆头区）、`bottomInset`44（空格铰链区；按效果图比例行距约44pt、帽径约36pt）、`rowSpacing`8、`capGrow`0/`capShrink`2、`capHeight`36、`shadowOffsetY`4/`shadowRadius`6/`shadowOpacity`32/`shadowOpacityDark`45（键帽投影偏移/模糊半径 pt、不透明度百分比，按下按比例收影）、`wallOffset`1.8（键帽侧壁厚度）。新形状仍需发版。

## 打字机连杆引擎（2026-12-31，用户亲定加引擎）

- `mechanism: typewriter` 的连杆是真 3D：自写 Metal 场景（`Keyboard/TypewriterMetal.swift`，实例化单位几何+Blinn 光照）在键帽下层，结构按 2026-12-31 用户逐条纠正定版（参考视频外观+真实打字机传力）：W–O 带 17 根独立金属扁条（宽约 5pt、厚约 2pt，非圆杆）竖直平行零交叉，杆身两道 subtle S 弯折（形状非分段铰链），杆头圆头贴在机身平面竖槽孔前（深色竖椭圆凹槽带钢圈边、槽顶只比杆头高一点、整体收低不立钩状轮廓；无发卡回环、无孔沿圆环、无关节球）；扁条脚套在空格排后同一根公共横轴上，杆脚不露到空格排以下。每键键帽杆下垂约一行，经中间连杆（两头隐藏转轴，行间缝隙可见）顶推最近扁条；按下键帽杆下压、连杆随动摆转、扁条整根绕底部横轴转动，杆头沿弧线往机身方向按压进槽内并略下沉（2026-12-31 用户改向，推翻此前抬出），按下 0.17s 柔和曲线带轻微过冲、松手 0.42s 弹簧弹回；多指同杆引用计数。空格下两组小铰链（安装板+两铆钉+中间连杆节+两侧扁条钩脚），按下同步下压摆动。活动杆永不画到键帽前面（场景整层在键帽下）。键帽、字形、触控几何不变。
- 内存：SceneKit 原型真机探针实测增量 +27–32MB（2026-12-31 日志：37.3→69.7MB、37.5→64.5MB，mallocInUse 只涨约 2MB，涨的是框架/GPU/IOSurface），超 >20MB 门，已整套换自写轻量 Metal；1.0.140 真机探针增量仍 +22.8MB（37.0→59.8，iosurface 12.4MB、ca 6.7MB，拆除回 37.1 无泄漏），1.0.141 再砍表面类：contentsScale 2→1.5 且 drawableSize 显式钉死（每张表面 -44%）、去掉 depth 纹理改实例 z 画家排序、单实例缓冲+单帧在飞、双 drawable、无 MSAA、无 shadow map，目标增量 <10MB 待真机探针复测。圣诞共用同一渲染器同受益。场景仅打字机主题激活时懒建，静止停渲染（动画期间才 CADisplayLink），PerfLog 探针 `typewriter3dBuildStart` / `typewriter3dFirstFrame` / `typewriter3dTeardown` 同名同口径复测。切走主题、内存警告/压力（`trimMemory(full:true)`）完整拆除并抑制重建 60 秒；隐藏拆树场景随之销毁；avail≤56MB、冷却期或 Metal/shader 初始化失败回退 2D 静态绘制（同一槽孔+扁条+键帽杆/连杆+空格铰链组），参数口径与 3D 一致。
- 主题包仍只带数据：palette/params 照常驱动 3D 材质颜色与几何参数，包格式不变。
- 渲染器已抽共享件 `Keyboard/MetalScene.swift`（实例化单位几何+Blinn 管线+静止停渲染+拆除），打字机与圣诞共用，不平行再写一套。

## 圣诞真 3D（2026-12-31，用户拍板）

- decor 含 `snow`/`bulb` 的主题（圣诞内置包或同元素推送包）在全键盘+九宫格字母面板上由真 3D 接管雪/灯：覆盖层在键帽之上（不吃触摸），白天雪堆真堆键帽顶沿内侧（每键 2–3 垛三层球体堆叠成圆润雪包、严格收在单键宽度内不跨键连带、高约 5–9pt、淡灰蓝薄影底+淡接触影，种子稳定、density/thickness 仍由包参数驱动）、按下 30 颗粒雪碎溅开+雪垛明显塌到约三成、松手约 1.4 秒平滑重新积起；夜间每键彩灯约 6.8pt 真发光体+小常驻光晕，按下整键降饱和泛光、整键盘光波按距离逐环扩散衰减（中间档，2026-12-31 真机判定首版不可见、翻倍版成云带/彩虹灯箱后收档；静止键面恢复暗色）。`leaves`/冻裂/`catHat`/`expandIcon`/四键糖果图案继续 2D decor；3D 激活时覆盖到的键抑制 2D 雪/灯防双画，数字/符号面板保留 2D。探针 `christmas3dBuildStart`/`christmas3dFirstFrame`/`christmas3dTeardown`，目标增量 <8MB；切主题/内存压力拆除+60 秒冷却，avail≤56MB 或 Metal 失败回退 2D decor 全量。
- 飘落的雪同走真 3D（2026-12-31 用户要求）：圣诞主题+落叶开关开时，约 118 片雪花分远/中/近三层深度（远 3–6pt 实、近 10–16pt 半透明，速度/摆幅按层区分），每片绕水平轴翻转（亮度随翻转明暗）、正弦横飘、纯时间函数循环复用，白天白+蓝灰阴影面、夜间暖白微亮；渲染器持续跑但降到 30fps，展开层遮挡/切出字母面板暂停。3D 真挂上时 2D 飘落层隐藏防双份；3D 不可用/回退/数字面板时 2D 层以雪花样式接管飘雪，不许没雪；落叶开关关则 3D/2D 飘雪全停，打字机主题仍禁飘雪，其他主题落叶行为不变。实例数硬预算：静态 decor+雪花+溅开粒子池 ≤768，静态极端时雪花自适应减少。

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
  {"type": "bulb", "params": {"mode": 1}},
  {"type": "catHat"},
  {"type": "expandIcon", "style": "christmas-tree"}
]
```
- `snow` 每键积雪：density 为带雪键占比，量/位置按键位种子稳定随机、稀疏不整齐，colors[0] 为雪色（默认白）；`leaves` 松针绿叶同理。`bulb` 每键一颗彩灯（按键位种子在全色相范围内稳定随机取色、高饱和明亮，平时暗；旧包即使带 colors 也不再按色板轮换），按下亮起带光晕。`catHat` 小猫戴圣诞帽（随头部倾斜/下沉）。`expandIcon` 展开图标样式（目前 christmas-tree），点按仍是展开候选。
- `params.mode` 控制日夜显隐：0 只日间、1 只夜间、2 日夜都显；缺失时用元素默认（snow 日间、leaves/bulb 夜间），旧包渲染不变。mode 非 0/1/2 的包安装时拒绝。
- 未知 type、非法颜色、params 越界的包安装时拒绝；旧包无 decor 字段照常兼容。
- 圣诞主题为内置包（ThemeStore.builtInPack，mechanism glass + 上述 decor），主题页直接可选；服务器推更高版本 christmas 包可覆盖内置，旧于内置的包被忽略（同打字机修订号门）。
- mechanism 仍选基础渲染器（typewriter 连杆 / glass 基础键帽），decor 叠加其上；九宫格键同样走每键装饰绘制。
