"""字級小型因果 Transformer 語言模型（tied embedding、learned position）。

用法：python -I train.py <資料夾> <輸出.pt> [--layers 4 --dim 256 --heads 4 --ctx 96 --steps 20000 --batch 128]
"""
import argparse
import json
import math
import os
import sys
import time

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F


class Block(nn.Module):
    def __init__(self, dim, heads):
        super().__init__()
        self.ln1 = nn.LayerNorm(dim)
        self.qkv = nn.Linear(dim, 3 * dim, bias=False)
        self.proj = nn.Linear(dim, dim, bias=False)
        self.ln2 = nn.LayerNorm(dim)
        self.fc1 = nn.Linear(dim, 4 * dim, bias=False)
        self.fc2 = nn.Linear(4 * dim, dim, bias=False)
        self.heads = heads

    def forward(self, x):
        b, t, d = x.shape
        q, k, v = self.qkv(self.ln1(x)).split(d, dim=2)
        q, k, v = (z.view(b, t, self.heads, d // self.heads).transpose(1, 2) for z in (q, k, v))
        y = F.scaled_dot_product_attention(q, k, v, is_causal=True)
        x = x + self.proj(y.transpose(1, 2).reshape(b, t, d))
        return x + self.fc2(F.gelu(self.fc1(self.ln2(x))))


class CharLM(nn.Module):
    def __init__(self, vocab, dim, layers, heads, ctx):
        super().__init__()
        self.cfg = dict(vocab=vocab, dim=dim, layers=layers, heads=heads, ctx=ctx)
        self.emb = nn.Embedding(vocab, dim)
        self.pos = nn.Embedding(ctx, dim)
        self.blocks = nn.ModuleList(Block(dim, heads) for _ in range(layers))
        self.ln = nn.LayerNorm(dim)
        for m in self.modules():
            if isinstance(m, (nn.Linear, nn.Embedding)):
                nn.init.normal_(m.weight, std=0.02)

    def forward(self, idx):
        t = idx.shape[1]
        x = self.emb(idx) + self.pos(torch.arange(t, device=idx.device))
        for blk in self.blocks:
            x = blk(x)
        return self.ln(x) @ self.emb.weight.T


def batches(data, ctx, batch, device, rng):
    starts = rng.integers(0, len(data) - ctx - 1, batch)
    x = np.stack([data[s:s + ctx] for s in starts]).astype(np.int64)
    y = np.stack([data[s + 1:s + ctx + 1] for s in starts]).astype(np.int64)
    return torch.from_numpy(x).to(device), torch.from_numpy(y).to(device)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    ap.add_argument("out")
    ap.add_argument("--layers", type=int, default=4)
    ap.add_argument("--dim", type=int, default=256)
    ap.add_argument("--heads", type=int, default=4)
    ap.add_argument("--ctx", type=int, default=96)
    ap.add_argument("--steps", type=int, default=20000)
    ap.add_argument("--batch", type=int, default=128)
    ap.add_argument("--lr", type=float, default=2e-3)
    a = ap.parse_args()

    device = "mps" if torch.backends.mps.is_available() else "cpu"
    vocab = json.load(open(os.path.join(a.data, "vocab.json"), encoding="utf-8"))
    train = np.memmap(os.path.join(a.data, "train.bin"), dtype=np.uint16, mode="r")
    valid = np.memmap(os.path.join(a.data, "valid.bin"), dtype=np.uint16, mode="r")
    model = CharLM(len(vocab), a.dim, a.layers, a.heads, a.ctx).to(device)
    n_params = sum(p.numel() for p in model.parameters())
    print(f"參數 {n_params / 1e6:.2f}M；train {len(train) / 1e6:.0f}M tokens；"
          f"{a.steps} 步 × {a.batch} × {a.ctx} = {a.steps * a.batch * a.ctx / 1e6:.0f}M tokens", flush=True)

    decay = [p for n, p in model.named_parameters() if p.dim() >= 2]
    no_decay = [p for n, p in model.named_parameters() if p.dim() < 2]
    opt = torch.optim.AdamW([{"params": decay, "weight_decay": 0.1}, {"params": no_decay, "weight_decay": 0}],
                            lr=a.lr, betas=(0.9, 0.95))
    rng = np.random.default_rng(0)
    vrng = np.random.default_rng(1)
    warm = 500
    t0 = time.time()
    for step in range(1, a.steps + 1):
        lr = a.lr * min(1, step / warm) * (0.1 + 0.9 * 0.5 * (1 + math.cos(math.pi * step / a.steps)))
        for g in opt.param_groups:
            g["lr"] = lr
        x, y = batches(train, a.ctx, a.batch, device, rng)
        loss = F.cross_entropy(model(x).view(-1, len(vocab)), y.view(-1))
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        opt.step()
        if step % int(os.environ.get("EVAL_EVERY", 1000)) == 0 or step == a.steps:
            model.eval()
            with torch.no_grad():
                vl = np.mean([F.cross_entropy(model(vx).view(-1, len(vocab)), vy.view(-1)).item()
                              for vx, vy in (batches(valid, a.ctx, a.batch, device, vrng) for _ in range(20))])
            model.train()
            print(f"步 {step}：train {loss.item():.3f}、valid {vl:.3f}（困惑度 {math.exp(vl):.1f}）、"
                  f"{(time.time() - t0) / 60:.1f} 分", flush=True)
            torch.save({"cfg": model.cfg, "state": model.state_dict()}, a.out)


if __name__ == "__main__":
    main()
