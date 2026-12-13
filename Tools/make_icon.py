#!/usr/bin/env python3
"""生成 1024x1024 的应用图标：深色圆角方块 + 五根律动柱。"""
from PIL import Image, ImageDraw, ImageFilter

S = 2048
OUT = 1024
INSET = 190
EXPONENT = 4.2


def squircle_mask(size, inset, exponent):
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    half = (size - inset * 2) / 2.0
    center = size / 2.0
    for y in range(size):
        dy = abs((y + 0.5 - center) / half)
        if dy > 1.0:
            continue
        dx = half * (1.0 - dy ** exponent) ** (1.0 / exponent)
        draw.line([(center - dx, y), (center + dx, y)], fill=255)
    return mask


def vertical_gradient(size, top, bottom):
    grad = Image.new("RGB", (1, size))
    for y in range(size):
        t = y / (size - 1)
        grad.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return grad.resize((size, size))


mask = squircle_mask(S, INSET, EXPONENT)
body = vertical_gradient(S, (27, 28, 34), (6, 6, 9)).convert("RGBA")
body.putalpha(mask)

shadow_mask = mask.filter(ImageFilter.GaussianBlur(38))
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shadow.paste(Image.new("RGBA", (S, S), (0, 0, 0, 130)), (0, 26), shadow_mask)

canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
canvas.alpha_composite(shadow)
canvas.alpha_composite(body)

highlight = Image.new("RGBA", (S, S), (0, 0, 0, 0))
hdraw = ImageDraw.Draw(highlight)
hdraw.rounded_rectangle(
    (INSET + 7, INSET + 7, S - INSET - 7, S - INSET - 7),
    radius=int(0.42 * (S - INSET * 2)),
    outline=(255, 255, 255, 26),
    width=6,
)
canvas.alpha_composite(highlight)

draw = ImageDraw.Draw(canvas)
weights = [0.42, 0.72, 1.0, 0.78, 0.50]
bar_w = 92
gap = 54
total = bar_w * len(weights) + gap * (len(weights) - 1)
max_h = 560
center_x = S / 2
center_y = S / 2 + 20
left = center_x - total / 2

for i, weight in enumerate(weights):
    height = max(bar_w, max_h * weight)
    x0 = left + i * (bar_w + gap)
    y0 = center_y - height / 2
    color = (255, 92, 110, 255) if i == 2 else (255, 255, 255, 240)
    draw.rounded_rectangle((x0, y0, x0 + bar_w, y0 + height), radius=bar_w / 2, fill=color)

icon = canvas.resize((OUT, OUT), Image.LANCZOS)
icon.save("Resources/icon-1024.png")
print("saved Resources/icon-1024.png")
