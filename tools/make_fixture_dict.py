#!/usr/bin/env python3
"""Build Tests/Fixtures/fixture_dict.db from a real
unified_dict.db: syllable-vocabulary subset (all
pinyin syllables in the set below), word length<=4,
score>=4200 or single char, top40 per pinyin, plus
legacy code rows over the kept character set.
Usage: make_fixture_dict.py <unified_dict.db> <out.db>

Source generation note (2026-12-17 rebuild): built
from ~/workspace/quanpin-keyboard/Keyboard/
unified_dict.db (2026-12-15 file, pre-consolidation
unified dictionary; the shipping base+expand packs
are newer). Replay-case word scores were checked
against that source and the offline mirror ranks on
the fixture match the full-source ranks for every
ReplayCases.json case, so the older generation does
not move the asserted orderings; rebuild from a
current unified_dict.db when one is in the tree.
"""
import sqlite3, os
import sys
src=sqlite3.connect('file:%s?mode=ro' % sys.argv[1],uri=True)
syl=set("""kai men shen me ni hao zhe ge shi jie jue fang an ne wo men da jia xue xi zhong guo ren min
jin tian ming zuo wan shang xia lai qu kan ting shuo du xie wen ti jian di fang
peng you lao tong gong sheng huo hua li ke ji shu jing she hui fa zhan jian she gai cheng nong cun jiao yi liao jian kang quan huan bao
zai you mei bu le de yi er san si wu liu qi ba jiu shi bai qian wan yi zhi zhi dao xiang yao hui neng ke yi ying gai
jin nian qu nian xian zai hou lai qian mian li mian wai bian pang bian zuo you dong xi nan bei chun xia qiu dong
zao chen zhong wu pang wan ye li xing qi zhou mo jie ri sheng ri kuai le gao xing xi huan ai chi he shui cha fan cai rou yu
che lu qiao men kou shou jiao yan jing er duo bi zi zui ba tou fa lian xin li qi liang liang
sha wei zen yang na li tu shu guan xiao ri shui huo shan chuan tian kong yun yu xue feng lei dian tai yang yue liang xing guang
gan duan piao dong ban suan chu qin yi nan nao mai nai lia dia yo
qiang zheng ju gou xiong bang dou yong xing dai ma""".split())
# Replay-case syllables (gjdrpcld, 2026-12-17) keep
# the full score band: the corrected-composition
# word edges (gan dian 4034, ban duan 3881) sit
# below the 4200 cutoff, and a fixture without
# them cannot reproduce the device beam margin.
# 2026-12-19: dai ma added so the codeCorr lane
# (tlma -> dai ma) is reachable in unit tests;
# 2026-12-17 expansion, same reason: shi wei (3724),
# zheng ju (3634), bai shi (4154), wan zi (4146),
# da zi / 沓子 (3903), kan sha / sha dou (4000) and
# the association forbiddens dou bu yong / dou mei
# you / dou bu xing all sit at or below the cutoff;
# without the full band the 是为抢劫 / 百十万字 /
# 整句出 / 狗熊掰棒子 / 沓子 / 看啥联想 cases
# cannot reproduce on the fixture at all.
replay_syl=set("gan duan piao liang dian dong ban suan ye chu qin yi nan nao wo mai shi wei qiang jie bai wan zi zheng ju gou xiong bang da kan sha dou bu yong mei you xing".split())
rows=src.execute("select code,word,score,pinyin,initials from entries").fetchall()
keep=[r for r in rows if r[3] and len(r[1])<=4 and (r[2]>=4200 or len(r[1])==1 or all(s in replay_syl for s in r[3].split())) and all(s in syl for s in r[3].split())]
chars=set(''.join(r[1] for r in keep))
import collections
byp=collections.defaultdict(list)
for r in keep: byp[r[3]].append(r)
keep=[r for v in byp.values() for r in sorted(v,key=lambda x:-x[2])[:40]]
chars=set("".join(r[1] for r in keep))
keep+=[r for r in rows if r[1] in ('这是啥',) and r not in keep]
keep+=[r for r in rows if not r[3] and all(c in chars for c in r[1])]
# Symbol-pack replay rows (2026-12-18): name words plus the
# generated symbol rows for the sample pinyins, from
# tools/build_symbol_addon.py output in dict-src/ (skipped
# when the pack has not been built locally).
import glob, json
sample_pinyin={'she shi du','hua shi du','ping fang mi',
 'da yu deng yu','cheng hao','jian tou','xing hao'}
keep+=[r for r in rows if r[3] in sample_pinyin
       and r[1] in ('华氏度','平方米','大于等于','乘号')
       and r not in keep]
packs=sorted(glob.glob(os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    'dict-src','natural-symbols-addon-*.json')))
if packs:
    pack=json.load(open(packs[-1]))
    scores={(r[0],r[1]):int(r[2]) for r in pack['upserts']}
    keep+=[(d[0],d[1],scores[(d[0],d[1])],d[2],d[3])
           for d in pack['dual'] if d[2] in sample_pinyin]
out=sys.argv[2]
if os.path.exists(out): os.remove(out)
db=sqlite3.connect(out)
db.execute("CREATE TABLE entries (code TEXT NOT NULL, word TEXT NOT NULL, score INTEGER NOT NULL, pinyin TEXT, initials TEXT)")
db.executemany("insert into entries values (?,?,?,?,?)",keep)
for sql in ["CREATE INDEX idx_code_word ON entries (code, score DESC, word)",
"CREATE INDEX idx_qp_pinyin ON entries (pinyin, score DESC)",
"CREATE INDEX idx_qp_initials ON entries (initials, score DESC)",
"CREATE INDEX idx_word ON entries (word, score DESC)"]:
    db.execute(sql)
db.commit(); db.execute("VACUUM"); db.close()
print(len(keep),'rows',os.path.getsize(out),'bytes')
