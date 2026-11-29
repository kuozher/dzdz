"""把訓練好的字級語言模型（train.py 輸出的 .pt）匯出成提交用的 fp16 檔 LexiconSource/lm_fp16.bin。

用法：python -I tools/neural_lm/export_fp16.py <模型.pt> <vocab.json> <輸出 lm_fp16.bin>

格式（小端序）：
  標頭 32 bytes："CLF1"、u32 版本(1)、u32 vocab、dim、layers、heads、ctx、字表位元組數
  之後依序 fp16，PyTorch 原排列：emb[V,D]、pos[ctx,D]、
    每層 ln1.w ln1.b qkv[3D,D] proj[D,D] ln2.w ln2.b fc1[4D,D] fc2[D,4D]、ln.w ln.b
  最後是字表：UTF-8、以 \\n 分隔（字表沒有空白字元）
建置時 tools/lm_binary.py 轉成 fp32 並預先轉置的 lm.bin（mmap 用）。
離線驗證（2026-11-17）：fp16 存檔與 fp32 的 LM 分數最大差 0.015，重排決策完全相同。
"""
import json
import struct
import sys

import numpy as np
import torch


def order(layers):
    names = ["emb.weight", "pos.weight"]
    for i in range(layers):
        names += [f"blocks.{i}.{n}" for n in
                  ("ln1.weight", "ln1.bias", "qkv.weight", "proj.weight", "ln2.weight", "ln2.bias", "fc1.weight", "fc2.weight")]
    return names + ["ln.weight", "ln.bias"]


def main(model_path, vocab_path, out_path):
    ck = torch.load(model_path, map_location="cpu")
    cfg, st = ck["cfg"], ck["state"]
    names = order(cfg["layers"])
    assert set(names) == set(st.keys()), set(names) ^ set(st.keys())
    vocab = json.load(open(vocab_path, encoding="utf-8"))
    assert len(vocab) == cfg["vocab"] and not any(any(c.isspace() for c in v) for v in vocab)
    vocab_bytes = "\n".join(vocab).encode("utf-8")
    with open(out_path, "wb") as f:
        f.write(b"CLF1" + struct.pack("<7I", 1, cfg["vocab"], cfg["dim"], cfg["layers"], cfg["heads"], cfg["ctx"],
                                      len(vocab_bytes)))
        n = 0
        for k in names:
            a = st[k].float().numpy().astype("<f2")
            f.write(np.ascontiguousarray(a).tobytes())
            n += a.size
        f.write(vocab_bytes)
    print(f"{out_path}：{n:,} 個參數（fp16），字表 {len(vocab)}")


if __name__ == "__main__":
    main(*sys.argv[1:])
