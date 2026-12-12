# patches/

放**手工补丁**，workflow 会自动 `git apply --3way`。

| 文件 | 用途 | 何时需要 |
|---|---|---|
| `ksu-manual-hook.patch` | 把 KernelSU 的 manual hook 调用点打进核心文件 | `hook_mode=manual` 时必需 |
| 其它 `*.patch` | 通过 `susfs_patch_url` 传 URL，更推荐 | 启用 SUSFS 时 |

## 为什么现在这个目录是空的

manual hook 要改这些文件，而每处的调用签名随 KernelSU 版本变：

```
fs/exec.c                                    do_execveat_common
fs/open.c                                    ksu_handle_faccessat
fs/read_write.c                              ksu_handle_vfs_read
kernel/sys.c                                 ksu_handle_setresuid
drivers/input/input.c                        ksu_handle_input_handle_event
security/selinux/selinuxfs.c                 ksu_handle_selinux
```

要先拿到你这棵树对应 KSUN commit 的 `drivers/kernelsu/include/hook.h` 实际声明，
才能生成"保证能编译"的补丁。见 README 第 6 节。

生成后放这里，workflow 里把 `hook_mode` 选成 `manual` 即可。
