"""Copies Stash's tab icons, wordmark and app icon out of the Android app into App/Resources/Assets.xcassets.

    python scripts/import_android_art.py <path to the Android repo>      (needs Pillow)

The tab icons are Iconsax, "Broken" style, from iconsax-react 0.0.8 (MIT): App/Resources/Notices.txt carries its licence.
"""
import json, pathlib, re, shutil, sys
import xml.etree.ElementTree as ET
from PIL import Image

android = pathlib.Path(sys.argv[1]); cat = pathlib.Path(__file__).parent.parent / "App/Resources/Assets.xcassets"
INFO = {"author": "xcode", "version": 1}
def put(d, contents): d.mkdir(parents=True, exist_ok=True); (d / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", newline="\n")
def svg_set(name, svg):
    d = cat / f"{name}.imageset"
    put(d, {"images": [{"filename": f"{name}.svg", "idiom": "universal"}], "info": INFO,
            "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}})
    (d / f"{name}.svg").write_text(svg, newline="\n")

put(cat, {"info": INFO})
src = (android / "core/ui/src/main/kotlin/com/stash/core/ui/icons/StashNavIcons.kt").read_text(encoding="utf-8")
for name, body in re.findall(r'brokenIcon\(\s*"(\w+)",(.*?)\n\s*\)\n', src, re.S):
    paths = "".join(f'<path d="{d}"/>' for d in re.findall(r'"([^"]+)"', body))
    svg_set(f"Tab{name}", f'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#000" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">{paths}</svg>\n')
NS = "{http://schemas.android.com/apk/res/android}"
root = ET.parse(android / "core/ui/src/main/res/drawable/wordmark_stash.xml").getroot()
glyphs = "".join(f'<g transform="translate({g.get(NS+"translateX")} {g.get(NS+"translateY")}) scale(1 -1)"><path d="{g.find("group/path").get(NS+"pathData")}"/></g>' for g in root.findall("group"))
svg_set("Wordmark", f'<svg xmlns="http://www.w3.org/2000/svg" width="300" height="100.4" viewBox="0 0 3945 1320" fill="#000">{glyphs}</svg>\n')
# The launcher icon: Android shows the middle 72 of the 108-unit foreground over #111111. iOS rounds the corners itself.
fg = Image.open(android / "app/src/main/res/drawable/ic_launcher_foreground.png").convert("RGBA"); m = fg.width * 18 // 108
icon = Image.new("RGB", (1024, 1024), "#111111"); art = fg.crop((m, m, fg.width - m, fg.height - m)).resize((1024, 1024), Image.LANCZOS); icon.paste(art, (0, 0), art)
d = cat / "AppIcon.appiconset"; put(d, {"images": [{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}], "info": INFO}); icon.save(d / "icon.png")
print(sorted(p.name for p in cat.iterdir()))
