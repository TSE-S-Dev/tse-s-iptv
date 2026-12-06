"""Artwork for the test catalogue: film and series posters, backdrops and channel logos.

Made by FFmpeg (gradients and DejaVu text), so, like the rest of the test media, it is free to use.
`python3 -m server.art /media` writes JPEGs into /media/art; the server links them only once they exist.
Set FORCE=1 to remake them.
"""
import os
import subprocess
import sys

from server import catalog as cat

FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
FONT_LIGHT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"

# Two-colour gradients that read well behind white text.
PALETTES = [
    ("0x3a1c71", "0xd76d77"), ("0x0f2027", "0x2c99a8"), ("0x42275a", "0x734b6d"), ("0x1d2b64", "0x6a5acd"),
    ("0x134e5e", "0x71b280"), ("0x8e2de2", "0x4a00e0"), ("0xcb356b", "0xbd3f32"), ("0x232526", "0x5b6b7c"),
    ("0x00467f", "0x3fa7c4"), ("0x614385", "0x516395"), ("0xb24592", "0xf15f79"), ("0x16222a", "0x3a6073"),
]


def art_name(kind, ident):
    return "%s_%s.jpg" % (kind, ident)


def esc(text):
    """Escapes text for an FFmpeg drawtext filter inside a filtergraph."""
    for a, b in (("\\", "\\\\\\\\"), (":", "\\\\:"), ("'", "’"), ("%", "\\\\%"), (",", "\\,")):
        text = text.replace(a, b)
    return text


def wrap(text, width):
    lines, line = [], ""
    for word in text.split():
        if line and len(line) + 1 + len(word) > width:
            lines.append(line)
            line = word
        else:
            line = (line + " " + word).strip()
    lines.append(line)
    return lines


def draw(text, size, y, font=FONT, colour="white", x="(w-text_w)/2", shadow=True):
    f = "drawtext=fontfile=%s:text=%s:fontsize=%d:fontcolor=%s:x=%s:y=%s" % (font, esc(text), size, colour, x, y)
    if shadow:
        f += ":shadowcolor=black@0.45:shadowx=0:shadowy=3"
    return f


def render(out, w, h, palette, layers, force):
    if os.path.exists(out) and os.path.getsize(out) > 0 and not force:
        return False
    c0, c1 = palette
    src = "gradients=s=%dx%d:c0=%s:c1=%s:x0=0:y0=0:x1=%d:y1=%d:nb_colors=2:speed=0" % (w, h, c0, c1, w, h)
    # A soft vignette and a fine grain make the flat gradient look less synthetic.
    vf = ",".join(["vignette=PI/5", "noise=alls=6:allf=t"] + layers)
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-nostdin", "-f", "lavfi", "-i", src,
           "-vf", vf, "-frames:v", "1", "-q:v", "3", out]
    subprocess.run(cmd, check=True)
    return True


def fit(text, width_px, max_size, max_lines, chars_per_line):
    """Wraps text and picks a font size so the longest line fits (DejaVu Sans Bold is about 0.64 em per character)."""
    lines = wrap(text, chars_per_line)[:max_lines]
    size = min(max_size, int(width_px / (0.64 * max(len(x) for x in lines))))
    return lines, size


def poster_layers(title, kicker, footer, w, h):
    lines, size = fit(title, w - 80, 74, 4, 12)
    line_h = int(size * 1.18)
    top = int(h * 0.42) - (len(lines) * line_h) // 2
    # Text stays in the top three-quarters: apps often lay the title over the bottom of a poster.
    layers = ["drawbox=x=48:y=64:w=%d:h=4:color=white@0.85:t=fill" % 72,
              draw(kicker.upper(), 26, 88, font=FONT_LIGHT, colour="white@0.85", x="48", shadow=False),
              draw(footer, 24, 128, font=FONT_LIGHT, colour="white@0.65", x="48", shadow=False)]
    layers += [draw(line, size, top + i * line_h) for i, line in enumerate(lines)]
    return layers


def backdrop_layers(title, footer, w, h):
    lines = wrap(title, 24)[:2]
    layers = [draw(line, 72, int(h * 0.58) + i * 86, x="80") for i, line in enumerate(lines)]
    layers.append(draw(footer, 30, int(h * 0.58) + len(lines) * 86 + 12, font=FONT_LIGHT,
                       colour="white@0.8", x="80", shadow=False))
    return layers


def logo_layers(name, num, w, h):
    lines, size = fit(name, w - 60, 46, 3, 14)
    size = min(size, int((h - 90) / (len(lines) * 1.2)))  # keep clear of the channel number
    line_h = int(size * 1.2)
    top = (h - len(lines) * line_h) // 2 + 6
    layers = [draw(str(num), 26, 22, font=FONT_LIGHT, colour="white@0.7", x="26", shadow=False)]
    layers += [draw(line, size, top + i * line_h) for i, line in enumerate(lines)]
    return layers


CODEC = {"h264": "H.264", "hevc": "HEVC", "mpeg2video": "MPEG-2", "vp9": "VP9", "av1": "AV1",
         "aac": "AAC", "ac3": "AC-3", "eac3": "E-AC-3"}


def build(media_dir, force=False):
    out_dir = os.path.join(media_dir, "art")
    os.makedirs(out_dir, exist_ok=True)
    made = 0
    cats = {c["category_id"]: c["category_name"] for c in cat.VOD_CATEGORIES}
    for i, f in enumerate(cat.FILMS):
        pal = PALETTES[i % len(PALETTES)]
        footer = "%s  ·  %s  ·  %s" % (CODEC.get(f["video"], f["video"]), CODEC.get(f["audio"], f["audio"]), f["ext"].upper())
        made += render(os.path.join(out_dir, art_name("poster", f["stream_id"])), 600, 900, pal,
                       poster_layers(f["name"], cats.get(f["category_id"], "Film"), footer, 600, 900), force)
        made += render(os.path.join(out_dir, art_name("backdrop", f["stream_id"])), 1280, 720, pal,
                       backdrop_layers(f["name"], footer, 1280, 720), force)
    for j, s in enumerate(cat.SERIES):
        pal = PALETTES[(len(cat.FILMS) + j) % len(PALETTES)]
        seasons = len(s["seasons"])
        footer = "%d season%s" % (seasons, "" if seasons == 1 else "s")
        made += render(os.path.join(out_dir, art_name("cover", s["series_id"])), 600, 900, pal,
                       poster_layers(s["name"], "Series", footer, 600, 900), force)
        made += render(os.path.join(out_dir, art_name("backdrop", s["series_id"])), 1280, 720, pal,
                       backdrop_layers(s["name"], footer, 1280, 720), force)
    for k, c in enumerate(cat.LIVE_CHANNELS):
        pal = PALETTES[(k * 5 + 3) % len(PALETTES)]
        made += render(os.path.join(out_dir, art_name("logo", c["stream_id"])), 400, 225, pal,
                       logo_layers(c["name"], c["num"], 400, 225), force)
    print("  artwork: %d made in %s" % (made, out_dir))


if __name__ == "__main__":
    build(sys.argv[1] if len(sys.argv) > 1 else "/media", force=os.environ.get("FORCE") == "1")
