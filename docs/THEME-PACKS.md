# 主题包推送设计（通用渲染层，2027-01-02 定版）

目标：**所有主题都能通过主题包推送添加，不为新主题改代码发包**（用户 2027-01-02 亲定：「主题应该是通用渲染层」「不止是打字机这一套，是以后所有主题都能通过推送添加」）。

App 里只有一个通用解释器（`Keyboard/ThemeScene.swift`）+ 共享 Metal 渲染器（`Keyboard/MetalScene.swift`）。主题包是一份场景描述：键帽样式（`cap`）+ 材质表 + 元素生成器 + 按键动作。App 只认识元素种类，不认识主题名：打字机连杆、圣诞雪堆彩灯都只是各自包里的一组元素组合。新主题 = 新组合，写 JSON 推服务器即可。只有发明全新元素种类时才发一版包把新生成器装进解释器，之后同类主题全走推送。

## 通道

- 复用词库 manifest：`https://jtcdm.xyz/shuangpin/manifest.json` 的 `dictionaries` 数组加一条 `kind: "theme-pack"`。词库目录解析会丢弃未知 kind，不会混进词库页。
- 条目字段与词库行一致（id/name/version/url/sha256/bytes/entries/description），另加可选 `previewBody`/`previewCap`（#RRGGBB，主题页卡片预览底色）。
- 主题文件是单个 JSON，不打包不压缩。服务器路径 `shuangpin/themes/<id>.json`（京东云 `/opt/shuangpin-dict/themes/`，文件权限须 644）。
- App 主题页点「下载/更新」才安装（显式按钮，不自动下载；下拉可刷新清单）。下载验 sha256 → 解码校验 → 原子写入 App Group `themes/<id>.json`。点卡片切换，重新弹出键盘生效。未经用户批准的主题不得推送。
- 内置包作地板：已装包版本低于内置时键盘忽略旧包用内置（主题页仍显示可更新）；更高版本推送包覆盖内置。

## 包格式（format 2）

```json
{
  "id": "selectric", "name": "球型打字机",
  "version": "2027.01.02.0",
  "subtitle": "IBM Selectric 球头 · 方键帽",
  "mechanism": "scene", "format": 2,
  "palette": { "body": "#E8E2D4", "bodyDark": "#23211C",
               "cap": "#F4EFE2", "glyph": "#22201A" },
  "params":  { "topInset": 64, "rowSpacing": 8 },
  "cap":     { "shape": "square",
               "params": { "capCorner": 6, "serif": 1 } },
  "scene": {
    "layer": "under", "probe": "selectric3d",
    "params": { "falling": 0, "ambientDay": 0.5 },
    "materials": [ { "name": "ball", "color": "ball",
                     "fallback": "#1C1C1E",
                     "spec": 0.7, "exponent": 60 } ],
    "elements": [
      { "type": "typeball", "material": "ball",
        "glyphs": ["1","2","Q","W"],
        "params": { "radius": 26, "cols": 11 } }
    ]
  },
  "decor": [ ],
  "sound": { "type": "typeball", "volume": 0.6 }
}
```

完整球头草案见 `docs/examples/selectric.json`（单测 `testSelectricDraft_expressible` 保证格式可表达）。

### 兼容规则（旧包/旧 App）

- `mechanism` 保留给旧版 App：已有主题的新包仍写旧值（`typewriter`/`glass`），旧版忽略未知 `format/cap/scene` 字段，照旧读 palette/params/decor 渲染，不崩不半渲染。**全新主题写 `mechanism: "scene"`**，旧版安装校验直接拒绝（安全忽略），1.0.164 起可读。
- 旧包（无 `scene`）在新版上自动合成等价场景：`mechanism: typewriter` → bandStrips+keyLinks+spaceGroups（under 层）；decor 含 snow/bulb → snowPiles+frostShards+bulbGlow+flurry（overDayUnderNight 层，decor 参数原样进元素）。视觉与旧版一致。
- 未知元素种类/层/键帽形状、颜色非法、参数越界（-1000..1000）、元素 >32、材质 >32 的包安装时拒绝，坏包不替换好包。

### palette / params

- palette：`#RRGGBB` 或 `#RRGGBBAA`，夜间变体加 `Dark` 后缀，缺失时夜间沿用白天值。常用键 body/cap/capPressed/glyph/metal/metalLight/rod/rivet/rodHighlight/rodEdge/ringShade/ringEdge/wall/delete/deletePressed/slot/slotRim，场景材质可引用任意键。
- params：全局几何/光照数值，缺失用内置默认值，`<name>Dark` 为夜间变体。元素 params 优先于包 params。栈布局：topInset/topInsetMin/bottomInset/bottomInsetMax/rowSpacing（under 层场景才生效）。

### cap 键帽样式

| shape | 形态 |
|---|---|
| `round` | 圆/胶囊键帽 + 金属圈 + 凹面渐变（打字机） |
| `square` | 方键帽 + 金属圈，`capCorner` 圆角（Selectric） |
| `glass` | 系统液态玻璃，palette 换色（圣诞/默认） |

cap params：capCorner、capInsetX/Y（square）、serif（衬线字形）、deleteCapsule、rowStagger（每行键帽视觉横移 pt、累进、钳 ±12，只移键帽与字、触控不动）、capGlow/capGlowPressed/capGlowRadius（键帽光晕不透明度/按下不透明度/半径，颜色 palette `capGlow`/`capGlowDark`，0=关）；几何共用包 params 的 capGrow/capShrink/capHeight/capHeightExtra/capsuleWidthRatio/capsuleInsetX/ringInset/faceInset/faceGrad*/wallOffset/shadow*/pressScale/pressDrop/pressDuration/release*。触控几何永不随主题变。

### sound 按键音

`sound: {type, volume}`：type 选 App 内合成样本（`typeball` 球撞纸咔哒、`typewriter` 机械敲击、`bell` 轻铃铛；机械轴等新类型 App 加一次、以后换声走推送），volume 0–1（0/缺省字段=关，缺省 volume=0.5）。未知 type 合法但静音。声音与主题已解耦（2027-01-02）：用户在设置里选固定声音（球头咔哒/打字机敲击/圣诞铃铛/关闭）时包声明不生效，选「跟随主题」（默认）才用包的 sound。播放走 ambient 会话：跟随静音开关、与其它音频混音、不抢会话；样本运行时一次合成、播放器池复用，每键零分配。

### scene 场景

- `layer`：`under` 键帽之下 / `over` 键帽之上 / `overDayUnderNight` 白天在上、夜间沉到玻璃之下透光。
- `probe`：内存探针计数名前缀（日志连续性，如 typewriter3d/christmas3d）。
- scene params：ambientDay/Night、keyDay/Night（光照，包 params 同名可覆盖）、fpsDay/fpsNight、ceiling（实例上限，默认 1280，圣诞 768；超限整帧不画，生成器按预算分配飘落/粒子）、falling（0 = 本主题禁用落叶飘落效果）、suppress2D（1 = 场景覆盖的键抑制 2D 雪/泛光防双画）。
- 内存规则不变：懒建、静止停渲染、切主题/内存压力拆除 + 60 秒抑制、avail ≤56MB 或 Metal 失败回退 2D（under 层走场景节点树的静态 2D 投影，over 层走 2D decor）。

### materials 材质表

每项：`name`（元素按名引用）、`color`（palette 键，夜间读 Dark 变体）、`fallback`/`fallbackDark`（palette 缺键时的字面色）、`spec`/`specNight`、`exponent`/`exponentNight`（Blinn 高光）、`metal`/`metalNight`（0..1 金属度，缎面环境反射，缺失=0）、`grain`/`grainNight`（0..1 表面颗粒/斑驳）、`relief`/`reliefNight`（0..2 字符浮雕斜面）、`grooves`（经线槽数）。包 params 的 `<name>Spec`/`<name>SpecNight`/`<name>Exp`/`<name>ExpNight` 可覆盖表值（旧推送旋钮保留）。

### elements 元素生成器

通用字段：`type`、`mode`（0 只白天 / 1 只夜间 / 2 昼夜，缺失用元素默认）、`params`、`colors`、`style`、`material`、`glyphs`、`children`。

复合生成器（布局 + 按键动作由解释器按参数生成）：

| type | 做什么 | 关键 params |
|---|---|---|
| `bandStrips` | 顶排带内 N 根竖直扁条 + 胶囊槽孔 + 公共横轴 + 铰链 + 物理投影影条；按下最近一根绕轴压入槽 | count、stripTopY/slotTopY/bandOffset/hingeDrop、slotHalfWidth/rimHalfWidth/slotExtraHeight/slotEndRatio、stripWidth/stripThickness/headScale*/bandHi*/bandEdge*、ear*/pin*/rivetCap*/shaft*/collar* |
| `keyLinks` | 每键键杆 + 中间连杆（直下-铰链-横连）连最近扁条，边缘/底排/Z·M 角色按几何判定 | stem*/link*、edgeAttachPivotInset |
| `spaceGroups` | 空格下双铰链组，按下下沉摆动并驱动中间顶杆 | space*（spacePlateW/H 为有效 pt，其余 group-local） |
| `snowPiles` | 每键种子积雪（侧体+冠+接触影+融滴），呼吸摊塌，按下塌陷+碎溅、松手重积 | density/thickness、side*/crown*/contact*/drip*、settle*/recoveryTime/squash、burstParticles/burstAlpha |
| `frostShards` | 种子概率冻裂碎片层，按下崩开翻滚重力淡出、松手拼合 | density（只读元素）、shards/shardAlpha/尺寸/速度/gravity/fadeTime/regrowTime |
| `bulbGlow` | 每键彩灯光晕+整键点光源泛光（种子色相、暗玻璃静止），邻键朝源侧受光溢洒 | bulbInset/halo*/glow*/spill*/washMix、glowDuration |
| `flurry` | 按下键内飘雪（白天；无雪键全量、有雪键轻量） | flurryBareCount/flurrySnowCount |
| `falling` | 飘落效果（App 开关控制、样式由用户设置；scene params falling=0 的主题禁用） | — |
| `typeball` | 球头：球体+真实字符纹理（glyphs 图集）+横杆，字符经纬均分贴满球面，按键球绕 Y/X 转到对应字符朝向球背面（纸面）并撞击，松开停在该字符 | radius/x/y/dz、cols、glyphRadius/glyphLift/glyphMirror（反字）、tiltRange（字符纬度总跨度，经度按 cols 均分整圈）、squash（截球压扁）、cap/capYFrac/capRadiusFrac/capHeightFrac（顶部黑盖，材质 ballCap）、teeth（底部锯齿数）、strikeBack/strikeDrop、pressDuration/releaseDuration、rail*、travel（字车走纸开关）/travelLeft/travelRight/travelStep/travelDuration/carriageReturnDuration、paperY/paperH/paperZ/paperWFrac/paperD（底部白纸条，材质 paper）、paperScrollH（纸面向上延伸高度，卷轴保留区）、inkRadius/inkLowercase（印字在球正下方，inkLowercase=1 时印小写、球面保持原样，材质 ink，图集反字自动翻正）、paperFeedRise/paperFeedDuration/paperLines/paperCurl（满行上卷：旧行上移保留渐隐、顶行卷曲压扁，超过 paperLines 才消失，球回最左）、stem*/base*（随字车走的支柱底座，材质 mount）；空格前进不印、删除退格擦字、换行扯纸回车；字符在 `glyphs` |

原始组合（新主题自由拼装）：

| type | 做什么 | 关键 params |
|---|---|---|
| `primitive` | 单个图元（style: box/disc/sphere/cylinder），material 按名引用 | repeat（0 全场一次 x/y 为场景比例；1 每键 x/y 为键内比例；2 带内 count 个、y 为 pt）、dx/dy/dz、w/h/d 或 wFrac/hFrac（键宽高比例）、rotX/rotZ、alpha、shade（0 lit/1 unlit/2 glow/3 pointGlow/4 discAA/5 wetSnow）、probability/seedSalt/jitterX/jitterY/scaleJitter（种子稳定随机）、pressSink/pressBack/pressTiltX/pressTiltZ/pressScale/pressFade/pressAny/pressDuration/releaseDuration（按键动作） |
| `group` | 锚点 + children 图元组，repeat/probability/press 骑在组上 | 同 primitive，children 的 dx/dy/dz 相对锚点 |

### decor 2D 装饰（保留）

键面 2D 元素继续走 decor 声明：snow/leaves/bulb/catHat/expandIcon/frost/motif（参数见圣诞包）。3D 场景激活时覆盖键的 2D 雪/泛光被抑制，灯体/随机元素仍 2D 在玻璃之上；数字/符号面板保留 2D。

## 现行两主题的声明

- 打字机（2027.01.02.1）：cap round（serif+deleteCapsule），scene under，材质 9 项（strip/link/plate/rivet/highlight/edge/slot/slotRim/shadow），元素 bandStrips+keyLinks+spaceGroups，falling=0。几何数值全在包 params（孔宽 12、顶杆高 4 等推送值保留）。
- 圣诞（2027.01.02.1）：cap glass，scene overDayUnderNight（ceiling 768、suppress2D、fps 30/60），材质 7 项（snow/particle/melt/snowShade/flake/frost/flakeShade），元素 snowPiles+frostShards+bulbGlow+flurry（参数与 decor 同步），decor 照旧供 2D。
- 内置包与服务器包同构（内置为地板，服务器更高版本覆盖）。

## 推送新主题流程

1. 写主题 JSON（参考 `docs/examples/selectric.json`），放服务器 `shuangpin/themes/<id>.json`，chmod 644。
2. manifest 加 theme-pack 条目（sha256/bytes 对 JSON 文件本身，previewBody/previewCap 给卡片预览色）。
3. 用户主题页下拉刷新 → 点下载 → 点卡片使用。全程不更新 App。
4. 改样式：改 JSON 升 version，更新 manifest sha256/bytes，用户点更新。纯样式不发包。
