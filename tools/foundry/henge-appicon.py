#!/usr/bin/env python3
"""Add an app icon to an IPA without Xcode's actool (no Assets.car needed).

iOS still accepts loose icon PNGs named in Info.plist (CFBundleIcons). This
script shrinks one large square PNG to the needed sizes (pure Python, no PIL)
and writes a new IPA, raising CFBundleVersion by one.

usage: python3 -I henge-appicon.py <in.ipa> <icon-1024.png> <out.ipa>
"""
import plistlib
import struct
import sys
import zipfile
import zlib

SIZES = [  # file name, pixels
    ("AppIcon60x60@2x.png", 120),
    ("AppIcon60x60@3x.png", 180),
    ("AppIcon76x76@2x~ipad.png", 152),
    ("AppIcon83.5x83.5@2x~ipad.png", 167),
]


def read_png(data):
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        sys.exit("not a PNG")
    pos, idat, hdr = 8, [], None
    while pos < len(data):
        ln, typ = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            hdr = struct.unpack(">IIBBBBB", body)
        elif typ == b"IDAT":
            idat.append(body)
        elif typ == b"IEND":
            break
        pos += 12 + ln
    w, h, depth, ctype, _, _, interlace = hdr
    if depth != 8 or ctype not in (2, 6) or interlace:
        sys.exit("icon must be 8-bit RGB or RGBA, not interlaced")
    bpp = 3 if ctype == 2 else 4
    raw = zlib.decompress(b"".join(idat))
    stride = w * bpp
    rows, prev, p = [], bytearray(stride), 0
    for _ in range(h):
        f = raw[p]
        cur = bytearray(raw[p + 1:p + 1 + stride])
        p += 1 + stride
        if f == 1:
            for i in range(bpp, stride):
                cur[i] = (cur[i] + cur[i - bpp]) & 255
        elif f == 2:
            for i in range(stride):
                cur[i] = (cur[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                cur[i] = (cur[i] + ((a + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                cur[i] = (cur[i] + pr) & 255
        elif f != 0:
            sys.exit("bad PNG filter %d" % f)
        rows.append(cur)
        prev = cur
    # flatten to RGB (icons should be opaque; alpha is blended onto white)
    if bpp == 4:
        out = []
        for r in rows:
            o = bytearray(w * 3)
            for x in range(w):
                al = r[x * 4 + 3]
                for c in range(3):
                    o[x * 3 + c] = (r[x * 4 + c] * al + 255 * (255 - al)) // 255
            out.append(o)
        rows = out
    if w != h:
        sys.exit("icon must be square")
    return w, rows


def shrink(src_n, rows, n):
    """Area-average downscale of an RGB image to n x n."""
    edges = [i * src_n // n for i in range(n + 1)]
    # first shrink each row horizontally, then columns
    hrows = []
    for r in rows:
        o = [0] * (n * 3)
        for x in range(n):
            a, b = edges[x], edges[x + 1]
            for c in range(3):
                o[x * 3 + c] = sum(r[a * 3 + c:b * 3 + c:3])
            # store sums with their widths folded in later
        hrows.append((o))
    out = []
    for y in range(n):
        a, b = edges[y], edges[y + 1]
        acc = [0] * (n * 3)
        for yy in range(a, b):
            hr = hrows[yy]
            for i in range(n * 3):
                acc[i] += hr[i]
        o = bytearray(n * 3)
        for x in range(n):
            cnt = (edges[x + 1] - edges[x]) * (b - a)
            for c in range(3):
                o[x * 3 + c] = (acc[x * 3 + c] + cnt // 2) // cnt
        out.append(o)
    return out


def write_png(n, rows):
    def chunk(t, b):
        return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b) & 0xffffffff)
    raw = b"".join(b"\x00" + bytes(r) for r in rows)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    src, icon, dst = sys.argv[1:]
    n0, rows = read_png(open(icon, "rb").read())
    pngs = {name: write_png(px, shrink(n0, rows, px)) for name, px in SIZES}

    zin = zipfile.ZipFile(src)
    apps = sorted({x.split("/")[1] for x in zin.namelist()
                   if x.startswith("Payload/") and x.split("/")[1].endswith(".app")})
    if len(apps) != 1:
        sys.exit("expected one .app in Payload, found %r" % apps)
    app = "Payload/%s/" % apps[0]
    info = plistlib.loads(zin.read(app + "Info.plist"))
    info["CFBundleIcons"] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"]}}
    info["CFBundleIcons~ipad"] = {"CFBundlePrimaryIcon": {
        "CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"]}}
    old = info.get("CFBundleVersion", "0")
    parts = old.split(".")
    parts[-1] = str(int(parts[-1]) + 1) if parts[-1].isdigit() else parts[-1] + ".1"
    info["CFBundleVersion"] = ".".join(parts)

    skip = {app + "Info.plist"} | {app + k for k in pngs}
    with zipfile.ZipFile(dst, "x", zipfile.ZIP_DEFLATED) as zout:
        for it in zin.infolist():
            if it.filename in skip:
                continue
            zout.writestr(it, zin.read(it.filename))
        zout.writestr(app + "Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        for k, v in pngs.items():
            zout.writestr(app + k, v)
    print("wrote %s: %d icons, CFBundleVersion %s -> %s" % (dst, len(pngs), old, info["CFBundleVersion"]))


if __name__ == "__main__":
    main()
