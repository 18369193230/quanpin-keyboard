> 状态：草案（2026-12-16），待用户拍板项见需求文档 docs/REQUIREMENTS.md。

# 输入法已知缺陷清单

> 与《输入法设计文档-草案.md》互相引用：设计文档只写目标设计与现状机制对照，缺陷在此单列。
> 口径：缺陷按类记、不按案例记（案例只是信号）；修复状态分，真机未验不称已修好。
> 基线：1.0.17 / build 155（2026-12-16 交付）真机日志与截图。

## D1 整词后跟一排单字（展示序纪律不够）

- 证据：uf'me（什么）展开候选什么第一、紧跟神/深/身/甚/什/伸一排单字，甚么/深没等整词排单字后（2026-12-16 截图）；此前 veuiua（这是啥）单字压整词已由 1.0.17 最终展示序补修（只保最佳整词第一）。
- 归属机制：最终展示序保证只保锚点、不保 exact 整词整体；学习加分与 rerank 槽位重排把单字抬进整词之间，pin/merge 车道纪律看不见。
- 修复状态：CoverageDiscipline 升级为稳定两层分区（exact/correction/云整词/英文/pin/锚点为 tier0，单字等部分覆盖为 tier1），一处实现三调用点共用，抽至 Shared 供单测；审计 partialAboveExactFull=0 待随批报告。
- 验收法：离线审计 2/3/4 音节 fit/test × 无学习/强学习 partialAboveExactFull=0、typo 与 parity 不回退；真机打未报告同类整词，展开层整词整体在单字前、单字仍可达。

## D2 英文整串无候选（ios/carplay 被解成中文拼凑）

- 证据：buffer ios 候选全是戳死/戳是类、无 iOS（截图）；carplay 解成擦润啦一（1.0.17 日志 seg）。
- 归属机制：整串 raw 英文准入只认手写 commonEnglish 小集合，en_words.txt 词表 lookup 只用于混排尾巴；词表里有 iOS/WiFi 原大小写却进不了整串车道。carplay 不在现词表内（已核实），不在此归属内。
- 修复状态：EnglishWordList.wholeBufferEnglish 一处判断双拼/全拼共用（词表 mmap 二分原大小写 + 手写集兜底），命中排第二位、空格仍中文首选；禁止往手写集逐词加词。carplay 须更新词表来源补入才出得来，未加词。
- 验收法：英文词表抽样（含大小写词）命中率、中文码碰撞时中文首选不变、parity 不回退；真机打 ios 及未报告的词表内英文词出原词候选（carplay 待词表来源更新后验）。

## D3 删背景图后内存不回落（平台钉 46–52）

- 证据：删图后两份日志 mem 50.3/46.3、peak 52.1、settings 关闭 settled 51.5、frag 66、allocated 92.1/inUse 26.5、reliefs=19 压不下去；加图前打字 mem 33.7。
- 归属机制：删图释放链未走通或 arena 页被活对象钉住——图层/缓存/玻璃树恢复、删后 relief 触发、钉页活对象三处待查清；不是图常驻本身（设计管线常驻约 2.7MB 封顶，见设计文档第 5 节）。
- 修复状态：查清空背景释放链，猫图/落叶关闭路径同类一起审计，修释放机制本身、不调上限。
- 验收法：真机加图→删图→复制日志，mem 回落到删图前档（33–37）、settled 不钉 50+；单测断言删除后引用置空/图层拆除。

## D4 compute p95 未进 18ms 线（beam/span 大头）

- 证据：1.0.17 双拼 compute-sp p95 19.60→19.19、beam p95 16.92→15.87、span p95 13.11→11.11、max 31.76；全拼长句 beam 离线仍百毫秒级。
- 归属机制：beam 枚举与 span 取词的剩余固定成本（每段取词/纠错变体/搭配查询）；尖峰两轮修已压 max，p95 差一截。
- 修复状态：离线回放按类定位枚举/查询大头，统一机制修（剪枝/索引/缓存/批量查询复用），双路径计时对照硬门；全拼长句 beam 同批评估。
- 验收法：离线双拼+全拼两路径计时对照、parity/typo 不回退；真机 compute-sp p95 ≤18、beam/span p95 同步下降。

## D5 frag/arena 平台长期高（allocated 与 inUse 差约 60MB）

- 证据：1.0.17 打字 frag 60.2、allocated 88.1/inUse 28.0；删图后 frag 65.7、allocated 92.1/inUse 26.5；冷启 frag 29.3、blocks 532661 仍高。
- 归属机制：大块临时分配与常驻对象交错钉页、arena 高水位不归还；relief/trim 只缓解，分配类隔离未做（设计文档第 5 节目标项）。
- 修复状态：定位钉页分配类（对照 caches 各池、iosurface 12.7、vc/candBtn），从统一内存管理修所有权/回收时机/池复用；调上限、加 trim 点不算根因修复。
- 验收法：真机长用 frag 不随句长爬、停手回落、allocated/inUse 差收窄；离线给分配量/池大小对照。

## D6 rerank 模型分翻盘（引擎序对、模型压错）

- 证据：xqyige 修一个被翻成秀一个；wlmm/fhks/grle、随便换、卢布鲁同类（引擎分未错）。
- 归属机制：融合分 bl=m×200+e 权重无离线拟合依据，模型 logp 量级压过引擎分差。
- 修复状态：展示序纪律兜底整词层；融合权重进离线拟合为设计目标（设计文档第 3 节），未排期，不逐案例特判。
- 验收法：离线翻盘率指标 + parity/typo 不回退；真机同类词首选。

## D7 历史双拼学习数据未迁移

- 证据：引擎合并后 codeCounts 未迁移、靠双写积累，常用词排序退步首要嫌疑。
- 归属机制：学习键空间从双拼码变解码拼音，旧数据键不对齐。
- 修复状态：需求 8.6；迁移设计口径见设计文档第 4 节。
- 验收法：拍板做则迁移前后常用词 top1 对照 + 旧格式样本单测。

## D8 无单测、CI 无 test 门（质量门缺失）

- 证据：仓内无 Tests 目录（基线版）、CI 只有 build job，编译过就出包；D1/D2/D3 类基础问题靠真机撞出。
- 归属机制：离线评测只测引擎排序，测不到展示层/学习数据/英文准入/图片释放；无 CI 门拦截。
- 修复状态：ShuangpinTests target + CI test job 已在工作区改动中，覆盖基础行为类（展示序、英文准入、解码、长串边界、删图释放、预热门控）；test 红不出包。
- 验收法：CI test job success 才打包交付；基础行为类用例全绿。

## D9 冷启模型加载瞬时叠峰（1.0.18 冷启 mem 51.1）

- 证据：冷启进 settings 复制 mem 51.1/inUse 54.1/allocated 82.2/blocks 548098，model ane-loading[]、stagedelta 无 prewarm（复制时预热未完）、settings after 18.0；1.0.17 冷启 settled 31.2。qp 缓存全 0、vc=1、thermal nominal。
- 归属机制：substrateReady 门控未失效（基底与模型已串行），峰在模型三档（score/prefix/step）同一 work item 内加载、autorelease pool 只在 item 结束排空，特化瞬时叠加；基底常驻（wordFreq/overlay mmap、学习表）为底座。
- 修复状态：MLModel 加载统一 loadModel 一处，逐函数 autoreleasepool 排空+relief（tier/step/legacy 全走）；stagedelta 补 substrate/wordfreqRebuild 归属。留本地待审推打包，真机未验。
- 验收法：冷启进 settings 立即复制与等 10 秒复制对照 mem/blocks，stagedelta substrate/prewarm 分开看；打字 compute 不回退。
