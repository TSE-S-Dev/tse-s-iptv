#!/usr/bin/env python3
"""Builds the TSE-S IPTV icon set from one parametric master.

Writes the two-layer SVG master (back = light blue, front = the navy "TSE-S" wordmark) into design/icon/, then renders every asset Xcode needs with
rsvg-convert:

  - tvOS "App Icon & Top Shelf Image" brand assets: 400x240 @1x/@2x three-layer stack,
    1280x768 App Store stack, Top Shelf 1920x720 and Top Shelf Wide 2320x720 (@1x/@2x)
  - TSE-S Dock's macOS AppIcon (16 to 1024 px)
  - The iPhone, iPad and Mac (Catalyst) app's AppIcon: a full-bleed 1024 px iOS icon, which the system
    masks, plus the Mac sizes drawn with the Mac's rounded square and margin
  - A "Logo" image in both apps' asset catalogs, shown inside the app

Usage:  python3 design/make_icons.py      (needs rsvg-convert: brew install librsvg)
"""
import json
import os
import random
import shutil
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DESIGN = os.path.join(ROOT, "design", "icon")
TV_ASSETS = os.path.join(ROOT, "apps", "TSE-S-IPTV", "Resources", "Assets.xcassets")
DOCK_ASSETS = os.path.join(ROOT, "apps", "TSE-S-Dock", "Resources", "Assets.xcassets")
MOBILE_ASSETS = os.path.join(ROOT, "apps", "TSE-S-IPTV-Mobile", "Resources", "Assets.xcassets")

SKY, NAVY, WHITE = "#9AD7FA", "#0E2A47", "#FFFFFF"   # light blue background, navy wordmark
FONT = "Avenir Next"   # weight 800 = Avenir Next Heavy (macOS); the PNGs are committed, so only this script needs it
W, H = 1280, 768  # master canvas (App Store icon size); the 400x240 icon is the same drawing scaled
INFO = {"author": "xcode", "version": 1}


def svg(w, h, body, defs=""):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">'
            "<defs>%s</defs>%s</svg>" % (w, h, w, h, defs, body))


def background(w, h):
    return "", '<rect width="%d" height="%d" fill="%s"/>' % (w, h, SKY)


def wordmark(cx, cy, size, text="TSE-S"):
    """'TSE-S' in heavy navy letters with a soft shadow, centred on (cx, cy)."""
    defs = ('<filter id="shadow" x="-10%%" y="-20%%" width="120%%" height="160%%"><feDropShadow dx="0" dy="%.1f" '
            'stdDeviation="%.1f" flood-color="#0B3A66" flood-opacity="0.28"/></filter>' % (size / 30, size / 25))
    body = ('<text x="%.1f" y="%.1f" dy="0.35em" text-anchor="middle" font-family="%s" font-weight="800" font-size="%.1f" '
            'letter-spacing="%.1f" fill="%s" filter="url(#shadow)">%s</text>' % (cx, cy, FONT, size, -size / 75, NAVY, text))
    return defs, body


def layers(w, h, scale=1.0):
    """tvOS parallax: the blue at the back, the wordmark in front."""
    return {"Back": background(w, h), "Front": wordmark(w / 2, h / 2, 330 * scale)}


def render(svg_text, out_png, w, h):
    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    tmp = out_png + ".svg"
    with open(tmp, "w") as fh:
        fh.write(svg_text)
    subprocess.run(["rsvg-convert", "-w", str(w), "-h", str(h), "-o", out_png, tmp], check=True)
    os.remove(tmp)


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        json.dump(obj, fh, indent=2)


def imagestack(folder, pixel_sizes):
    """pixel_sizes: [(scale, w, h)]"""
    write_json(os.path.join(folder, "Contents.json"),
               {"info": INFO, "layers": [{"filename": "%s.imagestacklayer" % n} for n in ("Front", "Back")]})
    for name, (defs, body) in layers(W, H).items():
        layer = os.path.join(folder, "%s.imagestacklayer" % name)
        write_json(os.path.join(layer, "Contents.json"), {"info": INFO})
        images = []
        for scale, w, h in pixel_sizes:
            fname = "%s-%s.png" % (name.lower(), scale)
            render(svg(W, H, body, defs), os.path.join(layer, "Content.imageset", fname), w, h)
            images.append({"filename": fname, "idiom": "tv", "scale": scale})
        write_json(os.path.join(layer, "Content.imageset", "Contents.json"), {"images": images, "info": INFO})


def top_shelf(w, h):
    defs, body = background(w, h)
    wd, wb = wordmark(w / 2, h * 0.43, 230)
    tagline = ('<text x="%.0f" y="%.0f" text-anchor="middle" font-family="%s" font-weight="500" font-size="58" fill="%s" '
               'fill-opacity="0.8">Your channels, set free.</text>' % (w / 2, h * 0.43 + 175, FONT, NAVY))
    return svg(w, h, body + wb + tagline, defs + wd)


def build_tv():
    brand = os.path.join(TV_ASSETS, "App Icon & Top Shelf Image.brandassets")
    shutil.rmtree(brand, ignore_errors=True)
    write_json(os.path.join(TV_ASSETS, "Contents.json"), {"info": INFO})
    write_json(os.path.join(TV_ASSETS, "AccentColor.colorset", "Contents.json"), {
        "colors": [{"idiom": "universal", "color": {"color-space": "srgb", "components":
                                                    {"red": "0.078", "green": "0.839", "blue": "0.761", "alpha": "1.000"}}}],
        "info": INFO})
    write_json(os.path.join(brand, "Contents.json"), {"info": INFO, "assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ]})
    imagestack(os.path.join(brand, "App Icon.imagestack"), [("1x", 400, 240), ("2x", 800, 480)])
    imagestack(os.path.join(brand, "App Icon - App Store.imagestack"), [("1x", 1280, 768)])
    for name, (w, h) in (("Top Shelf Image", (1920, 720)), ("Top Shelf Image Wide", (2320, 720))):
        folder = os.path.join(brand, "%s.imageset" % name)
        images = []
        for scale, mult in (("1x", 1), ("2x", 2)):
            fname = "%s-%s.png" % (name.lower().replace(" ", "-"), scale)
            render(top_shelf(w, h), os.path.join(folder, fname), w * mult, h * mult)
            images.append({"filename": fname, "idiom": "tv", "scale": scale})
        write_json(os.path.join(folder, "Contents.json"), {"images": images, "info": INFO})


def mac_icon_svg():
    """The Mac's rounded square with its margin and a soft shadow underneath."""
    s = 1024
    _, body = background(s, s)
    wd, wb = wordmark(s / 2, s / 2, 230)
    clip = ('<clipPath id="r"><rect x="100" y="100" width="824" height="824" rx="185"/></clipPath>'
            '<filter id="drop" x="-10%" y="-10%" width="120%" height="125%"><feDropShadow dx="0" dy="12" stdDeviation="14" '
            'flood-color="#000" flood-opacity="0.25"/></filter>')
    return svg(s, s, '<rect x="100" y="100" width="824" height="824" rx="185" fill="%s" filter="url(#drop)"/>'
                     '<g clip-path="url(#r)">%s%s</g>' % (SKY, body, wb), wd + clip)


def build_dock():
    folder = os.path.join(DOCK_ASSETS, "AppIcon.appiconset")
    shutil.rmtree(folder, ignore_errors=True)
    write_json(os.path.join(DOCK_ASSETS, "Contents.json"), {"info": INFO})
    images = []
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = pt * scale
            fname = "icon_%dx%d%s.png" % (pt, pt, "@2x" if scale == 2 else "")
            render(mac_icon_svg(), os.path.join(folder, fname), px, px)
            images.append({"filename": fname, "idiom": "mac", "scale": "%dx" % scale, "size": "%dx%d" % (pt, pt)})
    write_json(os.path.join(folder, "Contents.json"), {"images": images, "info": INFO})


def ios_icon_svg():
    """Full bleed, no rounding: iOS and iPadOS apply their own mask."""
    s = 1024
    _, body = background(s, s)
    wd, wb = wordmark(s / 2, s / 2, 300)
    return svg(s, s, body + wb, wd)


def logo_svg():
    """The logo inside the app (welcome screen, Home, About): the icon with rounded corners."""
    s = 1024
    _, body = background(s, s)
    wd, wb = wordmark(s / 2, s / 2, 300)
    clip = '<clipPath id="r"><rect width="1024" height="1024" rx="230"/></clipPath>'
    return svg(s, s, '<g clip-path="url(#r)">%s%s</g>' % (body, wb), wd + clip)


def build_logo():
    """A 'Logo' image in both apps' asset catalogs, for `AppLogo` in SwiftUI."""
    for assets in (TV_ASSETS, MOBILE_ASSETS):
        folder = os.path.join(assets, "Logo.imageset")
        shutil.rmtree(folder, ignore_errors=True)
        images = []
        for scale, px in (("1x", 256), ("2x", 512), ("3x", 768)):
            fname = "logo-%s.png" % scale
            render(logo_svg(), os.path.join(folder, fname), px, px)
            images.append({"filename": fname, "idiom": "universal", "scale": scale})
        write_json(os.path.join(folder, "Contents.json"), {"images": images, "info": INFO})


def build_mobile():
    folder = os.path.join(MOBILE_ASSETS, "AppIcon.appiconset")
    shutil.rmtree(folder, ignore_errors=True)
    write_json(os.path.join(MOBILE_ASSETS, "Contents.json"), {"info": INFO})
    render(ios_icon_svg(), os.path.join(folder, "icon-ios-1024.png"), 1024, 1024)
    images = [{"filename": "icon-ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = pt * scale
            fname = "icon_mac_%dx%d%s.png" % (pt, pt, "@2x" if scale == 2 else "")
            render(mac_icon_svg(), os.path.join(folder, fname), px, px)
            images.append({"filename": fname, "idiom": "mac", "scale": "%dx" % scale, "size": "%dx%d" % (pt, pt)})
    write_json(os.path.join(folder, "Contents.json"), {"images": images, "info": INFO})
    # The same accent colour as the Apple TV app.
    accent = os.path.join(MOBILE_ASSETS, "AccentColor.colorset")
    shutil.rmtree(accent, ignore_errors=True)
    shutil.copytree(os.path.join(TV_ASSETS, "AccentColor.colorset"), accent)


def write_masters():
    os.makedirs(DESIGN, exist_ok=True)
    all_defs, all_body = "", ""
    for name, (defs, body) in layers(W, H).items():
        with open(os.path.join(DESIGN, "layer-%s.svg" % name.lower()), "w") as fh:
            fh.write(svg(W, H, body, defs))
        all_defs += defs
        all_body += '<g id="%s">%s</g>' % (name.lower(), body)
    with open(os.path.join(DESIGN, "icon-master.svg"), "w") as fh:
        fh.write(svg(W, H, all_body, all_defs))
    render(svg(W, H, all_body, all_defs), os.path.join(DESIGN, "icon-preview.png"), 1280, 768)
    with open(os.path.join(DESIGN, "top-shelf.svg"), "w") as fh:
        fh.write(top_shelf(1920, 720))


if __name__ == "__main__":
    write_masters()
    build_tv()
    build_dock()
    build_mobile()
    build_logo()
    print("Icons written to design/icon, %s, %s and %s" % tuple(os.path.relpath(p, ROOT) for p in (TV_ASSETS, DOCK_ASSETS, MOBILE_ASSETS)))
