#!/usr/bin/env bash
# 把 KernelSU-Next 塞进内核源码树（源码内置 / built-in）
#
# 环境变量:
#   KERNEL_DIR   内核源码目录（必填）
#   KSU_REPO     KernelSU 仓库（默认 KernelSU-Next）
#   KSU_BRANCH   分支/标签（默认 next）
#   HOOK_MODE    kprobe | manual（默认 kprobe）
#   SUSFS_PATCH  SUSFS 补丁的 URL 或本地路径（可选）
set -euo pipefail

KERNEL_DIR="${KERNEL_DIR:?KERNEL_DIR 未设置}"
KSU_REPO="${KSU_REPO:-https://github.com/KernelSU-Next/KernelSU-Next}"
KSU_BRANCH="${KSU_BRANCH:-next}"
HOOK_MODE="${HOOK_MODE:-kprobe}"
SUSFS_PATCH="${SUSFS_PATCH:-}"
REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

log "拉取 KernelSU: $KSU_REPO ($KSU_BRANCH)"
tmp="$(mktemp -d)"
if ! git clone --depth=1 -b "$KSU_BRANCH" "$KSU_REPO" "$tmp/ksun"; then
  log "分支/标签 $KSU_BRANCH 不存在，回退到默认分支"
  git clone --depth=1 "$KSU_REPO" "$tmp/ksun" || die "clone 失败，检查 KSU_REPO"
fi
git -C "$tmp/ksun" log --oneline -1
KSU_COMMIT="$(git -C "$tmp/ksun" rev-parse --short HEAD)"

log "内置到 drivers/kernelsu"
rm -rf "$KERNEL_DIR/drivers/kernelsu"
mkdir -p "$KERNEL_DIR/drivers/kernelsu"
cp -a "$tmp/ksun/kernel/." "$KERNEL_DIR/drivers/kernelsu/"
rm -rf "$KERNEL_DIR/drivers/kernelsu/.git"
KSU_DIR="$KERNEL_DIR/drivers/kernelsu"

# 某些 commit 把 uapi/ 放在仓库根目录而不是 kernel/ 下
if [ -d "$tmp/ksun/uapi" ] && [ ! -d "$KSU_DIR/uapi" ]; then
  log "补拷仓库根目录的 uapi/ 头文件"
  cp -a "$tmp/ksun/uapi" "$KSU_DIR/uapi"
fi

# policy/allowlist.h 里是 #include "uapi/app_profile.h"，需要把 drivers/kernelsu
# 本身（以及它的 include/）加进搜索路径，否则 uapi 头部找不到。
KB="$KSU_DIR/Kbuild"
[ -f "$KB" ] || die "找不到 $KB，KernelSU 目录结构变了"
if ! grep -q 'thyme-ksu: include paths' "$KB"; then
  cat >> "$KB" <<'EOF'

# thyme-ksu: include paths（修 uapi/app_profile.h 找不到）
ccflags-y += -I$(srctree)/drivers/kernelsu
ccflags-y += -I$(srctree)/drivers/kernelsu/include
subdir-ccflags-y += -I$(srctree)/drivers/kernelsu
subdir-ccflags-y += -I$(srctree)/drivers/kernelsu/include
EOF
fi
log "已注入的 include 路径"
grep -n 'thyme-ksu: include paths' -A4 "$KB" | tail -5 || true
find "$KSU_DIR" -maxdepth 3 -type d -name uapi | awk '{print "    uapi: "$0}'
find "$KSU_DIR" -maxdepth 4 -name app_profile.h | awk '{print "    header: "$0}'

# ---------------------------------------------------------------------
# 4.19 兼容垫片
# linux/pgtable.h 到 v5.8 才从 linux/mm.h 拆出来，4.19.113 上没有这个文件，
# 而 KernelSU 的 feature/sucompat.c 无条件 include 它。
# 我们在 drivers/kernelsu/include/linux/ 里放一个同名垫片，只对本目录生效。
# ---------------------------------------------------------------------
log "写入 4.19 兼容头"
mkdir -p "$KSU_DIR/include/linux"
if [ ! -f "$KSU_DIR/include/linux/pgtable.h" ]; then
  cat > "$KSU_DIR/include/linux/pgtable.h" <<'EOF'
/* thyme-ksu compat: 4.19 没有 include/linux/pgtable.h（v5.8 才拆出来） */
#ifndef __THYME_COMPAT_LINUX_PGTABLE_H
#define __THYME_COMPAT_LINUX_PGTABLE_H
#include <linux/mm.h>
#include <asm/pgtable.h>
#endif
EOF
fi
ls -l "$KSU_DIR/include/linux/pgtable.h"

# ---------------------------------------------------------------------
# 4.19 缺失的 API 实现
#   strncpy_from_user_nofault / copy_from_user_nofault 都是 v5.x 才加的，
#   4.19 只有 strncpy_from_user。这里用 __weak 补一份，将来内核自己有也不会冲突。
# ---------------------------------------------------------------------
log "写入 4.19 缺失 API 的兼容实现"
cat > "$KSU_DIR/thyme_compat.h" <<'EOF'
/* thyme-ksu: 4.19 缺失 API 的声明 */
#ifndef __THYME_COMPAT_H
#define __THYME_COMPAT_H
#include <linux/version.h>
#include <linux/uaccess.h>
#if LINUX_VERSION_CODE < KERNEL_VERSION(5, 8, 0)
extern long strncpy_from_user_nofault(char *dst, const void __user *unsafe_addr, long count);
extern long copy_from_user_nofault(void *dst, const void __user *src, size_t size);
#endif
#endif
EOF

cat > "$KSU_DIR/thyme_compat_nofault.c" <<'EOF'
/* thyme-ksu: 4.19 缺失的 nofault 用户态拷贝实现（取自 v5.8 上游） */
#include <linux/version.h>
#include <linux/uaccess.h>
#include <linux/mm.h>

#if LINUX_VERSION_CODE < KERNEL_VERSION(5, 8, 0)

__weak long strncpy_from_user_nofault(char *dst, const void __user *unsafe_addr,
				      long count)
{
	mm_segment_t old_fs = get_fs();
	long ret;

	if (unlikely(count <= 0))
		return 0;

	set_fs(USER_DS);
	pagefault_disable();
	ret = strncpy_from_user(dst, unsafe_addr, count);
	pagefault_enable();
	set_fs(old_fs);

	if (ret >= count) {
		ret = count;
		dst[ret - 1] = '\0';
	} else if (ret > 0) {
		ret++;
	}
	return ret;
}

__weak long copy_from_user_nofault(void *dst, const void __user *src, size_t size)
{
	long ret;

	/* 不用 access_ok：4.19 是 (type, addr, size) 三参数，5.0 才改成两个 */
	pagefault_disable();
	ret = __copy_from_user_inatomic(dst, src, size);
	pagefault_enable();

	return ret ? -EFAULT : 0;
}

#endif /* < 5.8 */
EOF

if ! grep -q 'thyme-ksu: compat' "$KB"; then
  cat >> "$KB" <<'EOF'

# thyme-ksu: compat（4.19 缺失 API + 强制包含声明头）
ccflags-y += -include $(srctree)/drivers/kernelsu/thyme_compat.h
subdir-ccflags-y += -include $(srctree)/drivers/kernelsu/thyme_compat.h
obj-$(CONFIG_KSU) += thyme_compat_nofault.o
EOF
fi
ls -l "$KSU_DIR/thyme_compat.h" "$KSU_DIR/thyme_compat_nofault.c"

grep -q 'drivers/kernelsu/Kconfig' "$KERNEL_DIR/drivers/Kconfig" \
  || printf '\nsource "drivers/kernelsu/Kconfig"\n' >> "$KERNEL_DIR/drivers/Kconfig"
grep -q 'kernelsu/' "$KERNEL_DIR/drivers/Makefile" \
  || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$KERNEL_DIR/drivers/Makefile"

log "KernelSU 暴露的配置符号（用于核对 hook 方式）"
grep -nE '^(config|choice|endchoice|menu)' "$KERNEL_DIR/drivers/kernelsu/Kconfig" | awk 'NR<=40' || true

if [ "$HOOK_MODE" = "manual" ]; then
  p="$REPO_ROOT/patches/ksu-manual-hook.patch"
  [ -f "$p" ] || die "manual 模式需要 $p（还没生成，见 README 第二阶段）"
  log "打手动 hook 补丁"
  git -C "$KERNEL_DIR" apply --3way "$p" || die "补丁冲突，检查 rej 文件"
fi

if [ -n "$SUSFS_PATCH" ]; then
  log "应用 SUSFS 补丁: $SUSFS_PATCH"
  if [[ "$SUSFS_PATCH" =~ ^https?:// ]]; then
    curl -fL --retry 3 -o "$tmp/susfs.patch" "$SUSFS_PATCH" || die "下载 SUSFS 补丁失败"
    p="$tmp/susfs.patch"
  else
    p="$SUSFS_PATCH"
  fi
  git -C "$KERNEL_DIR" apply --3way "$p" || die "SUSFS 补丁冲突（这个补丁对树版本很敏感）"
fi

echo "KSU_COMMIT=$KSU_COMMIT" >> "${GITHUB_ENV:-/dev/null}"
log "集成完成"
