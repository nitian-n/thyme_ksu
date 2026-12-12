#!/usr/bin/env bash
# 编译 thyme (Xiaomi Mi 10S / SM8250 / 4.19.113) 内核，产出 Image
#
# 环境变量:
#   KERNEL_DIR        内核源码目录（必填）
#   CLANG_DIR         clang 工具链目录（必填）
#   CONFIG_FILE       完整 .config（必填，configs/thyme-miui-12.0.10.config）
#   OUT               输出目录（默认 $PWD/out）
#   JOBS              并行数（默认 nproc）
#   HOOK_MODE         kprobe | manual
#   EXPECTED_VERSION  期望的内核版本串（默认 4.19.113-perf-g585f617d3342）
set -euo pipefail

KERNEL_DIR="${KERNEL_DIR:?}"
CLANG_DIR="${CLANG_DIR:?}"
CONFIG_FILE="${CONFIG_FILE:?}"
OUT="${OUT:-$PWD/out}"
JOBS="${JOBS:-$(nproc --all)}"
HOOK_MODE="${HOOK_MODE:-kprobe}"
EXPECTED_VERSION="${EXPECTED_VERSION:-4.19.113-perf-g585f617d3342}"
BOOT_MAX=201326592

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

printf '== build_kernel.sh rev3 (无 ccache / 并行度按内存收敛) ==\n'

# 按内存收敛并行度：clang 编译单个 .c 峰值约 1.5-2G
if [ -r /proc/meminfo ]; then
  mem_gb=$(( $(awk '/^MemTotal:/{print $2}' /proc/meminfo) / 1024 / 1024 ))
  max_jobs=$(( mem_gb / 2 ))
  if [ "$max_jobs" -lt 1 ]; then max_jobs=1; fi
  if [ "$JOBS" -gt "$max_jobs" ]; then
    printf '内存 %sG，并行度 %s -> %s\n' "$mem_gb" "$JOBS" "$max_jobs"
    JOBS="$max_jobs"
  fi
fi

[ -d "$KERNEL_DIR" ]  || die "内核源码不存在: $KERNEL_DIR"
[ -x "$CLANG_DIR/bin/clang" ] || die "clang 不存在: $CLANG_DIR/bin/clang"
[ -f "$CONFIG_FILE" ] || die "config 不存在: $CONFIG_FILE"

export PATH="$CLANG_DIR/bin:$PATH"
export ARCH=arm64 SUBARCH=arm64

# 绝对不要用 ccache：ccache 4.7/4.8 与 clang 组合时会把编译器 stderr 接进一个
# 提前关闭的管道，表现就是 "LLVM ERROR: IO failure on output stream: Broken pipe"。
export CCACHE_DISABLE=1
CCVAL="clang"

MK=(
  -C "$KERNEL_DIR" "O=$OUT" ARCH=arm64
  "CC=$CCVAL"
  CLANG_TRIPLE=aarch64-linux-gnu-
  CROSS_COMPILE=aarch64-linux-gnu-
  CROSS_COMPILE_ARM32=arm-linux-gnueabi-
  LD=ld.lld AR=llvm-ar NM=llvm-nm
  OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump STRIP=llvm-strip
  HOSTCC=gcc HOSTCXX=g++
  # 4.19 的 scripts/dtc 里 yylloc 是暂定定义，GCC>=10 默认 -fno-common 会报
  # "multiple definition of `yylloc'"。这里给宿主工具把老行为加回来。
  HOSTCFLAGS=-fcommon
  HOSTCXXFLAGS=-fcommon
)

log "工具链"
"$CLANG_DIR/bin/clang" --version | awk 'NR==1'
aarch64-linux-gnu-ld --version 2>/dev/null | awk 'NR==1' || echo "   (无 aarch64 binutils，只用 ld.lld)"

# 版本串完全由 CONFIG_LOCALVERSION 决定，屏蔽 setlocalversion 的 git 后缀
log "锁定内核版本串 = $EXPECTED_VERSION"
printf '#!/bin/sh\necho ""\n' > "$KERNEL_DIR/scripts/setlocalversion"
chmod +x "$KERNEL_DIR/scripts/setlocalversion"

mkdir -p "$OUT"
log "写入原厂 .config"
cp "$CONFIG_FILE" "$OUT/.config"
make "${MK[@]}" olddefconfig >/dev/null

SC="$KERNEL_DIR/scripts/config"
log "修正 KernelSU 相关开关 (hook=$HOOK_MODE)"
"$SC" --file "$OUT/.config" -e KSU
case "$HOOK_MODE" in
  manual)
    # 需要打核心文件补丁，见 README 第二阶段
    "$SC" --file "$OUT/.config" -e KSU_MANUAL_HOOK \
      -d KSU_KPROBES_HOOK -d KSU_SYSCALL_TABLE_HOOK
    ;;
  kprobe)
    # kretprobe+tracepoint，官方标注"不要用于 5.10 以下"
    "$SC" --file "$OUT/.config" -d KSU_MANUAL_HOOK -e KSU_KPROBES_HOOK \
      -d KSU_SYSCALL_TABLE_HOOK -e KPROBES -e KRETPROBES
    ;;
  *)
    # syscall_table：直接改 syscall 表项，专为非 GKI / kprobe 不可用的内核设计（>=4.17）
    "$SC" --file "$OUT/.config" -d KSU_MANUAL_HOOK -d KSU_KPROBES_HOOK \
      -e KSU_SYSCALL_TABLE_HOOK
    ;;
esac
make "${MK[@]}" olddefconfig >/dev/null

log "配置自检"
grep -E '^CONFIG_(KSU|KPROBES|KRETPROBES|MODVERSIONS|LOCALVERSION)' "$OUT/.config" || true
grep -q '^CONFIG_KSU=y' "$OUT/.config" \
  || die "CONFIG_KSU 没生效：drivers/kernelsu/Kconfig 没被 source，或 Kconfig 符号名变了"
if [ -f "$KERNEL_DIR/drivers/kernelsu/compat/kernel_compat.h" ]; then
  log "hook 方式（legacy 分支三选一，必须恰好有一个 =y）"
  grep -E '^CONFIG_KSU_(MANUAL_HOOK|KPROBES_HOOK|SYSCALL_TABLE_HOOK)=' "$OUT/.config" || true
  N=$(grep -cE '^CONFIG_KSU_(MANUAL_HOOK|KPROBES_HOOK|SYSCALL_TABLE_HOOK)=y' "$OUT/.config" || true)
  [ "${N:-0}" = "1" ] || die "hook 方式没有唯一确定（$N 个 =y），检查 Kconfig 依赖是否满足"
fi
grep -q '^CONFIG_MODVERSIONS=y' "$OUT/.config" \
  || die "MODVERSIONS 丢了，vendor 的 .ko 会全部加载失败"
grep -q '^CONFIG_LOCALVERSION="-perf-g585f617d3342"' "$OUT/.config" \
  || die "LOCALVERSION 被改动了，版本串对不上原厂"

# ---------------------------------------------------------------
# 4.19 老内核 + 新版宿主 GCC 的已知坑：scripts/dtc 里 yylloc 是暂定定义，
# GCC>=10 默认 -fno-common 会报 multiple definition。
# 这里直接改树（不依赖 make 变量传递是否生效），并回显自检结果。
# ---------------------------------------------------------------
log "修补宿主工具链兼容问题 (build_kernel.sh rev2)"
DTC_MK="$KERNEL_DIR/scripts/dtc/Makefile"
[ -f "$DTC_MK" ] || die "找不到 $DTC_MK"
if ! grep -q 'HOST_EXTRACFLAGS += -fcommon' "$DTC_MK"; then
  printf '\n# thyme-ksu: GCC>=10 默认 -fno-common，dtc 的 yylloc 是暂定定义\nHOST_EXTRACFLAGS += -fcommon\n' >> "$DTC_MK"
fi
grep -n 'fcommon' "$DTC_MK" || die "dtc 的 -fcommon 没写进 Makefile"
# 同时清掉可能残留的 dtc 目标文件，确保用新参数重编
rm -rf "$OUT/scripts/dtc"

log "开始编译 -j$JOBS"
if [ "${KSU_ONLY:-0}" = "1" ]; then
  # 快速扫错模式：只编 drivers/kernelsu，-k 不中断，一次列出全部报错
  log "scan 模式：只编 drivers/kernelsu/（不产出 Image）"
  set +e
  make "${MK[@]}" prepare >/dev/null 2>&1
  # flask.h / av_permissions.h 是 security/selinux/genheaders 生成的，
  # 只单独编 drivers/kernelsu 时没人去生成它们 → 会假报 flask.h not found。
  # 所以先把 security/selinux 编出来（几秒），再编 kernelsu。
  make "${MK[@]}" security/selinux/ >/dev/null 2>&1
  make "${MK[@]}" -k drivers/kernelsu/ 2>&1 | tee "$OUT/ksu-scan.log"
  if grep -q 'No rule to make target' "$OUT/ksu-scan.log"; then
    log "该树不支持单独编子目录，退回全量 -k"
    make "${MK[@]}" -k -j"$JOBS" Image 2>&1 | tee -a "$OUT/ksu-scan.log"
  fi
  set -e
  echo
  log "===== 错误清单（去重） ====="
  if grep -qE 'error:|fatal error:|undefined reference|No rule to make' "$OUT/ksu-scan.log"; then
    grep -E 'error:|fatal error:|undefined reference|No rule to make' "$OUT/ksu-scan.log" \
      | sed 's#^.*/kernel/##' | sort -u | awk 'NR<=120'
    echo
    log "有错误，见上"
  else
    echo "（空）drivers/kernelsu 全部编译通过"
    log "扫描通过，可以跑全量了"
  fi
  echo
  log "完整日志：$OUT/ksu-scan.log"
  exit 0
fi

if [ "${MAKE_KEEP:-0}" = "1" ]; then
  make "${MK[@]}" -j"$JOBS" -k Image
else
  make "${MK[@]}" -j"$JOBS" Image
fi

IMG="$OUT/arch/arm64/boot/Image"
[ -f "$IMG" ] || die "没有产出 Image"

SIZE=$(stat -c %s "$IMG")
log "产物 $IMG ($SIZE 字节)"
[ "$SIZE" -lt "$BOOT_MAX" ] || die "Image 超过 boot 分区大小"

VER="$(strings "$IMG" | grep -m1 -o 'Linux version [^ ]*' | awk '{print $3}' || true)"
echo "    版本串 : $VER"
[ "$VER" = "$EXPECTED_VERSION" ] \
  || die "版本串不匹配（期望 $EXPECTED_VERSION）—— vendor 模块会拒绝加载"
strings "$IMG" | grep -q "$EXPECTED_VERSION SMP" \
  || die "找不到 vermagic 串，检查 CONFIG_MODVERSIONS / PREEMPT"
echo "    vermagic: $(strings "$IMG" | grep -m1 "$EXPECTED_VERSION SMP" || true)"

if [ -f "$OUT/System.map" ]; then
  N="$(grep -ci ' ksu_' "$OUT/System.map" || true)"
  N="${N:-0}"
  echo "    KSU 符号: $N 个"
  [ "$N" -gt 5 ] || die "System.map 里几乎没有 ksu_ 符号，KernelSU 没真正编进去"
fi

log "编译完成"
