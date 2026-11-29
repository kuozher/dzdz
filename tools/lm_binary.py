"""建置期：LexiconSource/lm_fp16.bin（提交的 fp16 字級語言模型）→ lm.bin（mmap 推論用 fp32）。

用法：python3 -I -B tools/lm_binary.py <lm_fp16.bin> <輸出 lm.bin>（由 LexiconBinaryPlugin 呼叫，只用標準函式庫）

lm.bin 格式（小端序，供 CharLM.swift mmap）：
  標頭 16384 bytes（對齊分頁）："CLM2"、u32 vocab、dim、layers、heads、ctx、字表位元組數、u64 檔案總長
  之後依序 fp32：emb[V,D]、embT[D,V]、pos[ctx,D]、
    每層 ln1.w ln1.b qkvT[D,3D] projT[D,D] ln2.w ln2.b fc1T[D,4D] fc2T[4D,D]、ln.w ln.b
  最後是字表（UTF-8、\\n 分隔）
線性層權重預先轉置成 [輸入, 輸出]：Accelerate sgemm 以 NoTrans 呼叫時不會另外打包複製權重；
轉置呼叫實測會多出最多約 10MB 不可回收的 footprint（2026-11-17 NNProbe）。
"""
import array
import struct
import sys

HEADER = 16384


def main(src, dst):
    if sys.byteorder != "little":
        sys.exit("lm_binary.py：只支援小端序主機")
    data = open(src, "rb").read()
    if data[:4] != b"CLF1":
        sys.exit(f"{src}：不是 CLF1 格式")
    version, V, D, L, H, T, vocab_len = struct.unpack_from("<7I", data, 4)
    if version != 1:
        sys.exit(f"{src}：不支援的版本 {version}")
    pos = 32

    def take(n):
        nonlocal pos
        vals = struct.unpack_from(f"<{n}e", data, pos)
        pos += n * 2
        return vals

    def transpose(flat, rows, cols):
        """[rows, cols] 列優先 → [cols, rows]"""
        out = []
        for c in range(cols):
            out.extend(flat[c::cols])
        return out

    emb = take(V * D)
    chunks = [emb, transpose(emb, V, D), take(T * D)]
    for _ in range(L):
        ln1w, ln1b = take(D), take(D)
        qkv = take(3 * D * D)
        proj = take(D * D)
        ln2w, ln2b = take(D), take(D)
        fc1 = take(4 * D * D)
        fc2 = take(4 * D * D)
        chunks += [ln1w, ln1b, transpose(qkv, 3 * D, D), transpose(proj, D, D), ln2w, ln2b,
                   transpose(fc1, 4 * D, D), transpose(fc2, D, 4 * D)]
    chunks += [take(D), take(D)]
    vocab = data[pos:pos + vocab_len]
    if pos + vocab_len != len(data):
        sys.exit(f"{src}：檔案長度不符（預期 {pos + vocab_len}，實際 {len(data)}）")

    body = array.array("f")
    for c in chunks:
        body.extend(c)
    total = HEADER + len(body) * 4 + vocab_len
    head = b"CLM2" + struct.pack("<6IQ", V, D, L, H, T, vocab_len, total)
    with open(dst, "wb") as f:
        f.write(head + b"\0" * (HEADER - len(head)))
        body.tofile(f)
        f.write(vocab)


if __name__ == "__main__":
    main(*sys.argv[1:])
