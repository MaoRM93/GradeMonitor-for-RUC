#!/usr/bin/env python3
"""生成 DMG 安装窗口的背景图。

设计稿是 `scripts/dmg_background.png`（1400x1050，比例 4:3）。
本脚本只负责把它缩放成 Finder 窗口内容区的尺寸，输出 1x 与 @2x 两档：

    1x  -> 700x525   （= WIN_W x WIN_H，见 build_dmg.sh）
    2x  -> 1400x1050 （Retina，与设计稿同尺寸，不会重采样）

窗口尺寸必须与设计稿同比例，否则 Finder 会把背景拉伸变形。
1400:1050 == 700:525 == 4:3，所以取 700x525。

用法：
    python3 scripts/make_dmg_background.py <输出目录>
"""

import os
import shutil
import subprocess
import sys

try:
    from PIL import Image
except ImportError:
    Image = None

# 画布尺寸（= Finder 窗口的**内容区**尺寸，必须与 build_dmg.sh 的 WIN_W/WIN_H 一致）
W, H = 700, 525

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
SOURCE = os.path.join(SCRIPT_DIR, "dmg_background.png")


def build_with_pil(out_dir: str) -> None:
    """使用 PIL 缩放到目标尺寸。"""
    src = Image.open(SOURCE).convert("RGB")
    for scale, name in [(1, "background.png"), (2, "background@2x.png")]:
        size = (W * scale, H * scale)
        img = src.resize(size, Image.LANCZOS) if src.size != size else src
        img.save(os.path.join(out_dir, name), "PNG")


def build_with_sips(out_dir: str) -> None:
    """无 PIL 时回退到 macOS 内置 sips。"""
    out_1x = os.path.join(out_dir, "background.png")
    out_2x = os.path.join(out_dir, "background@2x.png")
    subprocess.run(
        ["sips", "-z", str(H), str(W), SOURCE, "--out", out_1x],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    shutil.copyfile(SOURCE, out_2x)
    subprocess.run(
        ["sips", "-z", str(H * 2), str(W * 2), out_2x],
        check=True,
        stdout=subprocess.DEVNULL,
    )


def main() -> int:
    if len(sys.argv) < 2:
        print("用法: make_dmg_background.py <输出目录>", file=sys.stderr)
        return 2
    if not os.path.isfile(SOURCE):
        print(f"错误：找不到设计稿 {SOURCE}", file=sys.stderr)
        return 1

    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)

    if Image is not None:
        build_with_pil(out_dir)
    else:
        build_with_sips(out_dir)
    print(f"    背景图: {W}x{H} 与 {W * 2}x{H * 2} -> {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
