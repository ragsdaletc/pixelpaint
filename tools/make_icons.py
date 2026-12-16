"""Draws the PixelPaint app icon candidates as 32x32 pixel art.

Usage: python tools/make_icons.py
Writes docs/icons/candidate-{a,b,c}.png (1024x1024, opaque, nearest-neighbour
upscale), docs/icons/candidates.png (labelled preview) and
Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png (candidate A).
"""
import math
import os
from PIL import Image, ImageDraw, ImageFont

N = 32
SCALE = 32
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def hexc(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) + (255,)


def canvas(bg_rows):
    """Background of horizontal bands (list of colors top to bottom)."""
    im = Image.new("RGBA", (N, N))
    px = im.load()
    for y in range(N):
        c = bg_rows[min(len(bg_rows) - 1, y * len(bg_rows) // N)]
        for x in range(N):
            # light checker dither on band edges for texture
            px[x, y] = c
    return im


def dither_bg(im, c1, c2, y0, y1):
    px = im.load()
    for y in range(y0, y1):
        for x in range(N):
            if (x + y) % 2 == 0:
                px[x, y] = c2
            else:
                px[x, y] = c1


def poly(im, pts, color):
    ImageDraw.Draw(im).polygon(pts, fill=color)


def line(im, pts, color):
    ImageDraw.Draw(im).line(pts, fill=color, width=1)


def finish(im):
    return im.convert("RGB").resize((N * SCALE, N * SCALE), Image.NEAREST)


# ---------------------------------------------------------------- A
def candidate_a():
    bg = [hexc(c) for c in ("#1d2340", "#232b4d", "#2a3358", "#323c63")]
    im = canvas(bg)
    # dithered band between background bands
    dither_bg(im, bg[0], bg[1], 7, 9)
    dither_bg(im, bg[1], bg[2], 15, 17)
    dither_bg(im, bg[2], bg[3], 23, 25)
    top, left, right = hexc("#f4d58d"), hexc("#d9923b"), hexc("#8f4a2b")
    top_hi, left_lo, right_lo = hexc("#fff0c2"), hexc("#b87530"), hexc("#6b3422")
    outline = hexc("#14172b")
    # isometric cube, centre x=15.5, spans y 8..27
    cx = 15
    T = (cx, 8); R1 = (cx + 9, 13); R2 = (cx + 9, 23); B = (cx, 27)
    L2 = (cx - 9, 23); L1 = (cx - 9, 13); C = (cx, 18)
    poly(im, [T, R1, C, L1], top)
    poly(im, [L1, C, B, L2], left)
    poly(im, [C, R1, R2, B], right)
    # ramp shading steps (dithered stripes) on left and right faces
    px = im.load()
    for y in range(N):
        for x in range(N):
            if px[x, y] == left and (x + y) % 2 == 0 and y > 21:
                px[x, y] = left_lo
            if px[x, y] == right and (x + y) % 2 == 0 and y > 19:
                px[x, y] = right_lo
            if px[x, y] == top and x < cx - 1 and y < 13 and (x + y) % 2 == 0:
                px[x, y] = top_hi
    # outline edges
    for a, b in ((T, R1), (R1, R2), (R2, B), (B, L2), (L2, L1), (L1, T)):
        line(im, [a, b], outline)
    for a, b in ((L1, C), (C, R1), (C, B)):
        line(im, [a, b], outline)
    # fresh paint stripe on top face (teal), being painted by brush
    paint, paint_hi = hexc("#3ed6b5"), hexc("#a6f5e0")
    for (x, y) in [(11, 12), (12, 12), (13, 12), (14, 12), (15, 11), (16, 11),
                   (17, 11), (12, 13), (13, 13), (14, 13), (15, 12), (16, 12)]:
        px[x, y] = paint
    for (x, y) in [(12, 12), (14, 12), (16, 11)]:
        px[x, y] = paint_hi
    # brush: tip at (17.5, 13.5), body heads up-right (u along axis, v across)
    handle, handle_hi, handle_lo = hexc("#e8e2d4"), hexc("#ffffff"), hexc("#b9b2a3")
    ferrule, ferrule_lo = hexc("#9aa5b8"), hexc("#6a768d")
    bristle = hexc("#3ed6b5")
    cells = {}
    for y in range(N):
        for x in range(N):
            u = ((x + 0.5 - 17.5) + (13.5 - (y + 0.5))) / math.sqrt(2)
            v = ((x + 0.5 - 17.5) - (13.5 - (y + 0.5))) / math.sqrt(2)
            if u < 0 or u > 22:
                continue
            half = 2.4 if u >= 3 else 1.0 + 1.4 * (u / 3)
            if abs(v) > half:
                continue
            if u < 3.5:
                col = bristle
            elif u < 7.5:
                col = ferrule if v < 0.3 else ferrule_lo
            else:
                col = handle_hi if v < -1.2 else (handle_lo if v > 1.4 else handle)
            cells[(x, y)] = col
    for (x, y), col in cells.items():
        px[x, y] = col
    for y in range(N):
        for x in range(N):
            if (x, y) in cells:
                continue
            for ox, oy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                if (x + ox, y + oy) in cells:
                    px[x, y] = outline
                    break
    return finish(im)


# ---------------------------------------------------------------- B
def candidate_b():
    bg = hexc("#2b1f3d")
    im = Image.new("RGBA", (N, N), bg)
    px = im.load()
    for y in range(N):
        for x in range(N):
            if (x + y) % 2 == 0 and y > 22:
                px[x, y] = hexc("#33264a")
    ramp = [hexc(c) for c in ("#2a2a5c", "#3f4a96", "#4f7fd0", "#7fc4e8", "#d6f4f2")]
    outline = hexc("#120c1f")
    cx, cy, r = 15.5, 13.0, 10.5
    light = (-0.5, -0.6, 0.62)
    ln = math.sqrt(sum(v * v for v in light))
    light = tuple(v / ln for v in light)
    rings = 4
    for y in range(N):
        for x in range(N):
            dx, dy = x + 0.5 - 16, y + 0.5 - cy
            d = math.hypot(dx, dy)
            if d > r:
                continue
            z = math.sqrt(max(0.0, 1 - (d / r) ** 2))
            nx, ny, nz = dx / r, dy / r, z
            # low-poly: snap normal to facets (rings by radius, sectors by angle)
            ring = min(rings - 1, int(d / r * rings))
            ang = math.atan2(dy, dx)
            sectors = 6 + ring * 2
            sec = math.floor((ang + math.pi) / (2 * math.pi) * sectors)
            ang_c = -math.pi + (sec + 0.5) * 2 * math.pi / sectors
            rr = (ring + 0.5) / rings
            fnx = rr * math.cos(ang_c)
            fny = rr * math.sin(ang_c)
            fnz = math.sqrt(max(0.0, 1 - rr * rr))
            lam = fnx * light[0] + fny * light[1] + fnz * light[2]
            idx = int(max(0.0, min(0.999, (lam + 0.15) / 1.1)) * len(ramp))
            px[x, y] = ramp[idx]
    # outline: pixels outside the disc touching it
    base = im.copy().load()
    for y in range(N):
        for x in range(N):
            dx, dy = x + 0.5 - 16, y + 0.5 - cy
            if math.hypot(dx, dy) <= r:
                continue
            for ox, oy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                nx_, ny_ = x + ox, y + oy
                if 0 <= nx_ < N and 0 <= ny_ < N:
                    ddx, ddy = nx_ + 0.5 - 16, ny_ + 0.5 - cy
                    if math.hypot(ddx, ddy) <= r:
                        px[x, y] = outline
                        break
    # specular glint
    px[11, 7] = hexc("#ffffff"); px[12, 7] = hexc("#ffffff"); px[11, 8] = hexc("#ffffff")
    # palette ramp strip along the bottom
    sw = 5
    x0 = (N - sw * len(ramp)) // 2 + 0
    y0, y1 = 26, 29
    for x in range(x0 - 1, x0 + sw * len(ramp) + 1):
        for y in range(y0 - 1, y1 + 1):
            px[x, y] = outline
    for i, c in enumerate(ramp):
        for x in range(x0 + i * sw, x0 + (i + 1) * sw):
            for y in range(y0, y1):
                px[x, y] = c
    return finish(im)


# ---------------------------------------------------------------- C
def candidate_c():
    paper, grid, grid2 = hexc("#f3ead7"), hexc("#7fb7a8"), hexc("#4f8f86")
    im = Image.new("RGBA", (N, N), paper)
    px = im.load()
    # UV grid: lines every 8 px, minor every 4
    for y in range(N):
        for x in range(N):
            if x % 8 == 0 or y % 8 == 0:
                px[x, y] = grid2
            elif x % 4 == 0 or y % 4 == 0:
                if (x + y) % 2 == 0:
                    px[x, y] = grid
    # a few filled UV texels in a ramp
    ramp = [hexc(c) for c in ("#f6b756", "#e9822f", "#c4512b")]
    for i, (tx, ty) in enumerate(((8, 16), (12, 16), (8, 20))):
        for y in range(ty + 1, ty + 4):
            for x in range(tx + 1, tx + 4):
                px[x, y] = ramp[i]
    outline = hexc("#2a2430")
    wood, wood_hi, wood_lo = hexc("#f0b968"), hexc("#ffd990"), hexc("#c98a3f")
    lead = hexc("#2a2430")
    body, body_hi, body_lo = hexc("#e4524a"), hexc("#ff8a7a"), hexc("#a8322f")
    metal, metal_lo = hexc("#c9ced8"), hexc("#8a92a3")
    # pencil along diagonal; tip at (9,22) pointing down-left, body up-right
    # build in rotated coordinates: u along axis (towards upper right), v across
    for y in range(N):
        for x in range(N):
            u = ((x + 0.5 - 9.5) + (22.5 - (y + 0.5))) / math.sqrt(2)
            v = ((x + 0.5 - 9.5) - (22.5 - (y + 0.5))) / math.sqrt(2)
            if u < 0 or u > 31:
                continue
            half = 4.2
            if u < 7:
                half = 4.2 * (u / 7)
            if abs(v) > half:
                continue
            if u < 2.6:
                col = lead
            elif u < 7:
                col = wood_hi if v < -1.5 else (wood_lo if v > 1.8 else wood)
            elif u < 9:
                col = metal if v < 0 else metal_lo
            elif u < 10:
                col = outline
            elif u < 24:
                col = body_hi if v < -2.0 else (body_lo if v > 2.2 else body)
            elif u < 26:
                col = metal if v < 0 else metal_lo
            else:
                col = body_lo if v > 0 else body
            px[x, y] = col
    # outline pass around the pencil
    snap = im.copy().load()
    pen = set()
    for y in range(N):
        for x in range(N):
            u = ((x + 0.5 - 9.5) + (22.5 - (y + 0.5))) / math.sqrt(2)
            v = ((x + 0.5 - 9.5) - (22.5 - (y + 0.5))) / math.sqrt(2)
            half = 4.2 if u >= 7 else 4.2 * max(u, 0) / 7
            if 0 <= u <= 31 and abs(v) <= half:
                pen.add((x, y))
    for y in range(N):
        for x in range(N):
            if (x, y) in pen:
                continue
            for ox, oy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                if (x + ox, y + oy) in pen:
                    px[x, y] = outline
                    break
    return finish(im)


def preview(imgs):
    pad, size = 24, 256
    font = None
    for name in ("arialbd.ttf", "DejaVuSans-Bold.ttf", "arial.ttf"):
        try:
            font = ImageFont.truetype(name, 28)
            break
        except OSError:
            pass
    out = Image.new("RGB", (pad + (size + pad) * 3, pad + size + 56), (24, 24, 28))
    d = ImageDraw.Draw(out)
    for i, (label, im) in enumerate(zip("ABC", imgs)):
        x = pad + i * (size + pad)
        out.paste(im.resize((size, size), Image.NEAREST), (x, pad))
        d.text((x + size // 2 - 8, pad + size + 8), label, fill=(240, 240, 240), font=font)
    return out


def main():
    imgs = [candidate_a(), candidate_b(), candidate_c()]
    os.makedirs(os.path.join(ROOT, "docs", "icons"), exist_ok=True)
    for name, im in zip("abc", imgs):
        im.save(os.path.join(ROOT, "docs", "icons", "candidate-%s.png" % name))
    preview(imgs).save(os.path.join(ROOT, "docs", "icons", "candidates.png"))
    icon_dir = os.path.join(ROOT, "Resources", "Assets.xcassets", "AppIcon.appiconset")
    os.makedirs(icon_dir, exist_ok=True)
    imgs[0].save(os.path.join(icon_dir, "AppIcon.png"))


if __name__ == "__main__":
    main()
