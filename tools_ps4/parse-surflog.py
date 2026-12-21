#!/usr/bin/env python3
"""Summarise the 00.42 diagnostic run.

Inputs (pulled from /data/GoldenEye64):
  radv-ps4.log  -- "surflog:" lines from ac_surface.c (addrlib's choice per surface)
  ge007.log     -- "texlog:" lines from vk_upload_texture (per texture upload)

The question: do the small tiled textures (font atlases) get a non-zero base
swizzle while their base alignment is smaller than the swizzle's window
(256 bytes * swizzle, up to 64 KiB)? If so, the descriptor base address that
Mesa writes (va | swizzle) points outside the surface, which is exactly a
"wrong glyphs, different ones each allocation" failure.
"""
import re
import sys
from collections import Counter, defaultdict

SURF = re.compile(
    r"surflog: (\d+)x(\d+) lv=(\d+) bpe=(\d+) tm=(\d+) ti=(\d+) mmi=(\d+) pc=(\d+) "
    r"bw=(\d+) bh=(\d+) nb=(\d+) mt=(\d+) ts=(\d+) align=(\d+) swz=(\d+)")
TEX = re.compile(
    r"texlog: id=(\d+) ser=(\d+) (\d+)x(\d+) lv=(\d+) mips=(\d+) hash=([0-9a-f]+) "
    r"need=(\d+) off=(\d+) px0=([0-9a-f]+)")

surfs = []
texs = []
for path in sys.argv[1:]:
    for line in open(path, "r", errors="replace"):
        m = SURF.search(line)
        if m:
            g = [int(x) for x in m.groups()]
            surfs.append(dict(w=g[0], h=g[1], lv=g[2], bpe=g[3], tm=g[4], ti=g[5], mmi=g[6],
                              pc=g[7], bw=g[8], bh=g[9], nb=g[10], mt=g[11], ts=g[12],
                              align=g[13], swz=g[14]))
            continue
        m = TEX.search(line)
        if m:
            texs.append(dict(id=int(m.group(1)), ser=int(m.group(2)), w=int(m.group(3)),
                             h=int(m.group(4)), lv=int(m.group(5)), mips=int(m.group(6)),
                             hash=m.group(7), need=int(m.group(8)), off=int(m.group(9)),
                             px0=m.group(10)))

print("surfaces logged: %d   texture uploads logged: %d" % (len(surfs), len(texs)))

if surfs:
    print("\n=== surfaces with a non-zero base swizzle ===")
    risky = [s for s in surfs if s["swz"]]
    print("of %d tiled surfaces, %d have swz != 0" % (len(surfs), len(risky)))
    # The swizzle is ORed into address bits 8..15 in the descriptor, so it needs
    # the surface to be 64 KiB aligned (or to fit within that window) to stay
    # inside its own allocation.
    window = [(s, s["swz"] * 256) for s in risky]
    out = [t for t in window if t[0]["align"] < 65536]
    print("with baseAlign < 64 KiB (swizzle window may leave the surface): %d" % len(out))
    for s, bytes_off in sorted(out, key=lambda t: -(t[0]["w"] * t[0]["h"]))[:20]:
        print("  %5dx%-5d lv%-2d bpe%-2d align=%-6d swz=%-2d -> +%d bytes  (tm=%d ti=%d pc=%d bw=%d bh=%d nb=%d mt=%d ts=%d)"
              % (s["w"], s["h"], s["lv"], s["bpe"], s["align"], s["swz"], bytes_off,
                 s["tm"], s["ti"], s["pc"], s["bw"], s["bh"], s["nb"], s["mt"], s["ts"]))

    print("\n=== small surfaces (both axes <= 256) ===")
    small = [s for s in surfs if s["w"] <= 256 and s["h"] <= 256]
    for s in sorted(small, key=lambda s: (s["w"] * s["h"], s["bpe"])):
        flag = "  <-- swz %d with align %d" % (s["swz"], s["align"]) if s["swz"] and s["align"] < 65536 else ""
        print("  %4dx%-4d lv%-2d bpe%-2d align=%-8d swz=%-3d tm=%d ti=%d pc=%d%s"
              % (s["w"], s["h"], s["lv"], s["bpe"], s["align"], s["swz"], s["tm"], s["ti"], s["pc"], flag))

    print("\n=== swizzle histogram ===")
    for (swz, align), n in sorted(Counter((s["swz"], s["align"]) for s in surfs).items()):
        print("  swz=%-3d align=%-8d %d surface(s)" % (swz, align, n))

    print("\n=== pipeConfig / tileMode histogram ===")
    for (pc, tm, ti), n in sorted(Counter((s["pc"], s["tm"], s["ti"]) for s in surfs).items()):
        print("  pc=%-3d tm=%-3d ti=%-3d %d surface(s)" % (pc, tm, ti, n))

if texs:
    print("\n=== texture uploads, in order ===")
    for t in texs[:120]:
        print("  ser=%-4d id=%-3d %4dx%-4d lv=%-2d mips=%d hash=%s off=%-12d need=%-9d px0=%s"
              % (t["ser"], t["id"], t["w"], t["h"], t["lv"], t["mips"], t["hash"], t["off"],
                 t["need"], t["px0"]))
    if len(texs) > 120:
        print("  ... %d more" % (len(texs) - 120))

    print("\n=== same texture id uploaded more than once ===")
    by_id = defaultdict(list)
    for t in texs:
        by_id[t["id"]].append(t)
    for i, rows in sorted(by_id.items()):
        if len(rows) < 2:
            continue
        shapes = {(r["w"], r["h"], r["lv"]) for r in rows}
        hashes = {r["hash"] for r in rows}
        print("  id=%-3d %d uploads, %d shape(s), %d content hash(es), offsets %s"
              % (i, len(rows), len(shapes), len(hashes), [r["off"] for r in rows[:8]]))
