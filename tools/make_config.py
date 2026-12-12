#!/usr/bin/env python3
"""Turn the config extracted from the stock boot.img into our build config."""
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
dst = Path(sys.argv[2])
out = []
for ln in src.splitlines():
    if ln.startswith("CONFIG_LOCALVERSION="):
        # 原厂 uname: 4.19.113-perf-g585f617d3342
        out.append('CONFIG_LOCALVERSION="-perf-g585f617d3342"')
    elif ln.startswith("CONFIG_LOCALVERSION_AUTO="):
        out.append("# CONFIG_LOCALVERSION_AUTO is not set")
    elif ln.startswith("CONFIG_DEBUG_INFO=") or ln.startswith("CONFIG_DEBUG_INFO_DWARF"):
        out.append("# " + ln.split("=")[0] + " is not set")
    elif ln.startswith("CONFIG_MODULE_SIG_ALL="):
        out.append("# CONFIG_MODULE_SIG_ALL is not set")
    else:
        out.append(ln)

out.append("""
# ---- KernelSU built-in (thyme @ MIUI 12.0.10) ----
CONFIG_KSU=y
CONFIG_KSU_WITH_KPROBES=y
CONFIG_KPROBES=y
CONFIG_KPROBE_EVENTS=y
# CONFIG_KSU_MANUAL_HOOK is not set
""")
dst.parent.mkdir(parents=True, exist_ok=True)
dst.write_text("\n".join(out), encoding="utf-8")
print(f"wrote {dst} ({len(out)} lines)")
for ln in out:
    if ln.startswith(("CONFIG_LOCALVERSION", "CONFIG_DEBUG_INFO=", "CONFIG_KPROBES", "CONFIG_KSU=")):
        print("  " + ln)
