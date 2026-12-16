## 文档索引

新对话/新接手先读以下四份文档；与 README 其余内容冲突时，以 docs/ 为准（README 其余部分可能过时，待更新）。

- [项目需求](docs/REQUIREMENTS.md)
- [设计文档](docs/DESIGN.md)
- [开发文档](docs/DEVELOPMENT.md)
- [已知缺陷清单](docs/KNOWN-ISSUES.md)

# 自然双拼输入法（自用）

只支持自然码双拼的 iOS 输入法，做法接近微信输入法，不要语音、不要全拼。

功能：
- 自然码双拼连打选词，空格上屏，选词学习调频
- 零声母两种打法都支持（爱 = ai / al，安 = an / aj，欧 = ou / ob 等）
- 键位上滑输入数字和符号，长按逗号出标点栏
- 删除键：长按连删加速，左滑逐字删，不松手右滑恢复删除的字
- 剪贴板历史，点条目上屏（需要开启完全访问）
- 表情面板
- 数字键盘输入算式，候选栏直接出算式和结果（如 1+1 → 1+1=2 / 2）
- 双/英切换
- 大模型联想（可选）：App 里填 OpenAI 兼容接口地址、Key、模型名，上屏后候选栏出模型预测的下个词；配置经 App Group 共享给键盘
- 震动反馈强度可调（键盘工具栏齿轮里），无键盘音效
- 在整个键盘上滑动移动光标（删除键除外），无光标提示；删除键滑动无黑条提示
- 拼音在输入框里以全拼展示（marked text），相邻键按错有纠错候选
- 数字九宫格；符号页按参考图做多分类（最近/中/英/括号/货币/数学/序号/拼音/日文/希腊/拉丁/注音/图形），123 后点「符」进入

安装包不带词库。词库放在云端（https://jtcdm.xyz/shuangpin/manifest.json
目录 + SQLite 文件），键盘设置（齿轮）里一键导入，可维护多个词库、
服务端更新后重新导入即可，不用更新 App。词库来自雾凇拼音 rime-ice
（GPL-3.0），由 tools/build_dict.py --cloud 转成自然码双拼编码。
中英混输用的英文词表 Keyboard/en_words.txt 同样来自 rime-ice 的
en_dicts/en.dict.yaml（GPL-3.0），由 tools/build_en_words.py 清洗生成。

工程由 XcodeGen 生成（project.yml），GitHub Actions 手动触发打包未签名 IPA，
BariStore 侧载安装。LiveContainer 不行，键盘扩展必须被系统注册。
