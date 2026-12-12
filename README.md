# 小米 10S（thyme）MIUI 12.0.10 内核 + KernelSU-Next 构建教程

设备：Xiaomi Mi 10S / `thyme` / SM8250-AC
ROM：V12.0.10.0.RGACNXM（Android 11，2021-03-23 编译）
内核：**4.19.113-perf-g585f617d3342**，非 GKI
目标：编译一个**内置 KernelSU-Next** 的内核，替换原厂 `boot.img` 里的 kernel 后刷入。

---

## 0. 你的 boot.img 已经解剖完了

用 [tools/bootimg.py](tools/bootimg.py) 解析你提供的 `boot.img`
（sha256 `e51a94fc…fcf6`，正好 201326592 字节 = 192 MiB 分区大小）：

| 段 | 偏移 | 大小 | 说明 |
|---|---|---|---|
| header | 0 | 4096 | **v3** 头（`kernel_size` 在 0x08，无 page_size 字段，固定 4096） |
| kernel | 4096 | 50,452,492 | **未压缩的 ARM64 Image**（不是 gz） |
| ramdisk | 50,458,624 | 19,575,116 | gzip |
| vbmeta | 70,037,504 | ~4 KB | `AVB0`，Xiaomi 给 boot 分区签的 |
| AVB footer | 134,217,664 | 64 B | `AVBf`，正好 128 MiB 处 |
| 其余 | — | — | 全 0 填充到 192 MiB |

由此确定三件事：

1. 产物必须是**未压缩 `Image`**，不是 `Image.gz-dtb`。
   （`CONFIG_BUILD_ARM64_APPENDED_DTB_IMAGE` 未开，dtb 走 dtbo 分区。）
2. 原厂 config 已从 Image 里 `IKCFG_ST` 抽出，共 6353 项，直接作为我们的构建配置 →
   和你机器上的内核逐项对齐，vendor 模块的 vermagic / CRC 才不会翻车。
3. `CONFIG_MODVERSIONS=y` + `CONFIG_MODULE_SIG=y`（未强制），所以**内核版本串必须一模一样**。
   我们已经把 `CONFIG_LOCALVERSION` 钉成 `-perf-g585f617d3342`，并屏蔽了 setlocalversion 的 git 后缀。

---

## 1. 这套东西怎么工作

```
Actions:
  ① 自动挑 MiCode 仓库里 thyme 的分支 → 浅克隆
  ② 克隆 KernelSU-Next，把 kernel/ 放进 drivers/kernelsu，接上 Kconfig/Makefile
  ③ 用【你机器的原厂 config】+ KernelSU 开关生成 .config
  ④ clang r383902（clang 10.0.6，和你内核的编译链同代）编译出 Image
  ⑤ 校验：版本串 == 4.19.113-perf-g585f617d3342、vermagic 带 modversions、System.map 里有 ksu_ 符号
  ⑥ 下载原厂 boot.img，把 Image 填回 kernel 区域（其余字节不动），产出 boot-ksu.img
```

第 ⑥ 步是刻意做成"只替换 kernel 区域"的：kernel 比原来小就补零，
ramdisk、vbmeta、AVB footer、分区填充全部保持原偏移，
所以刷进去以后除了 kernel 之外什么都变了不了，
出问题 `fastboot flash boot 原厂boot.img` 就回去了。

---

## 2. 你要准备的三样

### 2.1 一个仓库（放这套脚本）

把本目录（`thyme-ksu/`）整个推到 GitHub，**注意 `.github/workflows/build.yml` 不能少**。

### 2.2 原厂 boot.img 的直链

boot.img 有 192 MiB，超过 GitHub 单文件 100 MiB 限制，**不要**直接 commit。
推荐：在你这个仓库建一个 Release，把 `boot.img` 当附件传上去，拿到形如

```
https://github.com/<你>/<仓库>/releases/download/v1/boot.img
```

的直链。（任何能直接下的 URL 都行，别用网盘页面链接。）

### 2.3 解锁 BL

`fastboot oem device-info` 里 `Device unlocked: true`。
没解锁的话，刷完 boot 会直接卡在"未验证"或者不启动。

---

## 3. 跑起来

仓库 → **Actions** → 左侧 `build-thyme-ksu` → **Run workflow**，填：

| 输入 | 填什么 | 说明 |
|---|---|---|
| `kernel_repo` | 默认 `https://github.com/MiCode/Xiaomi_Kernel_OpenSource` | 官方源 |
| `kernel_branch` | **留空** | 会自动从远端分支里挑 `thyme-r-oss` / `thyme-*`，日志会打印选中的 |
| `boot_img_url` | 你的 Release 直链 | 必填 |
| `boot_img_sha256` | `e51a94fc38d6360caf264ff0c2f5feaf2472e4337e4a1c02d0857ab8c9f1fcf6` | 填了会强校验 |
| `hook_mode` | `kprobe`（第一次） | 见第 6 节，先别用 manual |
| `susfs_patch_url` | 留空 | 第一阶段不开 |
| `ksu_branch` | `next` | KernelSU-Next 主线 |

首次约 40–70 分钟（冷编译 + 拉源码 + 拉 clang）。

---

## 4. 产物 & 刷入

Artifacts 里 `thyme-ksu-<run>` 包含：

- `boot-ksu.img` ← **刷这个**
- `out/arch/arm64/boot/Image` ← 纯内核，留着备用
- `out/.config` ← 实际生效配置，排查用

```bash
fastboot flash boot boot-ksu.img
fastboot reboot
```

> 这台机器如果是虚拟 A/B，`fastboot flash boot` 会自动写当前 slot；
> 若提示找不到分区，改用 `fastboot flash boot_a`。
> **不要**刷 vbmeta、不要 `-w`。

回滚（先把这个记在备忘录里）：

```bash
fastboot flash boot stock_boot.img
```

---

## 5. 开机后按顺序验证

```bash
adb shell uname -a          # 必须是 4.19.113-perf-g585f617d3342
adb shell getprop ro.boot.verifiedbootstate   # orange 正常
```

- [ ] KernelSU-Next 管理器显示「工作中」
- [ ] `adb shell su -c id` 出 uid=0
- [ ] Wi-Fi 能连、蓝牙能开、有声音、相机能拍（= vendor 模块加载成功）
- [ ] `adb shell dmesg | grep -iE "version magic|disagrees"` 为空
- [ ] 重启一次仍然正常

---

## 6. 为什么第一次是 kprobe，不是 manual hook

你原厂内核开了 `CONFIG_MODVERSIONS=y`：`/vendor/lib/modules` 里每个 `.ko`
都带着导出符号的 CRC 和 vermagic，任何 ABI 层面的扰动都会让它们拒绝加载（Wi-Fi/音频/相机全挂）。

- **kprobe 模式**：一行核心代码都不改，只是新增 `drivers/kernelsu` 目录，
  导出符号表、结构体布局、CRC 全部原封不动 → 对 vendor 模块最友好。
- **manual hook 模式**：要改 `fs/exec.c`、`fs/open.c`、`fs/read_write.c`、
  `kernel/sys.c`、`drivers/input/input.c`、`security/selinux/selinuxfs.c` 六个核心文件，
  而具体函数签名随 KernelSU 版本变动。我拿不到你这棵树 + 你这个 KSUN commit 的实际头文件，
  给不出"保证能编译"的补丁——硬写一个大概率卡在编译或 root 不生效。

所以顺序是：**先用 kprobe 把这整条链路跑通**（内核能起 / 模块能加载 / root 能拿到），
变量只剩一个；然后再换 manual hook。

### 切换到 manual hook 的步骤（第二阶段）

1. 第一次构建成功后，把产物里的 `drivers/kernelsu/include/hook.h`（Artifacts 里没有的话，
   在日志里就能看到 KSUN commit，本地 clone 同 commit 取）贴给我；
2. 我按你的实际头文件生成 `patches/ksu-manual-hook.patch`；
3. 重跑 workflow，`hook_mode` 选 `manual`。

`scripts/integrate_ksu.sh` 已经留好了接口：检测到 `patches/ksu-manual-hook.patch`
存在就打上（`git apply --3way`，冲突会保留 `.rej` 并报错）。

### SUSFS（隐藏）

同理，SUSFS 是**改核心文件**的补丁（`fs/namei.c`、`fs/stat.c`、`fs/open.c` 等），
对树版本极其敏感，且改结构体/函数有可能动到 CRC。
等第一阶段稳定后，把匹配 4.19.113 的补丁喂给 `susfs_patch_url` 即可，
workflow 会自动 `git apply` 并打开 `CONFIG_KSU_SUSFS*`。

---

## 7. 失败排查表

| 现象 | 原因 | 处理 |
|---|---|---|
| 找不到 thyme 分支 | 官方仓库分支改名/存到别的仓 | 手动填 `kernel_branch`，先用 `git ls-remote --heads <repo> \| grep thyme` 看一眼 |
| `CONFIG_KSU 没生效` | `drivers/kernelsu/Kconfig` 没被 source，或 KSUN 改了符号名 | 看日志里打印的 Kconfig symbol 列表 |
| 版本串不匹配 | Xiaomi 这棵树的 SUBLEVEL 不是 113 | 日志会打印实际版本；告诉我，我改 `CONFIG_LOCALVERSION` 对齐 |
| 编译报 `unknown type name` / 结构体缺字段 | KSUN 新版要的 4.19 API 比这棵树新 | 把报错贴给我，改用旧版 `ksu_branch`（如某个 tag） |
| 能编译但开机卡米 | 树和 ROM 版本不完全一致 | 回刷 stock，然后换源（社区 thyme 树）再试 |
| 开机了但 Wi-Fi 挂 | vendor 模块 vermagic/CRC 对不上 | `dmesg \| grep -i "version magic"` 看差异，多数是 LOCALVERSION 被动过 |
| `AVB` 报错但仍能进系统 | 正常，解锁状态忽略验证 | 无视 |

---

## 8. 本地自查（可选，Windows 就能跑）

```powershell
# 看任意 boot.img 的结构 + 抽出内核 config
python thyme-ksu\tools\bootimg.py stock_boot.img out_dir

# 只回填 kernel，验证打包逻辑
python thyme-ksu\tools\repack_boot.py stock_boot.img Image new_boot.img
```

`repack_boot.py` 会打印 `in-place` / `shift` 模式：
正常情况下永远应该是 `in-place`（新内核 ≤ 原 48 MiB）。
出现 `shift` 说明内核变大了，ramdisk 会整体后移，AVB 结构失效（解锁机仍可启动，但不推荐）。

---

## 9. 文件清单

```
thyme-ksu/
├── .github/workflows/build.yml        # 一键构建流水线
├── configs/thyme-miui-12.0.10.config  # 从你 boot.img 抽出的原厂 config（6360 行）
├── scripts/integrate_ksu.sh           # 把 KernelSU-Next 接进内核树
├── scripts/build_kernel.sh            # 编译 + 版本串/vermagic/符号三重校验
├── tools/bootimg.py                   # boot.img 解析 / 抽 config
├── tools/repack_boot.py               # Image 回填 boot.img
└── patches/                           # 第二阶段补丁放这里
```
