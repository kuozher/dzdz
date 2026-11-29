"""由公開的 eval/real_sentences.tsv 產生「有前文」的單詞組字題，供 discrim.py fixture 的一致性資料使用。

每句依備註欄的分詞，取第 2 個起、累計 2～4 音節的連續 1～2 詞當目標，前面的詞當前文（第 6 欄）。
用法：python3 -I context_eval.py <real_sentences.tsv> <輸出.tsv> [只取的句子類別 [輸出類別名]]
    常設評測的 eval/context_dev_eval.tsv：python3 -I tools/neural_lm/context_eval.py eval/real_sentences.tsv eval/context_dev_eval.tsv real_dev context_dev
    （只取 real_dev 句；real_test 句已被看過多次，不放進常設評測）
"""
import sys

TONES = "ˊˇˋ˙"


def keys_of(reading):
    out = ""
    for syl in reading.split("-"):
        out += syl if syl[-1] in TONES else syl + "ˉ"
    return out


def main(src, dst, only=None, category="context"):
    out = ["id\tcategory\tkeys\texpected\tnote\tcontext"]
    for line in open(src, encoding="utf-8").read().splitlines()[1:]:
        c = line.split("\t")
        if len(c) < 5 or (only and c[1] != only):
            continue
        segs = [s.split(":", 1) for s in c[4].split("|") if ":" in s]
        for start in range(1, len(segs)):
            for n in (1, 2):
                part = segs[start:start + n]
                if len(part) < n:
                    continue
                syl = sum(len(r.split("-")) for _, r in part)
                if 2 <= syl <= 4:
                    word = "".join(w for w, _ in part)
                    keys = "".join(keys_of(r) for _, r in part)
                    ctx = "".join(w for w, _ in segs[:start])
                    out.append(f"{c[0]}-{start}-{n}\t{category}\t{keys}\t{word}\t\t{ctx}")
    open(dst, "w", encoding="utf-8").write("\n".join(out) + "\n")
    print(f"{dst}：{len(out) - 1} 題")


if __name__ == "__main__":
    main(*sys.argv[1:])
