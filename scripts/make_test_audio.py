"""Makes the audio the tests and screenshots use: quiet tones with invented names and drawn covers.

    python scripts/make_test_audio.py      (needs ffmpeg and Pillow)
"""
import pathlib, subprocess, tempfile
from PIL import Image, ImageDraw, ImageFilter

here = pathlib.Path(__file__).parent.parent
tests, demo = here / "Tests/Fixtures", here / "scripts/demo"
for d in (tests, demo): d.mkdir(parents=True, exist_ok=True)
tmp = pathlib.Path(tempfile.mkdtemp())

def cover(name, ground, shape, kind):
    im = Image.new("RGB", (400, 400), ground); d = ImageDraw.Draw(im)
    if kind == "disc": d.ellipse((90, 90, 310, 310), fill=shape)
    elif kind == "bars": [d.rectangle((40 + i * 56, 360 - h, 76 + i * 56, 360), fill=shape) for i, h in enumerate((120, 220, 300, 180, 260, 90))]
    elif kind == "hill": d.polygon([(0, 400), (0, 260), (150, 140), (260, 240), (340, 180), (400, 250), (400, 400)], fill=shape)
    else: [d.ellipse((200 - r, 200 - r, 200 + r, 200 + r), outline=shape, width=12) for r in (50, 90, 130, 170)]
    p = tmp / f"{name}.jpg"; im.filter(ImageFilter.GaussianBlur(1)).save(p, quality=85); return p

def make(out, seconds, tone, codec, tags=None, art=None):
    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", f"sine=frequency={tone}:duration={seconds}:sample_rate={codec[-1]},volume=0.2"]
    if art: cmd += ["-i", str(art), "-map", "0:a", "-map", "1:v", "-c:v", "copy", "-disposition:v", "attached_pic"]
    for k, v in (tags or {}).items(): cmd += ["-metadata", f"{k}={v}"]
    subprocess.run(cmd + codec[:-1] + [str(out)], check=True)

FLAC, ALAC = ["-c:a", "flac", "-sample_fmt", "s16", 44100], ["-c:a", "alac", "-sample_fmt", "s16p", 44100]
MP3, SMALL, WAV = ["-c:a", "libmp3lame", "-b:a", "64k", "-id3v2_version", "3", 44100], ["-c:a", "libmp3lame", "-b:a", "16k", "-id3v2_version", "3", 22050], [22050]

art = cover("test", "#203040", "#e07030", "disc")
for title, file, codec in (("Flac Song", "tagged.flac", FLAC), ("MP3 Song", "tagged.mp3", MP3), ("ALAC Song", "tagged.m4a", ALAC)):
    make(tests / file, 2, 440, codec, {"title": title, "artist": "Test Artist", "album": "Test Album"}, art)
make(tests / "Someone - Untagged.wav", 1, 330, WAV)
(tests / "broken.mp3").write_bytes(b"This is not music. " * 40)

songs = [("Paper Lanterns", "Marlow Vane", "Low Tide", "#14303a", "#e8743b", "disc"), ("Low Tide", "Marlow Vane", "Low Tide", "#14303a", "#e8743b", "disc"),
         ("Copper Wire", "The Night Signal", "Switchboard", "#2b1436", "#d64f9a", "bars"), ("Long Way Down to the Harbour Lights", "The Night Signal", "Switchboard", "#2b1436", "#d64f9a", "bars"),
         ("Evergreen", "Ida Holm", "Ridge", "#dfe7d2", "#2f7d4f", "hill"), ("Static Bloom", "Ida Holm", "Ridge", "#dfe7d2", "#2f7d4f", "hill"),
         ("Halfway Home", "Cass & Rowan", "Halfway Home", "#f2c230", "#1d3fa8", "rings"), ("Grey Sunday", "Cass & Rowan", "Monochrome", "#202020", "#c9c9c9", "rings")]
for i, (title, artist, album, ground, shape, kind) in enumerate(songs):
    lossless = i % 3 == 1
    make(demo / f"{i:02}.{'flac' if lossless else 'mp3'}", 150 + 17 * i, 220 + 30 * i, (["-c:a", "flac", "-sample_fmt", "s16", 8000]) if lossless else SMALL,
         {"title": title, "artist": artist, "album": album}, cover(f"d{i}", ground, shape, kind))
for f in sorted([*tests.iterdir(), *demo.iterdir()]): print(f.relative_to(here), f.stat().st_size)
