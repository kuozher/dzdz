#!/usr/bin/env python3
"""將 Unicode `emoji-test.txt` 轉為鍵盤擴充功能使用的精簡 JSON 資源。

用法（請先自行下載 https://unicode.org/Public/emoji/latest/emoji-test.txt）：
    python3 -I tools/build_emoji_json.py <emoji-test.txt> SmoothKeyboardExtension/Resources/emoji.json [--max-version 16.0]

`--max-version`：只收錄不晚於此 Emoji 版本的項目（預設 16.0；iOS 27.2 模擬器實測 E17.0 起顯示為問號方塊）。系統字型尚未支援的新 Emoji 會顯示成問號方塊，
升級 iOS 後可調高此值重新產生。

輸出格式：
{
  "version": "18.0",
  "groups": [
    {"id": "Smileys & Emotion", "title": "笑臉與情緒", "icon": "😀",
     "items": ["😀", ...],               # 只列不含膚色的基本形
     "variants": {"👋": ["👋🏻", ...]}}  # 支援膚色者的變體（長按選取）
  ]
}

只收錄 fully-qualified 項目，略過 Component 群組；膚色變體依「去除膚色修飾符與 FE0F 後相同」歸到基本形。
"""

import json
import sys
from pathlib import Path

GROUP_TITLES = {
    "Smileys & Emotion": ("笑臉與情緒", "😀"),
    "People & Body": ("人物與身體", "👋"),
    "Animals & Nature": ("動物與自然", "🐻"),
    "Food & Drink": ("食物與飲料", "🍔"),
    "Travel & Places": ("旅遊與地點", "🚗"),
    "Activities": ("活動", "⚽"),
    "Objects": ("物品", "💡"),
    "Symbols": ("符號", "🔣"),
    "Flags": ("旗幟", "🏁"),
}

SKIN_TONES = {0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF}
VS16 = 0xFE0F


def variant_key(codepoints):
    return tuple(cp for cp in codepoints if cp not in SKIN_TONES and cp != VS16)


DEFAULT_MAX_VERSION = "16.0"


def parse_version(text: str):
    return tuple(int(part) for part in text.split("."))


def main(src: Path, dst: Path, max_version: str = DEFAULT_MAX_VERSION) -> None:
    limit = parse_version(max_version)
    version = ""
    groups = []
    current = None
    base_by_key = {}

    for raw in src.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("# Version:"):
            version = line.split(":", 1)[1].strip()
            continue
        if line.startswith("# group:"):
            name = line.split(":", 1)[1].strip()
            if name == "Component":
                current = None
                continue
            title, icon = GROUP_TITLES.get(name, (name, ""))
            current = {"id": name, "title": title, "icon": icon, "items": [], "variants": {}}
            groups.append(current)
            base_by_key = {}
            continue
        if current is None or not line or line.startswith("#"):
            continue
        fields, _, comment = line.partition("#")
        cps_text, _, status = fields.partition(";")
        if status.strip() != "fully-qualified":
            continue
        # 註解格式：「😀 E1.0 grinning face」
        version_token = next((tok for tok in comment.split() if tok.startswith("E") and tok[1:2].isdigit()), "E0.0")
        if parse_version(version_token[1:]) > limit:
            continue
        codepoints = [int(cp, 16) for cp in cps_text.split()]
        emoji = "".join(chr(cp) for cp in codepoints)
        has_tone = any(cp in SKIN_TONES for cp in codepoints)
        key = variant_key(codepoints)
        if has_tone and key in base_by_key:
            current["variants"].setdefault(base_by_key[key], []).append(emoji)
            continue
        current["items"].append(emoji)
        if not has_tone:
            base_by_key[key] = emoji

    for group in groups:
        if not group["variants"]:
            del group["variants"]

    payload = {"version": version, "maxEmojiVersion": max_version, "groups": groups}
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(json.dumps(payload, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    total = sum(len(g["items"]) for g in groups)
    variants = sum(len(v) for g in groups for v in g.get("variants", {}).values())
    print(f"Emoji {version}（收錄至 E{max_version}）: {len(groups)} 群組、{total} 個基本形、{variants} 個膚色變體 → {dst}")


if __name__ == "__main__":
    args = sys.argv[1:]
    max_version = DEFAULT_MAX_VERSION
    if "--max-version" in args:
        i = args.index("--max-version")
        max_version = args[i + 1]
        del args[i:i + 2]
    if len(args) != 2:
        sys.exit("用法：build_emoji_json.py <emoji-test.txt> <輸出 emoji.json> [--max-version 16.0]")
    main(Path(args[0]), Path(args[1]), max_version)
