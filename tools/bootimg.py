#!/usr/bin/env python3
"""Inspect / extract Android boot.img (header v0-v4) and pull the embedded kernel config."""
import gzip, hashlib, struct, sys, zlib
from pathlib import Path


def parse(path):
    data = Path(path).read_bytes()
    if data[:8] != b"ANDROID!":
        raise SystemExit("not an Android boot image")
    hv = struct.unpack_from("<I", data, 40)[0]
    hdr = {"total": len(data), "header_version": hv}
    if hv >= 3:
        ks, rs, osv, hsz = struct.unpack_from("<4I", data, 8)
        hdr.update(kernel_size=ks, ramdisk_size=rs, os_version=osv,
                   header_size=hsz, page_size=4096,
                   cmdline=data[44:44 + 1536].split(b"\0")[0].decode("ascii", "replace"))
        # v3/v4: kernel@4096, ramdisk after, no second/dtb in boot
        o_k = 4096
        o_r = o_k + ((ks + 4095) // 4096) * 4096
        return hdr, data, o_k, o_r, None
    f = struct.unpack_from("<10I", data, 8)
    (ks, _ka, rs, _ra, ss, _sa, _ta, page, _hv, osv) = f
    hdr.update(kernel_size=ks, ramdisk_size=rs, second_size=ss,
               page_size=page, os_version=osv,
               name=data[48:64].split(b"\0")[0].decode("ascii", "replace"),
               cmdline=data[64:576].split(b"\0")[0].decode("ascii", "replace"),
               extra_cmdline=data[608:1632].split(b"\0")[0].decode("ascii", "replace"))
    npages = lambda n: (n + page - 1) // page
    o_k = page
    o_r = o_k + npages(ks) * page
    o_s = o_r + npages(rs) * page
    return hdr, data, o_k, o_r, o_s


def kind(b):
    if b[:2] == b"\x1f\x8b":
        return "gzip"
    if b[:4] in (b"\x02\x21\x4c\x18", b"\x04\x22\x4d\x18"):
        return "lz4"
    if b[:2] == b"\xfd7":
        return "xz"
    if b[:3] == b"BZh":
        return "bzip2"
    if len(b) > 60 and struct.unpack_from("<I", b, 56)[0] == 0x644d5241:
        return "Image(arm64) raw"
    return "unknown"


def ikconfig(blob):
    out, pos = [], 0
    while True:
        i = blob.find(b"IKCFG_ST", pos)
        if i < 0:
            return out
        pos = i + 8
        try:
            raw = zlib.decompressobj(16 + zlib.MAX_WBITS).decompress(blob[i + 8:])
            txt = raw.decode("utf-8", "replace")
            if "CONFIG_" in txt:
                out.append(txt)
        except Exception:
            pass


def main():
    src = sys.argv[1]
    outdir = Path(sys.argv[2] if len(sys.argv) > 2 else "extract")
    h, data, o_k, o_r, o_s = parse(src)
    print("== boot image ==")
    for k, v in h.items():
        print(f"  {k:16} = {v}")
    print(f"  cmdline          = {h.get('cmdline', '')!r}")
    outdir.mkdir(parents=True, exist_ok=True)
    segs = {"kernel": data[o_k:o_k + h["kernel_size"]],
            "ramdisk": data[o_r:o_r + h["ramdisk_size"]]}
    if o_s:
        segs["second"] = data[o_s:o_s + h["second_size"]]
    for n, b in segs.items():
        if not b:
            print(f"  {n}: (empty)")
            continue
        (outdir / n).write_bytes(b)
        print(f"  {n}: {len(b)} bytes, {kind(b)}, sha256={hashlib.sha256(b).hexdigest()[:16]}")

    cfgs = ikconfig(segs["kernel"])
    if not cfgs and kind(segs["kernel"]) == "gzip":
        cfgs = ikconfig(gzip.decompress(segs["kernel"]))
    if cfgs:
        (outdir / "config.txt").write_text(cfgs[0], encoding="utf-8")
        print(f"== embedded config: {len(cfgs[0].splitlines())} lines -> {outdir / 'config.txt'}")
        for line in cfgs[0].splitlines():
            if line.startswith(("CONFIG_LOCALVERSION", "CONFIG_CC_", "CONFIG_MODULE_SIG",
                                "CONFIG_LTO", "CONFIG_CFI", "CONFIG_IKCONFIG",
                                "CONFIG_KPROBES", "CONFIG_KALLSYMS")):
                print("   ", line)
    else:
        print("== no IKCFG_ST block found")


if __name__ == "__main__":
    main()
