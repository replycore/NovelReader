#!/usr/bin/env python3
"""书房 App 图标程序化绘制（D-42）：深绿底 + 米黄打开的书。

无外部素材，PIL 超采样绘制 1024 PNG 三版：
- AppIcon.png        浅色版：深绿底、米黄书页、金色书签
- AppIcon-Dark.png   深色版：近黑绿底、书页提亮（iOS 深色图标）
- AppIcon-Tinted.png 灰度版：系统 tinted 着色用（只靠明度分层）

用法：python3 Tools/make_app_icon.py
输出：Sources/Assets.xcassets/AppIcon.appiconset/
"""
import math
import os

from PIL import Image, ImageDraw

SS = 4               # 超采样倍数
SIZE = 1024
OUT = os.path.join(os.path.dirname(__file__), "..", "Sources",
                   "Assets.xcassets", "AppIcon.appiconset")

PALETTES = {
    "AppIcon.png": dict(
        bg_top=(18, 74, 58), bg_bottom=(10, 46, 36),
        page=(246, 236, 205), page_edge=(222, 203, 158),
        line=(38, 92, 72), spine=(16, 60, 46), ribbon=(201, 154, 62)),
    "AppIcon-Dark.png": dict(
        bg_top=(10, 16, 14), bg_bottom=(4, 8, 7),
        page=(252, 244, 219), page_edge=(232, 214, 172),
        line=(30, 80, 62), spine=(12, 44, 34), ribbon=(224, 178, 84)),
    "AppIcon-Tinted.png": dict(
        bg_top=(52, 52, 52), bg_bottom=(34, 34, 34),
        page=(235, 235, 235), page_edge=(196, 196, 196),
        line=(90, 90, 90), spine=(70, 70, 70), ribbon=(150, 150, 150)),
}


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def page_points(cx, top, bottom, half_w, side, curve):
    """一页书的轮廓：外缘竖直、上下缘向书脊弧线收拢。side=-1 左页 +1 右页。"""
    pts = []
    steps = 40
    # 上缘：书脊 -> 外缘
    for i in range(steps + 1):
        t = i / steps
        x = cx + side * half_w * t
        y = top + curve * math.sin(t * math.pi * 0.62)
        pts.append((x, y))
    # 外缘下行
    pts.append((cx + side * half_w, bottom - curve * 0.55))
    # 下缘：外缘 -> 书脊
    for i in range(steps, -1, -1):
        t = i / steps
        x = cx + side * half_w * t
        y = bottom - curve * math.sin(t * math.pi * 0.62)
        pts.append((x, y))
    return pts


def draw_icon(pal):
    s = SIZE * SS
    img = Image.new("RGB", (s, s), pal["bg_bottom"])
    d = ImageDraw.Draw(img)
    # 纵向渐变底
    for y in range(s):
        d.line([(0, y), (s, y)], fill=lerp(pal["bg_top"], pal["bg_bottom"], y / s))

    cx = s / 2
    half_w = s * 0.36
    top, bottom = s * 0.24, s * 0.78
    curve = s * 0.055

    # 书的投影
    shadow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    for side in (-1, 1):
        pts = [(x, y + s * 0.022) for x, y in
               page_points(cx, top, bottom, half_w, side, curve)]
        sd.polygon(pts, fill=(0, 0, 0, 90))
    img.paste(Image.alpha_composite(img.convert("RGBA"), shadow).convert("RGB"), (0, 0))
    d = ImageDraw.Draw(img)

    # 书页下层（页边厚度感）：略放大、错位
    for side in (-1, 1):
        pts = page_points(cx, top + s * 0.016, bottom + s * 0.016,
                          half_w + s * 0.010, side, curve)
        d.polygon(pts, fill=pal["page_edge"])
    # 书页本体
    for side in (-1, 1):
        d.polygon(page_points(cx, top, bottom, half_w, side, curve),
                  fill=pal["page"])

    # 书脊中线
    d.line([(cx, top + s * 0.004), (cx, bottom - s * 0.004)],
           fill=pal["spine"], width=int(s * 0.008))

    # 页内文字行：随页弧度微弯的短线，两页各四行
    line_w = int(s * 0.013)
    for side in (-1, 1):
        for row in range(4):
            y0 = top + s * (0.105 + row * 0.088)
            x_in = cx + side * s * 0.055
            x_out = cx + side * s * (0.265 if row < 3 else 0.185)
            pts = []
            for i in range(25):
                t = i / 24
                x = x_in + (x_out - x_in) * t
                y = y0 + curve * 0.55 * math.sin(t * math.pi * 0.62)
                pts.append((x, y))
            d.line(pts, fill=pal["line"], width=line_w)

    # 金色书签带：从右页上缘垂下，燕尾缺口
    rx = cx + s * 0.205
    rw = s * 0.045
    ry_top = top + curve * 0.82
    ry_bot = bottom + s * 0.085
    d.polygon([(rx - rw / 2, ry_top), (rx + rw / 2, ry_top),
               (rx + rw / 2, ry_bot), (rx, ry_bot - s * 0.038),
               (rx - rw / 2, ry_bot)], fill=pal["ribbon"])

    return img.resize((SIZE, SIZE), Image.LANCZOS)


def main():
    os.makedirs(OUT, exist_ok=True)
    for name, pal in PALETTES.items():
        path = os.path.join(OUT, name)
        draw_icon(pal).save(path)
        print("wrote", path, os.path.getsize(path), "bytes")


if __name__ == "__main__":
    main()
