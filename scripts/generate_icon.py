#!/usr/bin/env python3
"""Generates SpeakEasy macOS AppIcon.icns (and optional iOS AppIcon-1024.png) from Resources/AppIconMic.svg."""
import math
import os
import subprocess
import sys
import tempfile
from typing import Optional
import numpy as np
from PIL import Image, ImageDraw, ImageFilter


def squircle_points(cx: float, cy: float, half: float, power: float = 4.6, steps: int = 360):
    pts = []
    for i in range(steps):
        t = 2.0 * math.pi * i / steps
        ct = math.cos(t)
        st = math.sin(t)
        x = cx + half * math.copysign(abs(ct) ** (2.0 / power), ct)
        y = cy + half * math.copysign(abs(st) ** (2.0 / power), st)
        pts.append((x, y))
    return pts


def render_svg_alpha_mask(svg_path: str, target_size: int) -> Image.Image:
    """Renders the monochrome SVG via macOS QuickLook into an antialiased alpha mask."""
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(
            ["qlmanage", "-t", "-s", str(target_size), "-o", tmp, svg_path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=True,
        )
        png_name = os.path.basename(svg_path) + ".png"
        rendered = Image.open(os.path.join(tmp, png_name)).convert("L")
        if rendered.size != (target_size, target_size):
            rendered = rendered.resize((target_size, target_size), Image.Resampling.LANCZOS)
        # Convert black-on-white raster into clean alpha mask
        arr = 255 - np.asarray(rendered, dtype=np.uint8)
        arr = np.where(arr < 10, 0, arr).astype(np.uint8)
        return Image.fromarray(arr, mode="L")


def burnt_orange_gradient(size: int, top_y: float = 0.0, bot_y: Optional[float] = None) -> Image.Image:
    bot_y = float(size) if bot_y is None else bot_y
    grad = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gd = ImageDraw.Draw(grad)
    top_rgb = (242, 108, 16)
    bot_rgb = (206, 76, 0)
    span = max(1.0, bot_y - top_y)
    for y in range(size):
        t = min(1.0, max(0.0, (y - top_y) / span))
        r = int(top_rgb[0] + (bot_rgb[0] - top_rgb[0]) * t)
        g = int(top_rgb[1] + (bot_rgb[1] - top_rgb[1]) * t)
        b = int(top_rgb[2] + (bot_rgb[2] - top_rgb[2]) * t)
        gd.line([(0, y), (size, y)], fill=(r, g, b, 255))
    return grad


def draw_icon(size: int, svg_path: str, for_ios: bool = False) -> Image.Image:
    s = max(1024, size)
    canvas = Image.new("RGBA", (s, s), (0, 0, 0, 0))

    if for_ios:
        canvas = burnt_orange_gradient(s)
        emblem_box = int(s * 0.82)
    else:
        half = s * 0.405
        cx = cy = s / 2.0
        poly = squircle_points(cx, cy, half)

        # Soft macOS icon drop shadow
        shadow_layer = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        sd = ImageDraw.Draw(shadow_layer)
        sd.polygon(squircle_points(cx, cy + s * 0.018, half), fill=(0, 0, 0, 95))
        shadow_layer = shadow_layer.filter(ImageFilter.GaussianBlur(radius=s * 0.025))
        canvas = Image.alpha_composite(canvas, shadow_layer)

        mask = Image.new("L", (s, s), 0)
        ImageDraw.Draw(mask).polygon(poly, fill=255)
        grad = burnt_orange_gradient(s, cy - half, cy + half)
        squircle_img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        squircle_img.paste(grad, (0, 0), mask)

        rim = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        ImageDraw.Draw(rim).polygon(poly, outline=(255, 255, 255, 58), width=max(2, int(s * 0.008)))
        squircle_img = Image.alpha_composite(squircle_img, rim)
        canvas = Image.alpha_composite(canvas, squircle_img)
        emblem_box = int(s * 0.72)

    # Composite hand-drawn microphone SVG in crisp white with subtle depth shadow
    alpha_mask = render_svg_alpha_mask(svg_path, emblem_box)
    offset_x = (s - emblem_box) // 2 - int(s * 0.018)
    offset_y = (s - emblem_box) // 2

    mic_shadow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    dark_fill = Image.new("RGBA", (emblem_box, emblem_box), (40, 12, 0, 65))
    mic_shadow.paste(dark_fill, (offset_x, offset_y + max(3, int(s * 0.008))), alpha_mask)
    mic_shadow = mic_shadow.filter(ImageFilter.GaussianBlur(radius=max(2, int(s * 0.010))))
    canvas = Image.alpha_composite(canvas, mic_shadow)

    white_mic = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    white_fill = Image.new("RGBA", (emblem_box, emblem_box), (255, 255, 255, 250))
    white_mic.paste(white_fill, (offset_x, offset_y), alpha_mask)
    canvas = Image.alpha_composite(canvas, white_mic)

    return canvas if canvas.size == (size, size) else canvas.resize((size, size), Image.Resampling.LANCZOS)


def main(out_icns: str, ios_png: Optional[str] = None) -> None:
    root_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    svg_path = os.path.join(root_dir, "Resources", "AppIconMic.svg")

    iconset = out_icns.replace(".icns", ".iconset")
    os.makedirs(iconset, exist_ok=True)
    sizes = [
        (16, "icon_16x16.png"),
        (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"),
        (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"),
        (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"),
        (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"),
        (1024, "icon_512x512@2x.png"),
    ]
    master = draw_icon(1024, svg_path, for_ios=False)
    for sz, fname in sizes:
        img = master if sz == 1024 else master.resize((sz, sz), Image.Resampling.LANCZOS)
        img.save(os.path.join(iconset, fname))

    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out_icns], check=True)

    if ios_png:
        ios_img = draw_icon(1024, svg_path, for_ios=True).convert("RGB")
        ios_img.save(ios_png, format="PNG")


if __name__ == "__main__":
    out = sys.argv[1]
    ios = sys.argv[2] if len(sys.argv) > 2 else None
    main(out, ios)
