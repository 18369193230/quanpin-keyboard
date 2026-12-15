"""Offline replica of the Swift VimeML tokenizer (Keyboard/VimeMLReranker.swift).

Same algorithm: space -> U+2581, unigram Viterbi over unicode scalars
with piece scores from vimeml-vocab.txt, byte fallback for scalars no
piece covers (unknown penalty = min score - 10, as SentencePiece).
Compares against the official sentencepiece encoding.
Usage: vimeml_tokenizer_check.py <vocab.txt> <tokenizer.model>
Needs the sentencepiece pip package for the reference side only.
"""
import struct, sys

def load_vocab(path):
    pieces = []  # (piece, score, type)
    for line in open(path, encoding='utf-8'):
        bits, typ, piece = line.rstrip('\n').split('\t')
        piece = piece.replace('\\n', '\n').replace('\\t', '\t') \
                     .replace('\\r', '\r').replace('\\\\', '\\')
        score = struct.unpack('<f', struct.pack('<I', int(bits, 16)))[0]
        pieces.append((piece, score, int(typ)))
    return pieces

class Tokenizer:
    def __init__(self, pieces):
        self.pieces = pieces
        self.by_first = {}
        self.min_score = min(p[1] for p in pieces)
        for i, (piece, score, typ) in enumerate(pieces):
            if typ != 0 or not piece:
                continue  # skip byte/unknown/control pieces in lattice
            self.by_first.setdefault(piece[0], []).append((piece, score, i))
    def encode(self, text):
        s = text.replace(' ', '\u2581')
        n = len(s)
        # best[i] = (score, prev_index, token_ids) for prefix s[:i]
        best = [None] * (n + 1)
        best[0] = (0.0, -1, [])
        for i in range(n):
            if best[i] is None:
                continue
            base = best[i][0]
            matched_single = False
            for piece, score, pid in self.by_first.get(s[i], []):
                if s.startswith(piece, i):
                    if len(piece) == 1:
                        matched_single = True
                    j = i + len(piece)
                    cand = base + score
                    if best[j] is None or cand > best[j][0]:
                        best[j] = (cand, i, [pid])
            if not matched_single:
                # Byte fallback: one scalar, unknown penalty.
                ids = [8 + b for b in s[i].encode('utf-8')]
                cand = base + self.min_score - 10.0
                if best[i + 1] is None or cand > best[i + 1][0]:
                    best[i + 1] = (cand, i, ids)
        out, i = [], n
        while i > 0:
            _, prev, ids = best[i]
            out = ids + out
            i = prev
        return out

SAMPLES = [
    '我们明天一起去吃饭', '我们明天一起去迟返', '今天天气不错',
    '我想去上班', '你好世界', 'hello world 123', '', 'a b', ' a',
    'a\tb', 'a\nb', 'ＡＢＣ', '，。！？', '\U0001F600笑', 'café',
    'naïve', '①②', '\u3000', 'x\u00a0y', '上班还是上半',
    '我明天要去北京出差，记得带身份证。', '这是一个测试句子，用来验证分词。',
    '自然码双拼输入法', '候选词重排模型', '2026年12月12日晚上8点',
    'iPhone 17 Pro Max', '价格是100元', '他说：“好的。”',
]

def main():
    vocab_path, model_path = sys.argv[1], sys.argv[2]
    tok = Tokenizer(load_vocab(vocab_path))
    import sentencepiece as spm
    sp = spm.SentencePieceProcessor(model_file=model_path)
    bad = 0
    for s in SAMPLES:
        mine, ref = tok.encode(s), sp.encode(s)
        ok = mine == ref
        bad += not ok
        print(('OK ' if ok else 'DIFF '), repr(s), mine, '' if ok else ref)
    print(f'{len(SAMPLES) - bad}/{len(SAMPLES)} match')
    sys.exit(1 if bad else 0)

if __name__ == '__main__':
    main()
