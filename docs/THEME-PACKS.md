# 主题包推送设计（2026-12-30）

目标：新主题/新配色不用更新 App，服务器推送即可。

## 通道
- 复用词库 manifest：`https://jtcdm.xyz/shuangpin/manifest.json` 的 `dictionaries` 数组加一条 `kind: "theme-pack"`。词库目录解析会丢弃未知 kind，不会混进词库页。
- 条目字段与词库行一致（id/name/version/url/sha256/bytes/entries/description），另加可选 `previewBody`/`previewCap`（#RRGGBB，主题页卡片预览底色）。
- 主题文件是单个 JSON（几百字节），不打包不压缩。

## 主题 JSON
```json
{
  "id": "typewriter-green",
  "name": "墨绿打字机",
  "version": "2026.12.30.1",
  "subtitle": "圆键帽 · 连杆",
  "mechanism": "typewriter",
  "palette": {
    "body": "#DCE8DC", "bodyDark": "#10160F",
    "cap": "#F7FAF5", "capDark": "#0E120E",
    "glyph": "#1A241A", "glyphDark": "#F2F5F0",
    "metal": "#7A8A7A", "rod": "#5A6A5A",
    "delete": "#B8291F"
  }
}
```
- `mechanism` 选内置渲染器：`typewriter`（圆键帽+连杆）/ `glass`（默认键帽换色）。主题包只带数据不带代码；新形状/新动效仍需发版加渲染器。
- palette 键：body/cap/glyph/metal/rod/holeRod/delete，夜间变体加 `Dark` 后缀，缺失时夜间沿用白天值，未给的键用内置配色。`holeRod` 是洞内那段杆的亮钢色（深色杆画在黑洞上会糊成粗黑胶囊，2026-12-30 真机截图）。
- `params` 几何参数（数字，0–100，缺失用内置预览值，2026-12-30 按效果图逐项量）：`holeWidth`7/`holeHeight`28/`holeTop`8（洞口宽/高/顶距，pt）、`rodWidth`1.9、`hairpinStart`1.48/`hairpinSpacing`0.40（首杆位置/杆距，键距倍数）、`topInset`46（顶排上方发卡杆区）、`bottomInset`14（空格钩脚区）、`rowSpacing`8、`capGrow`0、`capHeight`37（2026.12.30.4 推送修真机键帽重叠挤压：原 rowSpacing2/capGrow3/capHeight40 帽径约 41pt、间隙约 2pt，用户截图判挤；改后帽径约 38pt、行距拉开、间隙约 5–6pt。capGrow 不得为负，参数校验 0–100，负值整包无效）、`pinWidth`16/`pinDrop`5（间隙链接销）、`lift`6/`liftWidth`2.6（按下升杆）。洞口/连杆/键帽/行距尺寸位置由此走推送，不再写死；新形状仍需发版。

## 流程
1. App 主题页打开时拉 manifest（绕本地缓存），列出 theme-pack 卡片（一行两个，预览图缩小）；当前主题有新版包自动下载安装，不用点。内置复古打字机卡片必须挂远程条目——2026-12-30 真机推 v4 没变化，根源就是该卡 entry 为 nil、远程行又被过滤，点选从不下载。
2. 点选未装/有新版的主题：下载 JSON → 验 sha256 → 解码校验（id 与条目一致、mechanism 已知、颜色合法）→ 原子写入 App Group `themes/<id>.json` → 写 Settings.keyboardTheme。
3. 键盘弹出时按 kb_theme 读已装文件套配色；文件缺失/损坏回退内置配色，不留无样式键盘。外观缓存签名含主题文件 size+mtime，同 id 重推也生效。
4. 主题开启时背景图不覆盖主题底色。

## 推送新主题（后置，用户 2026-12-30：先改外观）
1. 写主题 JSON 放服务器 `shuangpin/themes/<id>.json`。
2. manifest 加 theme-pack 条目（sha256/bytes 对 JSON 文件本身）。
3. 用户打开 App 主题页即见新卡片，点选下载生效，全程不更新 App。
