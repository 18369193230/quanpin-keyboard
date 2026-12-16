# 回归清单（改候选/排序/布局前必查）

## 双拼回归门（2026-12-15 用户亲定，全拼开发起每批适用）
- 用户主力是双拼。全拼与双拼同 App 共享词库/VC/展开/内存/联想/rerank：动共享路径（统一词库与 score、候选合并/多样性/准入、展开懒物化、内存预算与 sweep、联想准入、typo 门控、面板/玻璃树、背景图）必须同批跑双拼回归，数字进汇报，不许只报全拼数字。
- 双拼离线评测必跑：`python3 tools/eval_rank.py --db <统一词库.db> --samples tools/eval/samples.jsonl`，汇报 top1/top5 与具名案例（nihk/ne/dmha/jibuvu/diyipirf）；基线（2026-12-15 统一词库）top1 175/238、top5 219/238。无 db 跑不了时明说缺什么，不许跳过不提。
- 模式门控必验：双拼会话日志 qpQuery/qpEdge/qpCand/qpChar/qpLearn 必须全 0（appear 时 releaseIfResident 清缓存+卸载学习表；词库是 Shared/DictionaryDB 单连接，双模式共用，不关；qpPair 是 GramModel 共享 pair memo，可有数据）；全拼会话双拼独有车道缓存 seg/corr/cand/fuzzy/fuzzyV/shortPrefix/bestSent 必须全 0（appear 时 releaseShuangpinOnlyCaches），共享基底 pair/assoc 可有数据（联想/bigram/frequency 共享），但双拼候选车道不得被全拼 buffer 触发。compute 分模式看 compute-sp/compute-qp，阶段样本量须与 compute 同量级（sp 阶段 + qp- 阶段 + candHit/Miss 计数对账），样本量对不上先补埋点不谈优化。
- 共享路径改动先报备影响面：改了哪个共享文件/机制、双拼哪条路径受影响、验证法（离线评测/真机看哪几行日志），再动手；只改全拼语义独有部分（QuanpinEngine 车道/切分）也要说明为什么不影响双拼。
- 真机双拼验收线：compute-sp<=8 p95、compute-sp<=16 p95、key p95、strip p95/max、mem/peak/frag/allocated vs inUse、live vc/keys/candBtn、iosurface、reliefs 计数，逐项对日志给归属（日志看全，不挑数字）。

## 候选排序
- ne 首选「呢」，纠错「和」不得压精确候选
- dmha 首选「点哈」，纠错「电话」排精确整句之后
- nihk 首选「你好」
- yuglhkys（想打 yyglhkys 应该好用，首音节第二字母邻键错）：「应该好用」必须进前 3（微信同输入排第 2），exact/干净首选「与该好用」不被挤掉；纠错句不得因没进合并车道、保底无可弃位而从候选列表消失——最佳纠错句必须尾随合并车道进展开层/rerank 头部，gram 强证据（≥0.4 且领先干净整句 ≥0.3）时晋升第 2 位；gltb 污染不回升、ne/dmha 不变
- a 只出单字（啊/按/爱…），不出「爱液」
- yi 展开层词频页必须能翻到全部 135 个单字（含第 38 位「乙」）：候选条与展开层共用同一候选顺序，候选条只取头部 20、rerank 只读头部 16；每键走头部生成（exact keep 32、partial keep 24/长度、单字母 keep 32，头部前 20 与全集前 20 一致），展开层打开时才取全集（fullCandidates），不得为省每键成本把全集截掉，也不得每键付全集成本（1.1.22 compute avg 1.42→7.06ms 回退）；单字页签是全集的过滤视图，不另查一套；全部单音节逐个复核可达数=词库单字总数（2026-12-14 全量审计：421 个音节、86 个曾被截断、共缺 1746 字）
- nihka 首选「你好啊」，单字母补全只拼单字
- wuanan 选过「午安安」后首选「午安安」（按编码记用户词组，整句无词库条目也要记住）
- jibuvu 首选「记不住」（词库精确整词），beam 拼的「级不住」不得压精确整词（三音节以上同样适用）
- bfdidamoxy：exact「阵地打模型」不得压 beam「本地大模型」——gram（≥0.4 且领先 ≥0.3）与模型（领先 ≥3 nats）双强证据时 beam 整句晋升第一；真 exact 整词（记不住）gram/模型站在它一边、不得被推翻；学习短语 pin 不动
- erbldowjtcde「二百多万条的」必须进前二：跨段后缀搭配（多万|条 的万条）半权重计入 beam bonus，max 不叠加；评测 top1 171 不变、top5 216→217
- bibi 逐字手选成「屄屄」后，再打 bibi 首选「屄屄」（同一组字串内多次手选要整词记用户词组，只记 bi→屄 不够）
- 中英文混输：英文原词必须在候选条可见（常用英文词如 hello/ok/app 排第2、其它≥3字母原词排第5，空格仍首选中文）；禁止把原词 append 到 exact+fuzzy+partial+prefix 之后（会被 prefix(60)/候选条20个截掉，等于没加）

## 候选条/展开层
- 未展开候选条可横滑，点选灵敏
- 粘贴候选长文本只显示截断预览＋省略号，字号与普通候选一致（20pt）不得缩字号塞进候选条；点击仍上屏完整原文
- 展开区：顶栏右侧 56×54 透明覆盖层（用户 2026-12-09 定：跟微信一样宽、不要更宽，但整块全区域可点击；ExpandTouchOverlay 仅作区域标记，触发靠根 view 上的 TouchDownGestureRecognizer（delegate 按 56×54 区域+可见性过滤、按下即触发、cancelsTouchesInView 防候选误上屏、不与 strip/gap pan 同时识别），绕开 hit-test 顺序——靠覆盖层自身赢 hit-test 在真机反复失效；触发时 flush 延后候选计算但禁止 flush 后再查 count>6（箭头按旧计数显示、flush 重算≤6 时守卫吞点击=难点）；展开时 expandOverlay 每次刷新都置最前，不得只在签名变化时置前；候选按钮 isExclusiveTouch=false+isMultipleTouchEnabled=true 与字母键一致），箭头图标 15pt 不放大且按钮只显示不接触摸；候选≤6 或无组字时覆盖层隐藏不拦截；覆盖层不得 isExclusiveTouch（另一指未抬起时触摸被饿死）；候选按钮自定义触摸上屏：按下记录窗口坐标并捕获当时 onTap/候选值（延后刷新在按下抬起间重建池按钮、读当前 tag 会选错/落空）、移动>14pt 取消、抬起上屏（touchDown 会横滑碰词即上屏 1.0.39 回归；touchUpInside 会被微移/滑动/延后重建取消不灵敏；长按0.5s 不上屏、长按手势 cancelsTouchesInView=false）；横滑抑制只压拖动本身那次触摸（suppressTapSetAt 之前按下者），滑动后立刻新点的候选不得被 0.25s 抑制吞掉；CandidateButton touches 须调 super 保展开层 touchUpInside。不得靠 UIButton touchDown+point(inside:) 左扩（左扩48与候选滚动区重叠会被抢、只剩箭头能点）；候选区填满无大片空白；候选条用 1.0.32 约束布局（手动 frame 版 1.0.36 仍卡顿已回退）；尾约束切换必须先关旧再开新、全 required，禁止 999 尾约束（1.0.35 卡死）和先开后关（瞬时冲突打断展开96宽、第一次大后来缩到箭头）
- 展开长词占宽格不降字号、不被压（如「不做舔」）
- 六字候选一排能放两个
- 左侧拼音侧栏可上下滑、音节不重叠
- 展开头部编码独占一行，词频/单字页签下一行居中不遮挡
- 长按候选词 1 秒（候选条和展开层）在词上方出「重置词频」按钮，点按钮才重置并有提示，长按松手不得上屏；标点/计算/粘贴按钮长按不得误出按钮
- 连打上限 36 个字母（18 个音节）
- 大模型配置 JSON（含 API Key）不得进剪贴板历史或粘贴候选，旧历史中的配置须自动清除；App Group 不通时仍须能从剪贴板导入，导入成功后清掉系统剪贴板中的配置

## 性能
- 打字不卡、长打不变卡（缓存上限、写盘后台）
- 落叶打字不冻结
- 九宫格数字键按下即触发（touchDown），与字母键一样跟手；左列符号滑动时不误上屏（×、÷ 为左列直达键，不再靠 +上滑/-上滑）
- 九宫格微信布局：顶部标点条（。？！… . 、 “ ” ×收起）、左列灰键可上下滑动的符号列 @ % - + × ÷ = ( ) # *（透明返回固定左下不随滑动；不放 /，与 ÷ 重复，用户 2026-12-09 指出）、中间 1-9 与符号/0/.、右列灰键删除/空格/表情/换行、左下透明 ← 返回字母；有计算器候选时顶栏让候选条接管标点条
- 候选条横滑 1:1 跟手、按下就跟无死区：不得加 6pt/方向判断门槛（起步延迟），位移锚点为触摸起点；pan 位移/速度必须在不滚动的祖先坐标系（topBar）测量，在 candidateScroll 内测会半速跟随；惯性投影约 0.42、拖动/惯性中刷新不得重置 contentOffset
- beam 词对加分查询不得走 queryCache（词对条目冲爆 800 缓存、逐出精确编码行、每键重跑 SQL 打字卡顿），用独立 pairWordCache＋单次调用 pairMemo 去重
- 快速连打不漏词：touchesBegan 须处理集合内每个触摸（同键第二指也计数）；未蓄势光标拖动门槛 64pt+120ms（蓄势150ms后10pt），滚转打字滑向下一键不得误判拖动撤销字母；字母按下即进 buffer，候选计算合并延后到下一 runloop（空格/回车/commit 先 flush），不得在 touchesBegan 内同步算候选堵下一触摸；pendingTouchDownCount 在 viewWillAppear 重置，防丢失触摸卡住 marked text
- 词库更新：基础库更新后成人增量包必须自动重新合并（合并标记绑定基础库 id+版本）；换库失败须恢复旧库且不记新版本；同版本坏库点导入须重新下载；导入不得并发
- 学习排序：选过的词下次必须生效（学习清候选结果缓存，查询缓存保留）；beam/exact 先取更宽再加个人词频截断，不得加宽 beam 路径数拖慢打字
- 大模型提示词可在宿主 App 编辑并随配置传到键盘（含剪贴板导入）；输出格式硬性限定内置不可改；整句/纠错结果须过长度校验才上候选/替换

- 候选下拉展开页：必须能上下滚动（滚动视图与横向候选条同契约 canCancel=true、delays=false）；每个格子整格 1% 填充、无可见边框扩大点击区域；点哪个格子选哪个格子的词、不串邻格；滚动后第一下点选不得被吞（2026-12-11 全拼版同修后同步双拼，1.0.54 未打包、待真机验）

- 候选下拉展开页滚动必须照横向候选条：系统滚动 pan 禁用、自有 pan 手势驱动 contentOffset（cancelsTouchesInView=false），靠系统 pan 在真机滑不动（2026-12-11 用户实测 1.0.62 仍滑不动后定版）
- fuzzy 纠错变体查询不得走 queryCache（长串数百个变体多为空结果，冲爆 800 缓存逐出精确行、每键重跑 SQL），用独立 fuzzyVariantCache 且空结果也缓存（分段纠错每键重查同一批变体、多为空，limit 3000）；buffer 超过 10 字母时相邻键替换只查最后 8 字母（换位/删一键仍全串），短串纠错不得失效（nihj 首选仍须能出「你好」类纠错、ne/dmha 纠错排序不变）
- 学习短语排序：按衰减后次数（7/30 天档）+最近点选时间排序，并列时最近选的在前、不得靠字典迭代序；误触一次置顶后，一次正确点选必须压回去；旧版 user_phrases.json（无时间文件）必须照常解码不丢学习数据，存量短语按中间衰减档+最旧处理
- 先截断后加权盲区：exact 取 90 留 30、partial/beam 每段取 40 留 8（beam 路径数不得加宽）；已学短语（userPhrases 按段编码）须合并进 partial 与 beam 段候选，生僻字在展开层选过后打长串时 partial/整句里必须能出现，不得只靠加宽取数
- 词库增量更新：基础库/增量包更新只下载补丁链（manifest patches），不得整包重下、不得把之前的包重新合并一遍；基础库打补丁后成人包保持已最新（只恢复被补丁碰到的成人行、标记随基础库版本走），基础库整包替换时成人行用本地保存的行集重合并、不下载成人包；成人包补丁删词时恢复被覆盖的基础行、不得把基础库本有的词删没；兜底整包只许在首装/本地损坏/无补丁链/补丁校验失败时触发，网络错误不兜底；旧版安装（无 addon 行集文件）第一次成人包更新走一次整包下载建行集，之后增量；发布词库按 tools/README.md，旧补丁条目和文件不得删
- 上下滑动控制光标：光标拖动状态（空格/字母蓄势/键缝 pan 三条入口共用 cursorDragged）上下滑逐行移光标并尽量保持列位置；竖向步距 24pt/行，且必须竖向占主导（|dy|>=|dx|）才累计竖向位移，横滑为主时竖向位移丢弃不累计、不得斜向横滑误触换行（历史光标乱跳教训），横竖同滑只走占主导的轴；行列按拖动开始缓存的上下文换行符计算、不每步读宿主，净偏移钳制与横向共用；无换行长段落按约 20 字/行近似折行（宿主无行布局信息，宽窄屏列位置可差几字）；字母键未蓄势快速上滑仍出小字符号、蓄势（按住150ms）后上滑移光标，两者不得打架
- 增量包分数分层：prefix 补全和 beam/partial 分段里，增量包行（AddonState 行集，不用分数硬阈值）封顶 4000，略低于日常词地板（记不住 4218）；exact 全码匹配保持原分，打全成人词码仍靠前。前缀被 8000+ 填满时要再取一档 score<=7000 的日常词再合并。不装增量包时结果不变
- 学习缓存定向失效：learn() 只删咨询过该词 boost 的候选缓存，learnBigram() 只删咨询过该前词的缓存，不得再全清（忘记词、学习表剪枝、词库切换仍可全清）；选词后再打同一码不得每次冷算
- beam/partial 每段 8 条留 1 个名额给该码学过、但没进前 8 的最佳词，不得把学习词分数抬到压过常见词

## rewrite/candidate-engine（未真机验，未跑 CI）
- 分数分三路：frequency（基础分或 shadow 分，新成人词中性 4000）、source priority 只在 exact 全码、personal 按 (code,word) 封顶。prefix/beam 不得再看到成人包 8100–9200
- diyigekw 首选应为「第一」开头路径，不得是「的一个X」。的 在 de 学过不得抬 di 组句
- n / ni / jib 前缀日常词在前排；成人词打全码仍靠前；不装增量包时与 fb4cc62 一致
- 选词后再打同一码不得全清缓存冷算。learn 按咨询过的词/码定向失效
- 候选搜索在后台串行队列。主线程只更新 buffer 和预览。generation 丢弃过期结果。空格/回车 flush 在调用线程同步算，先作废在途搜索，不得等队列
- 组句边界代价 9500（40 句样本拟合值，非推导上界；4500 实测 diyigekw 出「地一个夸」已废；已知代价偏好少拆长词），搭配为词对 frequency 分的 1/4、单界封顶 1000、整句搭配+bigram 总封顶 2000，不得重叠双计
- diyipirf 首选「第一批人」，不得是「地一批人/的一批人」
- 导入/更新增量包后分数分层立即生效，不得等键盘进程重启（swap 写完版本+state 后 reload overlay 并清 prefix/query/candidate 缓存）
- 词库切换/导入、联想、清缓存、重置词频、学习持久化与后台候选搜索竞态：全部进 accessLock，swap 不得在后台 step 时 finalize/close
- 快打后点候选条：列表还是上一 buffer 时先 flush 再选对应位置，不得选到旧词；flush 时列表已是当前 buffer+当前词库结果则跳过主线程重算
- codeBoost 按 7/30 天衰减（无时间记录的存量按中间档），长按忘记词频须清 codeCounts；assoc/fuzzy/mixed 车道用 frequency 分，不得见成人包 8100–9200

- 评测器近似引擎（dp 按落点、干净剪 40、纠错 32+8；无学习状态、partial/prefix/mixed 未模拟）。旧的 53/234 作废。新基线 171/234。keepSegment 是死代码，已删，beam/partial 恢复 prefix(8)+学习保底。字后继表三档加分 169/166/164，均低于基线，未接入。每段留几条离线三组都是 171/234，引擎未改

- 三音节及以上：exact 前 5 + beam 前 5。只要存在覆盖全部输入的候选，前 5 里至少 min(2,整覆盖数) 个是整覆盖（只有 1 个也要保进前 5，去重后复验、移动不盲替换、首选不被挤）；截 60 时整覆盖优先于 partial/prefix 保留，整覆盖本身超 60 按原序截尾。jibuvu 首选仍是记不住
- 分段纠错：与干净路径同一遍 beam（状态带 corrected 标记，剪枝干净 32+纠错 8，expansions 约干净版 1.6 倍不得回两遍 2.6 倍）；单字和二字段可邻键纠一次，罚分 2600（评测器 --inject 真跑，129 条 syl3-6 注入+4 条 exact≥5 定向：恢复 78/129、exact≥5 1/4，干净 top1/top5 171/215 不变，corr_in_top5 10/234）；纠错句不得领先干净整句占 beam 车道首位；合并门控：干净最佳与纠错最佳差 >2600（=罚分，免罚也赢不了）时纠错句不进 beam 合并；第 5 位保底改分数门（参照 min(干净最佳, exact 第5名等效分) 差 ≤2600，无 exact 条数硬门，exact≥5 错码也可进前 5；优先可弃位，无可弃位可替换 exact 第 5 名，不动首选/学习短语/干净整句，成人词全码排 exact 第 5 在门通过时可被挤——离线干净样本被挤 0/234）；真无条件保底实测干净 top5 215→210、corr_in_top5 218/234 已废。nihj→你好、dmha 整词纠错不退化

- 键盘扩展不得易退出（jetsam）：overlay 索引走二进制落盘（overlay-index.bin 约1MB、稳定FNV哈希），启动只读二进制+指纹校验（stat，不解码state JSON）；指纹不符/索引损坏自愈解码一次重建；swap 只 reload 一次；init 不在主线程同步解码，索引后台就绪后清缓存重算；SQLite cache_size 钉在默认值 -2000（2000KiB，非低于默认）；clearCaches 清 shortPrefixCache。已知限制：首次升级无索引时后台解码一次建索引、该次有解码内存峰，之后走二进制；init 后台就绪清全部 overlay 相关缓存（candidate/query/shortPrefix/fuzzy/fuzzyVariant/pairWord/pairFreq/assoc）并通知 controller 重算当前 buffer

- 快打延迟刷条：手指按着或距上一字母/删除 <140ms（键间隔估算，非实测）时，本地、抬手、云、LLM 都不刷条，只存；删除的组字 buffer 与字母键同一条后台路径，世代淘汰在飞的旧结果。停手后同一 140ms 定时器先合 LLM/云再刷一次。空格/点选 flush 强制刷。展开区不延迟。预览每键更新。点选旧词不在新列表则吞点击、不提交旧首选

- gram 进 beam 解码（2026-12-14）：二字段 keep 8（乌鸡 wuji 第 8 须进池，keep 5 时 wujijr 乌鸡卷根本不生成）；词典搭配未触发时 gram 片段奖金 min(片段×600,1000)、未搭配罚 200 进 beam 总分，wujijr 首选乌鸡卷、bfdidamoxy 本地大模型第一、erbldowjtcde 二百多万条的进前二、yuglhkys 应该好用第 2；无 gram 文件时行为与旧版一致（fragmentScore nil 不奖不罚）；pairMemo 保证每唯一词对每键只查一次 mmap，不得逐扩张查表。语料标尺 tools/eval/corpus_samples.jsonl 2300 句：gram 关 top1 42.1%/top5 61.8%，开 46.0%/64.4%
- jide 首选「记得」：增量包 shadow 分可能是上一包的优先级分（己的 shadow 8836），frequencyScore 对多音节 shadow>7000 必须落中性分，不得信任 shadow 原值；overlay 索引构建同样不存优先级 shadow。真机 jidejcuv「记得叫谁」须进 rerank 头部
- strip 计时含展开网格重建：展开时打字全集由 candidateQueue 预备，refreshExpandOverlay 不得在主线程同步 fullCandidates 等 Engine 锁；hasDictionary/dictionaryGeneration 走快照锁，不得拿 accessLock 堵 strip
- gram rerank 评分走 fragmentCache、prewarm 切 App 后 60s 节流重发 WILLNEED，gram 行不得再尖到 15ms 量级
- 本地模型联想短语全长词典门（2 字也不例外），学习联想走 bigram 车道不受影响
- tail 残差（2026-12-15，1.1.27 日志 tail avg5.99/p95 19.07）：奇数键不得重跑 clean beam 取最佳句（bestSentenceCache 由 computeCandidates 填充，学习/词库变更失效），奇数 fuzzy 只查偶数长度删除变体（词库码全偶数长度，奇数变体是保证空查的 SQL）；tail-nested/tail-sentence/tail-fuzzy/tail-mixed/tail-finish 子分段保留定位
- 强学习短语进组句（xnzl 现在/心在双 pin）：effective>=2 的学习短语段行目标 4200+300/次封顶 5400 且 codeBoost 叠加，不得再 3500 封顶输给单字叠 boost；弱短语（单次）仍 2300+300/次且 codeBoost 扣除只计一次；同码两个强短语按 effective 决胜
- 展开网格首开/切过滤不得主线程同步 fullCandidates：先出头部（未过滤）或上一全集过滤行，全集 candidateQueue 异步备、落地 key 仍当前才重建；expandSignature 含 expandFullCacheKey，否则异步落地被签名守卫吞掉、网格永远停在头部
- large 档永不加载（2026-12-15）：rerank 宽 suffix（整句候选 >8 token）与联想长上下文（>32 token）都不得升 large，prefix 截断 32、宽行共同头分组评分、仍宽保引擎序；loadMs 不得出现 large，subsys model 只许 t8/p32/step_b16_p32_s8；切 App 后打长句 peak 不得再 80 量级
- 切屏叠加：viewWillAppear 先拆其他 VC 视图树（系统按宿主保留 VC，旧宿主 disappear 可能未跑），只许一个玻璃树在屏；切回旧宿主重建正常、buffer 保留
- tail-sentence 不得 miss 重跑 clean beam：缓存命中用 beam 最佳句，miss 用嵌套候选首个整覆盖干净行；单字母 prefix 缓存与 limit 无关（60/256 共用一条），tail-sentence avg 回 1ms 量级
- 长句单字母纠错召回（dazohbde 打字后的，2026-12-15）：纠错 dp 剪枝干净 32+纠错 8（清单一直写 8、引擎曾漂移成 4），纠错句尾巴留 10 进展开/rerank 头部；纠错行带 variant（正确）码的 codeBoost，学习在正确码下计（dazo->dazi 打字），correctedRowsCache 与 segmentRowsCache 同步失效；dazo 有打字、dazohbde 打字后的须进候选（选过一次打字即进 rerank 头部），woxdkjkk 我想看看不退化；离线注入恢复 top5 73->80/top16 92->104，干净 top1/top5 与 corr_in_top5 不变，expansions +6%
- 内存收尾（2026-12-15）：settings->letters 不得瞬时峰（重面板关闭先 detach+同步 relief 再贴 letters，打开重面板同理先扫再建）；空闲 arena 归还须在打字/提交/切面板三路径都武装；展开网格 60 格分片建、签名过期 chunk 必须中止（yi 展开乙/135 全集仍补齐）；单字母单字补全走 26 码索引直查，不得范围扫描全长码排序，tail-sentence avg 回个位数以下
- 联想去泛化（2026-12-15）：phrase 头部须空上下文重评分做条件增益（PMI 混合）排序，有没有/是不是类泛化短语不得默认占栏；返回 8 条过词典门再 cap 3 槽；联想必须跑、不回退，20M 模型天花板与排序问题分开判
- 重面板峰（2026-12-15）：settings 里复制日志后离开 settings，before 不得再 56 量级（diagnose plan 逐函数释放+relief）；clipboard 解码后 arena 归还；tail-sentence 冷首字母由启动预热覆盖，p95 回个位数，yi 乙/135 全集与具名案例名次不变
- 空闲 arena 归还（2026-12-15）：scheduleIdleArenaRelief 武装一次不得每键 cancel 重排；到点 buffer 非空/节流未到须重武装不得丢弃；真空闲 trimCaches+relief；长用 mem/peak/frag 对照 47.8/53.2/70.9 降
- 空闲 arena 归还不得要求 buffer 空（2026-12-15 长用 mem41.7/frag73）：距上键 4 秒即扫，idle 扫含 Engine trimCaches+stripWidth 清空+展开池裁配额+gram fragmentCache 半裁重建桶，再 relief；长句思考停顿后 mem/frag 须回落
- 猫爪（2026-12-15）：胳膊不透明渐变直臂不折弯（无下垂控制点），爪尖圆球+粉肉垫（主垫+三趾豆），pat/duck/wake/stop 肉垫层同步显隐释放；猫脸三丽鸥式超圆脸椭圆豆豆眼小嘴腮红头顶蝴蝶结，藏 T/Y 键后只露耳朵
- 猫手身子融洽（2026-12-15）：胳膊/球手/尾巴与身子同色（palette.body）同深描边，无独立 paw 色、无奶白球；肩部原点在身子椭圆内且臂层在 body/chest 之下（肩藏轮廓下），球手层在 chest 之上；腕部末端 flare 衔接球手，sheen 两端收尖内缩不得成矩形贴纸；休息球 scale 0.85 与 pat 收回终点一致不跳变
- arena 句子边界扫（2026-12-15 长用 mem46/peak56.8/frag69.6/vc=5）：提交清空 buffer 时 next runloop 扫（30 秒节流、不进按键路径），连续使用停顿 <4 秒也须定期归还；teardown 须清 per-VC 缓存（stripWidth/cloudTitle/llm/sentence/calc/llmConfig），保留 VC 不得常驻缓存钉页；长用 mem/frag 对照 46.0/69.6 降
- 发热降频（2026-12-15 手机发烫）：thermal fair 起降频（低电量模式算 fair），serious 更狠；rerank 最小间隔 0.8->2.0s、本地联想解码间隔 2.5/5s（延迟重跑重算 context，缓存联想不受影响）、云端词库防抖 400->1000/2000ms、云端整句 350->900/1800ms、云端大模型联想防抖+间隔 3/6s、剪贴板轮询 0.5->2/5s（通知路径仍即时）；功能不砍、凉下来自动恢复，thermal 不得长期 fair，联想/云端仍出
- 猫缩回动画（2026-12-15 用户视频）：停手 1.2 秒身子须逐渐下沉藏到 T/Y 键后，不得一帧突然藏完；裁剪线固定 y=57 不动画、整猫 0.6 秒匀速下沉，铃铛/下巴/嘴巴/鼻子/眼睛逐次没入键面（裁剪高度跟着缩会把部位消失挤到最后几帧），按键唤醒冒头拍键无延迟
- 猫休息腿在肚子前面（2026-12-15 用户：腿不在肚子后面）：臂层在猫图之上，休息双腿短腿停肚子两侧前面可见（肩在梯形身子前面、爪在身子底角、尖过键盘边），不得只露爪尖在身子下面；爪尖切片裁到奶白袜爪（底部 30%）顶部不爬下巴/项圈，拍键臂同在身子前面伸出
- trimHalf 真半裁（2026-12-15 长用 mem55.3/peak59/frag71.5/vc=7/candBtn108）：HalfEvictingCache.trimHalf 须按实际常驻量半裁，不得按 limit/2（seg360/1500 等未满缓存旧版空转）；gram fragmentCache 同理；句子边界扫节流 8 秒且先 drain candidateQueue；sweep 时展开池只留 32 按钮+清 expandFullCache；长用 mem/frag 对照 55.3/71.5 降、candBtn 回落

- 猫拍键胳膊根融身子（2026-12-15 用户：臂杆藏身子后仍不融合、像棍子从底角出来）：pat 肩原点深埋梯形身子（±6,y=42.5）、臂杆在猫图之后；身子后加同色渐变肩楔（根 18pt 宽藏轮廓内、30pt 内收至臂杆 8pt、两侧深描边、长度随伸长缩放近键不压键面），身子前同色小椭圆盖住身子描边与臂的交叉线，轮廓须身子→肩→臂连贯无切口无棍感；爪尖与休息短腿仍在身子前面不变（休息态用户已认可）；duck/wake 两容器同步下沉升起、淡出同步，stop 同步释放三层
- 猫分层图（2026-12-15 用户供 16 文件包）：叠放 body->双臂->head，body/head 同尺寸左上对齐；臂转轴 (64,110) 对准肩坐标 (253,642)/(459,642)（712x739 坐标系），拍键只绕肩旋转不伸缩不折弯，摆幅钳 ±30 度（顶段藏头/项圈下不露接口）；休息双臂垂顶行键面不消失，另一只臂全程在；头独立层绕颈 (356,640) 转、幅度最大约 12.6 度朝按键侧，sink 在 clip 视图、tilt 在 head 层不得同 transform 打架跳变；瞳孔跟键钳虹膜内；duck 固定裁剪 y=57 整猫匀速下沉逐次没入、臂淡出，wake 冒头拍键无延迟；图缩 192px 宽入库，stop 三图全释放
- 猫收不起来/手不伸（2026-12-15 用户截图，1.1.35 分层版）：duck 裁剪窗不得跟着猫下移——body/head clip 视图固定 y=57 永不 transform，下沉只动 clip 内 sink 层+臂容器，否则整猫沉到 T/Y 键面上全可见藏不住；拍键回调是全控制器共享静态槽，别的控制器出现/消失可偷走或清掉，在屏控制器须在 refreshTopBar 自愈重注册（isOnScreen 才抢），否则没按键唤醒猫、一直停藏匿态手淡出；wake 无条件重置臂 opacity、sinkOffset 与 isDucked 脱钩也须治，layout 重置臂透明度
- 内存 churn 治理（2026-12-15 长用 mem57.0/peak61.7/frag75.1/allocated108.1 vs inUse33.0）：联想 beam scratch（KV box 池上限 17 + step 输入数组 + allowed 常量表）跨调用池化复用、首 hyp box 清零，hide/release 必须丢池不得常驻；8 秒句子边界 sweep 只 relief+展开池裁 32，不得再 trim 半引擎/strip/cloud/gram 缓存（trim/回填循环本身是 churn，缓存 trim 只留 hide/压力）；长用 mem/frag 对照 57.0/75.1 降，联想照跑、具名案例名次不变
- 猫手够键/休息腿短/猫下移（2026-12-15 用户：手伸不到按键、不打字腿太长、猫太靠上身子与 T/Y 齐平）：整猫下移 12pt 身子压 T/Y 键面，duck sink 相应 40->28 耳朵仍探出；臂按袜线拆轴杆+爪尖两层（contentsRect 裁掉转轴以上段，宽摆角不露接口），休息轴杆收至 0.12、爪 0.8、总腿长约 14pt 爪停 T/Y 键面两侧微外撇；拍键摆角不钳制、轴杆按肩到键心距离伸长使爪尖落键心，爪尖不变形，另一只保持短腿；连打从 presentation 角度/长度重定向不飞，duck/wake/stop 三层同步淡出释放
- 新增输入方式/双拼方案交付门槛（2026-12-15 用户亲定，九宫格/微软/小鹤等一律适用）：新引擎只许新增语义独有部分（切分、车道、键位映射），内存回收/vc 治理/视图拆树/候选合并去重/按钮池/缓存上限/下载/学习存储必须复用现有机制，禁止平行再写一套；交付前逐项核真机长用指标：live vc 不得随宿主 App 数累积（系统保留 VC 须拆树，keys/candBtn 只剩在屏一棵树量级）、mem 长用不爬（对照同机双拼基线）、compute/strip p95 不劣化、thermal 不长期 fair；新缓存必须有上限且进 trimMemory/clearCaches 两档回收，query 类缓存上限按行数估算不得只数 key；汇报给代码行数增减与不能复用的逐项理由
- 背景图/颜色/色盘内存（2026-12-15 用户强调注意内存）：背景图选图即 ImageIO 降采样 ≤900px 存共享容器一张 JPEG，原图不落盘不常驻；键盘只解码一张（≤~2.7MB），清空/teardown/内存压力立即释放并恢复默认玻璃（glass alpha 0.35->1.0、border 0.10->0.22、shadow 0.05->0.12），无多图缓存不预加载，宿主预览图页面消失即释放；三色共用一个色盘 sheet（isPresented 单次呈现、切换目标只换绑定），不因开关色盘累积 VC/视图/观察者，颜色对象只在设置变更时解析缓存、每键零开销；交付前逐项核常驻增量/释放路径/vc 视图不累积/缓存上限/13PM 口径
- 长简拼（2026-12-15）：6-12 字母首字母串整串组句必须进前五（tools/eval_long_jianpin.py 分层 fit/test，改排序必跑）；分段候选仍须在头部可见；kshju 类同后缀变体不得占满前八（多样性重排）；jianpin 首选「简拼」不得被 tail 猜测「建平」压过；typo 车道只对近可切分 buffer 跑，长简拼不得出 fuzzy 垃圾、compute 不得尖峰
- 展开网格懒物化（2026-12-15）：打开展开 candBtn 不得随全集候选数涨到 300 量级（首建 ≤120 格），向下滚必须续建出全部候选（含 yi 乙全集可达），关闭/teardown 后 pending 续建不得复活旧网格；滚动手感与点选契约不变

- 全拼展开左侧栏（2026-12-15）：单音节 yi 须有「全部+yi」两标签、>8 音节长组字每音节一标签、简拼 yhl 须有「全部+y+yh+yhl」按字母标签且点选按前缀过滤；yi 单字全集（含乙）与懒物化续建不破坏
- 组字宿主绑定（2026-12-15）：组字中收起键盘切到另一输入框/App 再弹出，旧组字不得残留到新框（宿主已有文字时尤其）；同框同光标收起再弹出组字恢复；组字中点宿主移动光标，旧组字丢弃不提交到新位置；部分上屏后继续组字不误丢
- commitBuffer 部分上屏（2026-12-15）：首选只消费部分 buffer 时切面板/切中英/标点提交，余段须按新候选提交，不得把同一词上屏两次
- 全拼地基（2026-12-15 晚）：学习加分必须在前缀封顶之前（mao 学过吗仍毛第一、shiwo 学过是仍是我第一）；非法音节段（fianxin/yongfianxin）纠错必触发且点心/用点心进前五，typo 准入按全音节覆盖字母数不按音节数；可切分串混输裸首字母读法不得压 exact 整词（shuozhe 说着第一、生活着不得居首）；改候选必跑 tools/eval_audit.py（短简拼/混输/整词/typo 四类 fit+test）+ eval_quanpin + eval_long_jianpin + 双拼 eval_rank，数字进汇报

- 全拼 typo 守卫/探针（2026-12-15 1.0.6 日志）：打字中间态（可切分头+未完成音节尾，n>=9 或头有 exact 词）不得跑 typo 车道，compute-qp<=8 p95 对照 30.28/36.46 降、qp-typo 不得再尖到 84 量级；可切分元音错（qunping 类）探针须召回（全屏/全拼进候选、群平不居首），句子组词（haowande 好玩的/zheshiyige 这是一个）不被探针污染；typo 变体含元音替换/插入，预算 variant16/tail8，typo/探针绕过全部缓存不得冲工作集（qpCandHit 命中率回升）；改候选必跑 eval_audit（含 typo-vowel 层）
- 全拼 haowjd 类（2026-12-15）：半覆盖 buffer intercept 按 (n-coverage)/n 缩放、非可切分 mixed 猜测罚 150/裸首字母、exactFull 只认全音节整覆盖（mixed 猜测不得挡纠错），好望角类 beam 垃圾不得压已打音节；admission floor 参考非 fuzzy 整覆盖最佳分，纠错词不得把合法组词挤出全集
- 全拼每键分配（2026-12-15 长用 frag72/reliefs11 不降）：SQL 音节/词长过滤只取可用行（tail limit48）、tokenizations cap48、beam 父指针文本+mid keep32、缓存 struct 键（HalfEvictingCache 泛型 Key，String 站点成本不变）、best 字典 struct 键；长用 mem/frag 对照 49.4/72.3 降、thermal 不长期 fair；双拼时 qp 缓存全 0 路径不破坏
- phrase 联想准入选择（2026-12-15）：phrasesLocked 内先过词典门 >=4000 再选 8 条，色的感觉/性的东西/质的恶魔/运快乐类碎片不得占满槽位把真词挡在门外；联想必须跑、不关，栏里须出真词
- rerank exact 斜率（2026-12-15）：exact/cloudDict 槽加 234*(logp-组内 exact 均值)（200+234=434=1000/ln10 词典分斜率），车道间水平不变；nuo 挪/jian 键在上下文里名次须上移，上面/小猫/其他/模式居首不破坏，双拼 eval_rank top1/top5 不退化
- 日志 mode 标记（2026-12-15 用户要求）：PerfLog 头部 appgroup 后一行 mode=quanpin 或 mode=shuangpin/<方案名>，只在生成日志时读 Settings 一次，不进每键路径；query 行口径 query(cum sp+qp) 累计含全拼 SQL

- 简拼声母单位切分（2026-12-15 rsh 真机）：zh/ch/sh 整体声母 parse 必须进候选（rsh=r|sh 认识/人数/人说进头部，入世后类组句不得居首；zsh 这是/csh 城市/zhsh 同理），r|s|h 逐字母 parse 保留；组字预览 r sh、展开码标 r'sh、左侧分栏累计前缀 r/rs/rsh（标题即过滤范围）；改候选必跑 eval_audit jianpin-units 类（fit/test top1 对照 34/21）+ short-jianpin 不退化 + yhl/czg 名次不坏
