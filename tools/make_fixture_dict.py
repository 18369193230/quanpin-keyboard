#!/usr/bin/env python3
"""Build Tests/Fixtures/fixture_dict.db from a real
unified_dict.db: syllable-vocabulary subset (all
pinyin syllables in the set below), word length<=4,
score>=4200 or single char, top40 per pinyin, plus
legacy code rows over the kept character set.
Usage: make_fixture_dict.py <unified_dict.db> <out.db>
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
gan duan piao dong ban suan chu qin yi nan nao mai nai lia dia yo""".split())
# Replay-case syllables (gjdrpcld, 2026-12-17) keep
# the full score band: the corrected-composition
# word edges (gan dian 4034, ban duan 3881) sit
# below the 4200 cutoff, and a fixture without
# them cannot reproduce the device beam margin.
replay_syl=set("gan duan piao liang dian dong ban suan ye chu qin yi nan nao wo mai dian".split())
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
