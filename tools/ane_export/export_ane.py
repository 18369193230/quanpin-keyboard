"""ANE re-export of VimeML zh-v2-20m, round 1.

Based on official zh_ane.py bt layout (FP16 compute, fixed shapes,
-1e4 mask). Four functions only, trimmed to keyboard usage
(candidates <=10 -> B16, suffix <=32, prefill <=95):

  score_b16_t8_p32    short suffix / short context
  score_b16_t32_p96   full range
  prefix_t32          prefill <=32 tokens from empty
  prefix_t96          prefill <=96 tokens from empty

IO stays fp32 (iofp32) so the keyboard interface barely changes.
Variants: int8c (per-channel INT8, primary) and fp16 (quality
reference; official probe showed int8c ranking worse than the
shipped block32 INT8, fp16 better).

Runs on macOS only (coremltools 9.0). Expects a VimeML checkout
(--vimeml), an inference bundle dir (--bundle: weights.pt,
config.json, tokenizer.model, manifest.json) and optionally the
shipped kvbatch-v4 package dir (--current) for precision compare.
"""
import argparse
import json
import statistics
import sys
import time
from pathlib import Path

import numpy as np

SCORE_SHAPES = ((16, 8, 32), (16, 32, 96))   # (B, T, P)
PREFIX_SHAPES = (32, 96)                     # T, from empty prefix
# Phrase prediction (association) step functions, aligned
# with the score/prefix tiers. S=8 private-cache slots:
# 1 fed context token + up to 5 fed generated tokens for a
# 2-6 char phrase (every generated token is >=1 char).
# allowed = ids 8..12287 (12280, the example builder
# draws from VOCAB-8): phrase beam restricts to
# pure-hanzi pieces on the keyboard side, which needs the
# whole distribution, not a 256-id shortlist.
STEP_SHAPES = ((16, 32, 8), (16, 96, 8))     # (B, P, S)
LAYERS, HEADS, HEAD_DIM = 9, 6, 64

CASES = [
    ("我们就是", ["有", "又", "友", "右"]),
    ("今天天气", ["不错", "不测", "不侧"]),
    ("我打几个", ["长句", "场景", "常句"]),
    ("这个事情", ["很重要", "很重样", "很种要"]),
    ("他已经", ["到了", "倒了", "道了"]),
    ("请你帮我", ["看一下", "砍一下", "刊一下"]),
    ("手机没电", ["了", "啦", "垃"]),
    ("我觉得", ["可以", "刻以", "科以"]),
    ("明天早上", ["八点", "吧点", "把点"]),
    ("这家店的", ["味道", "未到", "卫道"]),
    ("他说话很", ["直接", "直截", "值接"]),
    ("我们需要", ["时间", "十间", "石间"]),
    ("问题是", ["没有", "梅有", "每有"]),
    ("他做事很", ["认真", "认针", "任真"]),
    ("这本书", ["很好看", "很号看", "很耗看"]),
    ("我刚才", ["看见他了", "看间他了", "砍见他了"]),
    ("价格太", ["贵了", "桂了", "跪了"]),
    ("他跑得", ["很快", "很筷", "很会"]),
    ("我们一起", ["吃饭吧", "吃反吧", "迟饭吧"]),
    ("这个方案", ["可行", "可形", "渴行"]),
    ("他对我", ["很好", "很号", "很耗"]),
    ("天气冷了多", ["穿点", "船点", "传点"]),
    ("我不知道", ["怎么办", "怎没办", "怎莫办"]),
    ("他学习很", ["努力", "奴力", "怒力"]),
    ("这条路", ["很长", "很常", "很尝"]),
    ("我们公司", ["在北京", "再北京", "在被京"]),
    ("他每天都", ["跑步", "跑不", "抛步"]),
    ("这个字怎么", ["读", "毒", "独"]),
    ("我想要一杯", ["水", "睡", "税"]),
    ("他回答得", ["很清楚", "很青楚", "很轻楚"]),
    ("时间不早了该", ["睡了", "水了", "税了"]),
    ("她笑起来很", ["好看", "号看", "耗看"]),
    ("我们先", ["商量一下", "商量一夏", "上量一下"]),
    ("他力气很", ["大", "达", "打"]),
    ("这件衣服", ["多少钱", "多绍钱", "多烧钱"]),
    ("我明天", ["有事", "有是", "有试"]),
    ("他唱歌很", ["好听", "号听", "耗听"]),
    ("路口左转就", ["到了", "倒了", "道了"]),
    ("这个电影", ["不错", "不测", "不侧"]),
    ("我们已经", ["尽力了", "进力了", "近力了"]),
    ("他开车很", ["稳", "问", "闻"]),
    ("请把门", ["关上", "官上", "观上"]),
    ("我饿了想", ["吃饭", "吃反", "迟饭"]),
    ("他工作很", ["忙", "芒", "盲"]),
    ("这道题", ["很难", "很南", "很男"]),
    ("我们下周", ["见", "建", "件"]),
    ("他眼睛很", ["大", "达", "打"]),
    ("雨下得", ["很大", "很达", "很打"]),
]


def load_model(vimeml, bundle):
    sys.path.insert(0, str(Path(vimeml) / "src"))
    from vimeml.deployment import zh_v1
    lm = zh_v1.BundleLMZh(bundle)
    return lm, lm.model.float().eval()


class PrefixGraph:
    """Built lazily once torch/vimeml imports exist."""

    @staticmethod
    def make(model, za):
        import torch
        from torch import nn

        class Prefix(nn.Module):
            def __init__(self, model):
                super().__init__()
                self.model = model.eval()

            def forward(self, input_ids, prefix_length,
                        prefix_key, prefix_value):
                m = self.model
                start = prefix_length.expand(input_ids.shape[0])
                _, keys, values = za._bt_layers(
                    m, input_ids, start,
                    (prefix_length, prefix_key, prefix_value), None)
                return keys, values

        return Prefix(model).eval()


def example_score(shape, za):
    return za.example("score", shape, "bt")


def example_prefix(t, vocab):
    import torch
    g = torch.Generator().manual_seed(11)
    ids = torch.randint(8, vocab, (1, t), generator=g, dtype=torch.int32)
    plen = torch.tensor([0], dtype=torch.int32)
    pk = torch.zeros(LAYERS, 1, HEADS, 1, HEAD_DIM)
    pv = torch.zeros(LAYERS, 1, HEADS, 1, HEAD_DIM)
    return ids, plen, pk, pv


def convert_one(name, traced, labels, outputs, example, weights, out):
    import coremltools as ct
    import torch
    from coremltools.optimize import coreml as opt
    inputs = [ct.TensorType(
        name=n, shape=tuple(x.shape),
        dtype=np.int32 if x.dtype == torch.int32 else np.float32)
        for n, x in zip(labels, example)]
    t0 = time.perf_counter()
    mlm = ct.convert(
        traced, source="pytorch", convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT16,
        inputs=inputs,
        outputs=[ct.TensorType(name=n, dtype=np.float32)
                 for n in outputs],
        skip_model_load=True)
    if weights == "int8c":
        from vimeml.deployment import zh_v1
        cfg = opt.OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8",
            weight_threshold=zh_v1.WEIGHT_THRESHOLD,
            granularity="per_channel")
        mlm = opt.linear_quantize_weights(
            mlm, config=opt.OptimizationConfig(global_config=cfg))
    mlm.save(str(out))
    return round(time.perf_counter() - t0, 1)


def export_variant(model, za, vocab, weights, outdir):
    import coremltools as ct
    import torch
    outdir = Path(outdir)
    parts = outdir / "parts"
    parts.mkdir(parents=True, exist_ok=True)
    records = {}
    jobs = []
    for shape in SCORE_SHAPES:
        name = za.score_name(*shape)
        ex = example_score(shape, za)
        graph = za.graph(model, "score", "bt")
        with torch.inference_mode():
            traced = torch.jit.trace(graph, ex)
        jobs.append((name, traced,
                     ("input_ids", "targets", "prefix_length",
                      "prefix_key", "prefix_value"),
                     ["target_logprobs"], ex))
    za.ALLOWED = za.VOCAB
    for shape in STEP_SHAPES:
        name = za.step_name(*shape)
        ex = za.example("step", shape, "bt")
        graph = za.graph(model, "step", "bt")
        with torch.inference_mode():
            traced = torch.jit.trace(graph, ex)
        jobs.append((name, traced,
                     ("input_ids", "position", "key_cache",
                      "value_cache", "prefix_length",
                      "prefix_key", "prefix_value", "allowed"),
                     ["logsumexp", "allowed_logits",
                      "new_key", "new_value"], ex))
    for t in PREFIX_SHAPES:
        name = f"prefix_t{t}"
        ex = example_prefix(t, vocab)
        graph = PrefixGraph.make(model, za)
        with torch.inference_mode():
            traced = torch.jit.trace(graph, ex)
        jobs.append((name, traced,
                     ("input_ids", "prefix_length",
                      "prefix_key", "prefix_value"),
                     ["new_key", "new_value"], ex))
    for name, traced, labels, outputs, ex in jobs:
        secs = convert_one(name, traced, labels, outputs, ex,
                           weights, parts / f"{name}.mlpackage")
        records[name] = {"convert_s": secs,
                         "inputs": {n: list(x.shape)
                                    for n, x in zip(labels, ex)}}
        print(weights, name, secs, "s", flush=True)
    desc = ct.utils.MultiFunctionDescriptor()
    for name, *_ in jobs:
        desc.add_function(str(parts / f"{name}.mlpackage"),
                          src_function_name="main",
                          target_function_name=name)
    desc.default_function_name = jobs[0][0]
    ct.utils.save_multifunction(desc, str(outdir / "model.mlpackage"))
    total = sum(p.stat().st_size
                for p in (outdir / "model.mlpackage").rglob("*")
                if p.is_file())
    return {"weights": weights, "package_bytes": total,
            "functions": records}


def split_case(processor, context, candidates):
    seqs = [[2] + processor.encode(context + c) for c in candidates]
    ctx = [2] + processor.encode(context)
    common = 0
    while (all(len(s) > common + 1 for s in seqs)
           and len({s[common] for s in seqs}) == 1):
        common += 1
    common = max(common, 1)
    return seqs[0][:common], [s[common:] for s in seqs]


def compare_rank(got, want):
    order = lambda xs: sorted(range(len(xs)), key=lambda i: -xs[i])
    flips = sum(1 for i in range(len(got)) for j in range(i + 1, len(got))
                if (got[i] - got[j]) * (want[i] - want[j]) < 0)
    return {"top1": order(got)[0] == order(want)[0],
            "exact": order(got) == order(want),
            "flipped_pairs": flips,
            "max_abs": max(abs(x - y) for x, y in zip(got, want))}


def summarize(rows):
    return {"cases": len(rows),
            "top1_equal": sum(r["top1"] for r in rows),
            "exact_order": sum(r["exact"] for r in rows),
            "flipped_pairs": sum(r["flipped_pairs"] for r in rows),
            "max_abs_sum_diff": max(r["max_abs"] for r in rows),
            "median_max_abs_sum_diff":
                statistics.median(r["max_abs"] for r in rows)}


class AneRunner:
    """End-to-end through the exported prefix+score functions."""

    def __init__(self, package, unit="CPU_AND_NE"):
        import coremltools as ct
        cu = getattr(ct.ComputeUnit, unit)
        self.models = {}
        for shape in SCORE_SHAPES:
            name = f"score_b{shape[0]}_t{shape[1]}_p{shape[2]}"
            self.models[name] = ct.models.MLModel(
                str(Path(package) / "model.mlpackage"),
                compute_units=cu, function_name=name)
        for t in PREFIX_SHAPES:
            name = f"prefix_t{t}"
            self.models[name] = ct.models.MLModel(
                str(Path(package) / "model.mlpackage"),
                compute_units=cu, function_name=name)
        for shape in STEP_SHAPES:
            name = f"step_b{shape[0]}_p{shape[1]}_s{shape[2]}"
            self.models[name] = ct.models.MLModel(
                str(Path(package) / "model.mlpackage"),
                compute_units=cu, function_name=name)

    def scores(self, head, conts):
        # head includes BOS; prefill head[:-1], feed head[-1]+suffix
        pre = head[:-1]
        t_pref = 32 if len(pre) <= 32 else 96
        ids = np.zeros((1, t_pref), np.int32)
        ids[0, :len(pre)] = pre
        zero = np.zeros((LAYERS, 1, HEADS, 1, HEAD_DIM), np.float32)
        out = self.models[f"prefix_t{t_pref}"].predict({
            "input_ids": ids,
            "prefix_length": np.array([0], np.int32),
            "prefix_key": zero, "prefix_value": zero})
        width = max(len(c) for c in conts)
        shape = SCORE_SHAPES[0] if (width <= 8 and len(pre) <= 32) \
            else SCORE_SHAPES[1]
        b, t, p = shape
        pk = np.zeros((LAYERS, 1, HEADS, p, HEAD_DIM), np.float32)
        pv = np.zeros_like(pk)
        n = min(len(pre), p)
        pk[:, :, :, :n] = np.asarray(out["new_key"], np.float32)[:, :, :, :n]
        pv[:, :, :, :n] = np.asarray(out["new_value"], np.float32)[:, :, :, :n]
        feed_ids = np.zeros((b, t), np.int32)
        targets = np.zeros((b, t), np.int32)
        for r in range(b):
            c = conts[r] if r < len(conts) else conts[0]
            fed = [head[-1]] + list(c[:-1])
            feed_ids[r, :len(c)] = fed
            targets[r, :len(c)] = c
        lp = self.models[f"score_b{b}_t{t}_p{p}"].predict({
            "input_ids": feed_ids, "targets": targets,
            "prefix_length": np.array([len(pre)], np.int32),
            "prefix_key": pk, "prefix_value": pv})["target_logprobs"]
        lp = np.asarray(lp, np.float64)
        return [float(lp[r, :len(c)].sum())
                for r, c in enumerate(conts)]


    def phrases(self, processor, context, beam_width=16):
        """Mirror of the keyboard phrase beam: prefill all
        but the last context token, step-feed the last one,
        then beam-decode pure-hanzi pieces to 2-6 chars."""
        import re
        hanzi = []
        for i in range(processor.vocab_size()):
            piece = processor.id_to_piece(i)
            if piece and re.fullmatch(r"[\u4e00-\u9fff]+", piece):
                hanzi.append((i, piece))
        ctx = [2] + processor.encode(context)
        pre, last = ctx[:-1], ctx[-1]
        t_pref = 32 if len(pre) <= 32 else 96
        ids = np.zeros((1, t_pref), np.int32)
        ids[0, :len(pre)] = pre
        zero = np.zeros((LAYERS, 1, HEADS, 1, HEAD_DIM), np.float32)
        out = self.models[f"prefix_t{t_pref}"].predict({
            "input_ids": ids,
            "prefix_length": np.array([0], np.int32),
            "prefix_key": zero, "prefix_value": zero})
        p = t_pref
        pk = np.zeros((LAYERS, 1, HEADS, p, HEAD_DIM), np.float32)
        pv = np.zeros_like(pk)
        pk[:, :, :, :len(pre)] = np.asarray(
            out["new_key"], np.float32)[:, :, :, :len(pre)]
        pv[:, :, :, :len(pre)] = np.asarray(
            out["new_value"], np.float32)[:, :, :, :len(pre)]
        allowed = np.arange(8, 12288, dtype=np.int32)
        # hypothesis: (score, text, fed_token, position,
        #              key_cache, value_cache)
        hyps = [(0.0, "", last, 0,
                 np.zeros((LAYERS, HEADS, 8, HEAD_DIM), np.float32),
                 np.zeros((LAYERS, HEADS, 8, HEAD_DIM), np.float32))]
        finished = []
        for _ in range(6):
            rows = (hyps * 16)[:16]
            kc = np.zeros((LAYERS, 16, HEADS, 8, HEAD_DIM), np.float32)
            vc = np.zeros_like(kc)
            for r, h in enumerate(rows):
                kc[:, r] = h[4]; vc[:, r] = h[5]
            out = self.models[f"step_b16_p{p}_s8"].predict({
                "input_ids": np.array(
                    [[h[2]] for h in rows], np.int32),
                "position": np.array(
                    [h[3] for h in rows], np.int32),
                "key_cache": kc, "value_cache": vc,
                "prefix_length": np.array([len(pre)], np.int32),
                "prefix_key": pk, "prefix_value": pv,
                "allowed": allowed})
            logits = np.asarray(out["allowed_logits"], np.float64)
            lse = np.asarray(out["logsumexp"], np.float64)
            nk = np.asarray(out["new_key"], np.float32)
            nv = np.asarray(out["new_value"], np.float32)
            cand = []
            for r, h in enumerate(rows[:len(hyps)]):
                logp = logits[r] - lse[r]
                top = np.argpartition(
                    -logp[[i - 8 for i, _ in hanzi]], 32)[:32]
                for t in top:
                    tid, piece = hanzi[t]
                    text = h[1] + piece
                    if len(text) > 6:
                        continue
                    k2 = h[4].copy(); v2 = h[5].copy()
                    k2[:, :, h[3]] = nk[:, r, :, 0]
                    v2[:, :, h[3]] = nv[:, r, :, 0]
                    cand.append((h[0] + float(logp[tid - 8]), text,
                                 tid, h[3] + 1, k2, v2))
            cand.sort(key=lambda c: -c[0])
            hyps = []
            for c in cand:
                if len(c[1]) >= 2:
                    finished.append(c)
                if len(c[1]) < 6 and len(hyps) < beam_width:
                    hyps.append(c)
            if not hyps:
                break
        finished.sort(key=lambda c: -c[0])
        out_phrases = []
        for c in finished:
            if any(c[1].startswith(o) or o.startswith(c[1])
                   for o in out_phrases):
                continue
            out_phrases.append(c[1])
            if len(out_phrases) >= 5:
                break
        return out_phrases


class CurrentRunner:
    """Shipped kvbatch-v4 package, keyboard-style calls."""

    def __init__(self, package):
        import coremltools as ct
        self.prefix = ct.models.MLModel(
            str(Path(package) / "model.mlpackage"),
            compute_units=ct.ComputeUnit.CPU_ONLY,
            function_name="prefix")
        self.score = ct.models.MLModel(
            str(Path(package) / "model.mlpackage"),
            compute_units=ct.ComputeUnit.CPU_ONLY,
            function_name="score")

    def scores(self, head, conts):
        pre = head[:-1]
        zero = np.zeros((LAYERS, 1, HEADS, 1, HEAD_DIM), np.float32)
        if pre:
            out = self.prefix.predict({
                "input_ids": np.array([pre], np.int32),
                "prefix_length": np.array([0], np.int32),
                "prefix_key": zero, "prefix_value": zero})
            pk = np.asarray(out["new_key"], np.float32)
            pv = np.asarray(out["new_value"], np.float32)
        else:
            pk = pv = zero
        b = len(conts)
        width = max(len(c) for c in conts)
        feed_ids = np.zeros((b, width), np.int32)
        targets = np.zeros((b, width), np.int32)
        for r, c in enumerate(conts):
            feed_ids[r, :len(c)] = [head[-1]] + list(c[:-1])
            targets[r, :len(c)] = c
        lp = self.score.predict({
            "input_ids": feed_ids, "targets": targets,
            "prefix_length": np.array([len(pre)], np.int32),
            "prefix_key": pk, "prefix_value": pv})["target_logprobs"]
        lp = np.asarray(lp, np.float64)
        return [float(lp[r, :len(c)].sum())
                for r, c in enumerate(conts)]


def plan_summary(package):
    import shutil
    import tempfile
    import coremltools as ct
    from collections import Counter
    from coremltools.models.compute_plan import MLComputePlan
    from coremltools.models.compute_device import (
        MLCPUComputeDevice, MLGPUComputeDevice,
        MLNeuralEngineComputeDevice)
    kinds = {MLCPUComputeDevice: "cpu", MLGPUComputeDevice: "gpu",
             MLNeuralEngineComputeDevice: "ane"}
    tmp = Path(tempfile.mkdtemp())
    result = {}
    try:
        compiled = ct.utils.compile_model(
            str(Path(package) / "model.mlpackage"),
            str(tmp / "m.mlmodelc"))
        # MLComputePlan has no function_name in coremltools 9.0;
        # plan each function by making it the default in a copy.
        names = [f"score_b{b}_t{t}_p{p}" for b, t, p in SCORE_SHAPES] \
            + [f"prefix_t{t}" for t in PREFIX_SHAPES] \
            + [f"step_b{b}_p{p}_s{s}" for b, p, s in STEP_SHAPES]
        for fname in names:
            desc = ct.utils.MultiFunctionDescriptor()
            for n in names:
                desc.add_function(str(Path(package) / "model.mlpackage"),
                                  src_function_name=n,
                                  target_function_name=n)
            desc.default_function_name = fname
            copy_pkg = tmp / f"{fname}.mlpackage"
            ct.utils.save_multifunction(desc, str(copy_pkg))
            comp = ct.utils.compile_model(
                str(copy_pkg), str(tmp / f"{fname}.mlmodelc"))
            plan = MLComputePlan.load_from_path(
                path=str(comp),
                compute_units=ct.ComputeUnit.CPU_AND_NE)
            fn = plan.model_structure.program.functions[fname]
            where, cost = Counter(), Counter()
            for op in fn.block.operations:
                usage = plan.get_compute_device_usage_for_mlprogram_operation(op)
                if usage is None:
                    continue
                dev = kinds.get(type(usage.preferred_compute_device),
                                "other")
                est = plan.get_estimated_cost_for_mlprogram_operation(op)
                where[dev] += 1
                cost[dev] += est.weight if est else 0.0
            total = sum(cost.values()) or 1.0
            result[fname] = {
                "ops_by_device": dict(where),
                "cost_share": {k: round(v / total, 4)
                               for k, v in cost.items()}}
            print("plan", fname, result[fname], flush=True)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return result


def latency(runner_scores, processor, repeats=30):
    head, conts = split_case(processor, *CASES[0])
    for _ in range(5):
        runner_scores(head, conts)
    xs = []
    for _ in range(repeats):
        t0 = time.perf_counter()
        runner_scores(head, conts)
        xs.append((time.perf_counter() - t0) * 1000)
    xs.sort()
    return {"p50_ms": round(statistics.median(xs), 3),
            "p95_ms": round(xs[int(0.95 * (len(xs) - 1))], 3)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--vimeml", required=True)
    ap.add_argument("--bundle", required=True)
    ap.add_argument("--current")
    ap.add_argument("--out", required=True)
    ap.add_argument("--variants", default="int8c,fp16")
    a = ap.parse_args()

    lm, model = load_model(a.vimeml, a.bundle)
    from vimeml.deployment import zh_ane as za, zh_v1_batch3 as z3
    vocab = za.VOCAB
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    report = {"cases": len(CASES), "variants": {}}

    reference = z3.TorchRunner(model)
    wants = []
    for context, cands in CASES:
        head, conts = split_case(lm.processor, context, cands)
        want, _ = z3.score_continuations(reference, head, conts)
        wants.append((head, conts, want))

    runners = {}
    if a.current:
        runners["current_int8b32_cpu"] = CurrentRunner(a.current).scores
    for weights in a.variants.split(","):
        pkg = out / f"bt-{weights}-iofp32"
        info = export_variant(model, za, vocab, weights, pkg)
        runner = AneRunner(pkg, "CPU_AND_NE")
        runners[f"ane_{weights}"] = runner.scores
        info["plan"] = plan_summary(pkg)
        if weights == "int8c":
            samples = {}
            for ctx in ("我们一起", "今天天气", "我觉得这个方案",
                        "手机没电", "明天早上八点"):
                t0 = time.perf_counter()
                samples[ctx] = {
                    "phrases": runner.phrases(lm.processor, ctx),
                    "ms": round(
                        (time.perf_counter() - t0) * 1000, 1)}
                print("phrase", ctx, samples[ctx], flush=True)
            info["phrase_samples"] = samples
        report["variants"][weights] = info

    for label, fn in runners.items():
        rows = [compare_rank(fn(head, conts), want)
                for head, conts, want in wants]
        entry = {"ranking_vs_fp32": summarize(rows),
                 "latency_case0": latency(fn, lm.processor)}
        report.setdefault("accuracy", {})[label] = entry
        print(label, json.dumps(entry, ensure_ascii=False), flush=True)

    (out / "report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2),
        encoding="utf-8")
    print("REPORT", json.dumps(report, ensure_ascii=False))


if __name__ == "__main__":
    main()
