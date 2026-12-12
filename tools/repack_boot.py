#!/usr/bin/env python3
"""把编译出来的 Image 塞回原厂 boot.img。

用法: python3 repack_boot.py <stock_boot.img> <new_Image> <out_boot.img>

策略（关键）：
  新 kernel 不大于原 kernel 区域时 -> 原样保留 header / ramdisk / vbmeta / 填充，
  逐字节只替换 kernel 区域，其余偏移完全不变。这是最安全的回家路径。
  新 kernel 更大时 -> 整体后移 ramdisk 与尾部，并在日志里明确警告。
"""
import hashlib
import struct
import sys
from pathlib import Path

PAGE = 4096


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    stock = Path(sys.argv[1]).read_bytes()
    new = Path(sys.argv[2]).read_bytes()
    out_path = Path(sys.argv[3])

    if stock[:8] != b"ANDROID!":
        raise SystemExit("stock img 不是 Android boot image")

    hv = struct.unpack_from("<I", stock, 40)[0]
    if hv < 3:
        raise SystemExit(f"只支持 header v3/v4，检测到 v{hv}")

    ks, rs = struct.unpack_from("<2I", stock, 8)
    o_k = PAGE
    o_r = o_k + (ks + PAGE - 1) // PAGE * PAGE
    ramdisk = stock[o_r:o_r + rs]
    tail = stock[o_r + rs:]                      # vbmeta + AVB footer + 清零填充

    new_ks = len(new)
    if new_ks <= ks:
        mode = "in-place"
        ks_out = ks
        # 保留 kernel_size 与 ramdisk 之间的对齐填充，保证后续所有偏移不变
        span = o_r - o_k
        kblob = new + b"\x00" * (span - new_ks)
    else:
        mode = "shift"
        ks_out = new_ks
        span = (new_ks + PAGE - 1) // PAGE * PAGE
        kblob = new + b"\x00" * (span - new_ks)

    header = bytearray(stock[:PAGE])
    struct.pack_into("<I", header, 8, ks_out)

    image = bytes(header) + kblob + ramdisk + tail
    if len(image) < len(stock):
        image += b"\x00" * (len(stock) - len(image))
    elif len(image) > len(stock):
        print(f"!! 警告: 新镜像 {len(image)} 字节 > 原镜像 {len(stock)} 字节，"
              f"不要超过 boot 分区大小 201326592")

    out_path.write_bytes(image)

    print(f"mode          : {mode}")
    print(f"kernel        : {ks} -> {ks_out}   (our Image {new_ks} 字节)")
    print(f"ramdisk       : {rs} @ {o_r}")
    print(f"output        : {out_path}  {len(image)} 字节")
    print(f"sha256        : {hashlib.sha256(image).hexdigest()}")
    if mode == "shift":
        print("!! ramdisk / vbmeta 已整体后移，AVB 结构失效（解锁机可正常启动）")


if __name__ == "__main__":
    main()
