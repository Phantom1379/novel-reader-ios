# Minimal stdlib icon in case Pillow is missing: solid deep-indigo square with
# a simple cream "open book" band. Apple scales the 1024 asset itself.
import struct, zlib, os

S = 1024
def px(x, y):  # bg gradient: indigo -> teal
    t = y / S
    return (int(28 + (16-28)*t), int(34 + (96-34)*t), int(72 + (110-72)*t))

def in_book(x, y):
    cx, cy = S//2, S//2 + 40
    pw, ph, tilt = 300, 210, 26
    if abs(x - cx) > pw: return False
    return cy - tilt <= y <= cy + ph + tilt

rows = []
for y in range(S):
    row = bytearray()
    for x in range(S):
        r, g, b = px(x, y)
        if in_book(x, y):
            r, g, b = 247, 240, 222
        if abs(x - S//2) < 8 and in_book(x, y):
            r, g, b = 24, 30, 58
        row += bytes((r, g, b, 255))
    rows.append(b'\x00' + bytes(row))

def chunk(tag, data):
    c = tag + data
    return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)

png = b'\x89PNG\r\n\x1a\n'
png += chunk(b'IHDR', struct.pack(">IIBBBBB", S, S, 8, 6, 0, 0, 0))
png += chunk(b'IDAT', zlib.compress(b''.join(rows), 6))
png += chunk(b'IEND', b'')

out = "NovelReader/Assets.xcassets/AppIcon.appiconset"
os.makedirs(out, exist_ok=True)
open(f"{out}/icon1024.png", "wb").write(png)
open(f"{out}/icon512.png", "wb").write(png)
open(f"{out}/Contents.json", "w").write('{"images":[{"filename":"icon1024.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}')
print("fallback icon written")
