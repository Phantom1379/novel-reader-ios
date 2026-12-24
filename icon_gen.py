from PIL import Image, ImageDraw
import math, os

S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)

# Background: deep indigo-to-teal vertical gradient with rounded corners
top = (28, 34, 72); bot = (16, 96, 110)
for y in range(S):
    t = y / S
    c = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)) + (255,)
    d.line([(0, y), (S, y)], fill=c)

# Open book: two cream pages meeting at a centre spine, gold text lines
cream = (247, 240, 222, 255)
gold = (244, 208, 116, 255)
dark = (24, 30, 58, 255)
cx, cy = S // 2, S // 2 + 40
pw, ph, tilt = 300, 210, 26

d.polygon([(cx, cy - tilt), (cx - pw, cy - tilt - 46), (cx - pw, cy + ph), (cx, cy + ph + tilt)], fill=cream)
d.polygon([(cx, cy - tilt), (cx + pw, cy - tilt - 46), (cx + pw, cy + ph), (cx, cy + ph + tilt)], fill=cream)
for i in range(5):
    y0 = cy + 10 + i * 36
    d.line([(cx - pw + 40, y0 - 8), (cx - 60, y0 - 14)], fill=gold, width=14)
    d.line([(cx + 60, y0 - 14), (cx + pw - 40, y0 - 8)], fill=gold, width=14)
d.line([(cx, cy - tilt), (cx, cy + ph + tilt)], fill=dark, width=16)

# A rising page-moon accent above the book
d.ellipse([cx - 70, cy - 420, cx + 70, cy - 280], fill=gold)

out = "NovelReader/Assets.xcassets/AppIcon.appiconset"
os.makedirs(out, exist_ok=True)
img.save(f"{out}/icon1024.png")
img.resize((512, 512), Image.LANCZOS).save(f"{out}/icon512.png")
with open(f"{out}/Contents.json", "w") as f:
    f.write('{"images":[{"filename":"icon1024.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}')
print("icon written")
