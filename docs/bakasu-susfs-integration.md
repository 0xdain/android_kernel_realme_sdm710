> **Status: integration complete on branch `bakasu-susfs`. Production toolchain: Proton Clang 13.0.0 only.**
> Clang 22 (r584948) builds cleanly but bootloops on RMX1971 (Realme logo, immediate reboot, no adb),
> tested 2027-01-01; it is not a production toolchain.
> A clean Proton Clang 13.0.0 build of `Image.gz-dtb` and `dtbs` succeeds (`rc=0`) from the
> committed defconfig. Sections 0–2 retain the pre-implementation hook inventory and 4.9 adaptation
> analysis as implementation documentation; sections 3–8 record the approved decisions, final
> commit series, build verification, on-device verification checklist and known limitations.
>
> **Production hardening (b2/b3):** SUSFS symbol hiding and OPEN_REDIRECT are enabled, BakaSU
> `selinux_hide` is forced at boot via `CONFIG_CMDLINE_EXTEND`, the default SUSFS profile is
> documented in `docs/susfs/README.md`, and the b1 boot WARN traces are fixed. b2 removed
> IKCONFIG/IKCONFIG_PROC and bootlooped because Android 17 requires `/proc/config.gz`; b3 restores
> them while keeping IKHEADERS disabled. b3 regressed `oppo_fp_common` probe via deferred GPIO
> handling; b4 replaces that deferral with a warning-free default fp-id fallback. See
> `docs/kernel-hygiene.md` and `docs/releases/20270101-b4.md`.

# BakaSU + SUSFS v2.4.0 — Integration Guide (RedShift Kernel 4.9.337)

Target: RedShift Kernel `r5p` @ `657b1c28b9c1` (Linux 4.9.337, RMX1971/RMX1971CN, sdm670-perf_defconfig)
Integrated branch: `bakasu-susfs` (created from `r5p`; `r5p` remains at `657b1c28b9c1`, untouched)

Sources:
- BakaSU `main` @ `e2a78aaaa089afe856797f5606aef766834a5ef3` (v1.0.0-24-ge2a78aaa, 2026-12-29)
- SUSFS `gki-android12-5.10` @ `f04b9e96ff82dad507406146abe8435c5fc9d11b` (SUSFS_VERSION `v2.4.0`)
- Pristine reference: Linux 4.9.337 tarball from kernel.org

Why this document exists: BakaSU's `CONFIG_KSU_SUSFS` build checks every required call site with
`kernel/tools/inline_hook_check.mk`, and `kernel/tools/susfs_compat.mk` changes compiled code based on
whether `ksu_selinux_hide_running` appears in `security/selinux/hooks.c`. SUSFS's own inline hooks
must also be adapted from the 5.10 GKI tree to this tree's APIs. The resulting integration is
recorded below.

## 0. Tree-wide facts that affect the port

- `THREAD_INFO_IN_TASK` is selected by arm64 (`arch/arm64/Kconfig:134`), so BakaSU's
  `KSU_SUSFS` Kconfig dependency (`depends on THREAD_INFO_IN_TASK && 64BIT`) is satisfied.
- `CONFIG_KALLSYMS_ALL=y`, `CONFIG_KALLSYMS=y`, `CONFIG_MODULES=y`, `CONFIG_KPROBES=y`,
  `CONFIG_SECURITY_SELINUX=y`, `CONFIG_SECURITY_SELINUX_DEVELOP=y`, `CONFIG_COMPAT=y`,
  `CONFIG_SECCOMP=y`, `CONFIG_COMPAT_VDSO=y` are already enabled.
- This 4.9 tree is not vanilla 4.9.337. It carries OPLUS/Android backports including:
  - `struct selinux_state` + `selinux_ss` (`security/selinux/include/security.h:94`,
    `ss/services.h`), but no `struct selinux_policy`, no `policy_mutex`, no `selinux_state.ss->status_*`
    vs `state->ss->status_page/status_lock` split. BakaSU's compat layer defines
    `KSU_COMPAT_HAS_SELINUX_STATE` and `KSU_COMPAT_USE_SELINUX_STATE`; `selinuxfs_mount` and
    `struct selinux_fs_info` layout match BakaSU's 4.14–5.10 assumptions.
  - statx backport: `struct kstat.result_mask/attributes` exists, `vfs_getattr()` takes
    `(path, stat, request_mask, query_flags)`, `vfs_statx()/vfs_statx_fd()` exist, and
    `vfs_fstat()/vfs_fstatat()/vfs_stat()/vfs_lstat()` are `static inline` wrappers in
    `include/linux/fs.h:3007-3031`. `struct kstat` does **not** have `mnt_id`, and there is no
    `STATX_MNT_ID` UAPI in this tree.
  - `filename_lookup()`, `getname_flags(name, flags, empty)`, `d_alloc_parallel()`,
    `d_in_lookup()`, `d_backing_inode()`, `kvmalloc()`, `strscpy()`, `strscpy_pad()`, `kmemdup_nul()`
    exist. `dentry_open()` has the modern signature.
  - `kernel_read()` has the old 4.9 signature `(file, offset, addr, count)` (`fs/exec.c:883`).
  - fsnotify is the 4.9 API: `fsnotify_init_mark(mark, free_mark)`, `fsnotify_add_mark()`,
    `struct fsnotify_ops.handle_event(group, inode, inode_mark, vfsmount_mark, mask, data,
    data_type, file_name, cookie)`. No `handle_inode_event`, no `fsnotify_conn`.
  - SELinux `write_op[]` is `static ssize_t (*write_op[])(struct file *, char *, size_t)`
    (`security/selinux/selinuxfs.c:783`), non-const (matches BakaSU's non-KALLSYMS_ALL path too).
  - `fs/namei.c` has no `vfs_readlink()`; `readlinkat` calls `inode->i_op->readlink` directly
    (`fs/stat.c:378`), and `generic_readlink()` lives in `fs/namei.c:4881`.
  - Mount code is 4.9: `ida_get_new_above()/ida_pre_get()/ida_remove()` with cursor variables and
    locks; no `ida_alloc_min()/ida_alloc_range()`, no `fs_context`, no `vfs_create_mount()`.
  - `fs/namei.c` is upstream-4.9 path-walk structure plus OPLUS changes (see below): no `nd->state`,
    no `ND_STATE_*`, no `open_last_lookups()`. `do_last()` opens the file itself via `vfs_open()`.
  - `fs/exec.c` is upstream 4.9 plus a 4.18-style `__do_execve_file()` / `do_execveat_common()`
    split (see below). There is no `bprm_execve()`.

## 1. BakaSU-required hooks (`CONFIG_KSU_SUSFS`, inline-hook mode)

Legend: **Line** is the line in the current `r5p` tree. **Diff vs upstream 4.9** compares that
function/file against the pristine 4.9.337 tarball.

### H1 — setresuid hook
- **Site**: `kernel/sys.c`, `SYSCALL_DEFINE3(setresuid)` at line 591 (hook before `make_kuid()`).
- **Why BakaSU needs it**: `ksu_handle_setresuid(ruid, euid, suid)` (`kernel/hook/setuid_hook.c:184`)
  is the zygote/uid transition entry for BakaSU in SUSFS mode. It calls `ksu_handle_setuid()`, which
  in `handle_zygote_next_setresuid()` sets `susfs_set_current_proc_no_su()`,
  `susfs_set_current_proc_umounted()` and `susfs_set_current_proc_umounted_for_zygote_next()`, runs
  `susfs_extra_works`, disables seccomp for allowlisted apps, marks manager UID and installs the KSU
  fd. `inline_hook_check.mk` requires `ksu_handle_setresuid` in this file.
- **Diff vs upstream 4.9**: function body matches upstream except
  `ns_capable_setid()` replaces `ns_capable()` at line 619 (same change in setreuid/setuid/fsuid);
  file has unrelated OPLUS/prctl differences outside this function. No `__sys_setresuid()` helper
  exists in 4.9 (it was introduced in 4.17); upstream/SUSFS 5.10 patch uses `__sys_setresuid()`.
- **Proposed 4.9 adaptation**: declare `extern int ksu_handle_setresuid(uid_t, uid_t, uid_t);` under
  `#ifdef CONFIG_KSU_SUSFS` and call `(void)ksu_handle_setresuid(ruid, euid, suid);` directly in
  `SYSCALL_DEFINE3(setresuid)`, before `make_kuid(ns, ...)` (same semantics as BakaSU's 4.17-
  documentation and SUSFS's 5.10 hunk).

### H2 — execve hook (sucompat + preinit + post-exec su fd)
- **Site**: `fs/exec.c`, `static int __do_execve_file(int fd, struct filename *filename,
  struct user_arg_ptr argv, struct user_arg_ptr envp, int flags, struct file *file)` at line 1682;
  wrapper `do_execveat_common()` at 1846. Pre-hook after `IS_ERR(filename)` check; post-hook on all
  return paths (`out_ret:` at 1840, plus success return path must be re-routed through `out_ret`).
- **Why BakaSU needs it**: BakaSU's `ksu_handle_execveat()`/`ksu_handle_execveat_sucompat()`
  (`feature/sucompat.c:470-509`) intercept `/system/bin/su`, escape with root profile, rewrite the
  filename to `/data/adb/ksud`, set `TIF_PROC_IN_KSU_EXECVE` (61), and trigger `ksud` boot stages and
  selinux rule application on pid 1 exec. The post hook `ksu_handle_post_execveat_sucompat()` ->
  `ksu_handle_post_execve_common()` installs the su session fd (`ksu_install_su_fd()`).
  BakaSU's preinit code (`preinit/preinit.c:219,261`) swaps pid 1's
  `/system/bin/init selinux_setup` exec to the embedded runner via `ksu_setup_preinit_file()` and
  restores/rolls back in `ksu_preinit_handle_post_execveat()`. `inline_hook_check.mk` requires
  `ksu_handle_execveat` in this file, and `kernel_compat.mk` checks for the substring
  `ksu_handle_post_execve` in `fs/exec.c` to decide whether to register the LSM
  `bprm_committed_creds` fallback; keeping `ksu_handle_post_execveat_sucompat` there matches that
  check so BakaSU does **not** double-install the fd through LSM.
- **Diff vs upstream 4.9**: the tree replaces upstream's direct `do_execveat_common()` with
  `__do_execve_file(...)` (a 4.18-style backport) plus a thin `do_execveat_common()` wrapper and an
  exported `do_execve_file()` helper; `bprm_execve()` (5.9+) does not exist; `exec_binprm()` is at
  line 1657; `inode_permission2()` at 1308 is an OPLUS mount-aware change. SUSFS 5.10 patch targets
  `bprm_execve()`/`do_execveat_common()` with `struct user_arg_ptr` and 5.10 return structure, so it
  cannot apply.
- **Proposed 4.9 adaptation**: port the SUSFS/BakaSU exec logic into `__do_execve_file()`:
  - skip when `filename == NULL` (kernel `do_execve_file()` path has no user filename) and when
    `susfs_is_current_proc_no_su()`;
  - when `ksu_su_compat_enabled` (already a static key on 4.9, `KSU_COMPAT_USE_STATIC_KEY`) choose
    `ksu_handle_execveat()` while `susfs_is_sdcard_android_data_not_decrypted` is set, else
    `ksu_handle_execveat_sucompat()`;
  - pid 1 preinit block mirroring SUSFS's `#ifndef KSU_NO_PREINIT` logic (guard with
    `current->pid == 1`, `fd == AT_FDCWD || !(flags & AT_EMPTY_PATH)`);
  - convert the success path and error paths to a single `out_ret` path that calls
    `ksu_handle_post_execveat_sucompat(&fd, &filename, &argv, &envp, &flags, &retval)` when
    `is_su_session`, and `ksu_preinit_handle_post_execveat()` when `is_ksu_preinit_session`, before
    `putname(filename)`.
  - Keep the call/declaration name `ksu_handle_post_execveat_sucompat` so
    `kernel_compat.mk` still suppresses `KSU_COMPAT_NO_POST_EXECVE_HOOK`.
- **Open risk**: if BakaSU's preinit runner fails to build (`KSU_NO_PREINIT` is added only to
  `kernelsu` objects in `preinit_runner.mk`, while `fs/exec.c` is not compiled with that define),
  the calls above would be unresolved. The tree does have `headers_install`; plan is to verify
  preinit builds and, if it must be disabled, define `KSU_NO_PREINIT` consistently for `fs/exec.c`
  rather than silently dropping hooks.

### H3 — faccessat hook (sucompat)
- **Site**: `fs/open.c`, `SYSCALL_DEFINE3(faccessat)` at line 363; `retry:` label at 413 and
  `user_path_at()` at 414.
- **Why BakaSU needs it**: for allowed UIDs, BakaSU's `ksu_handle_faccessat()` (`CONFIG_KSU_SUSFS`
  variant, `feature/sucompat.c:515`) rewrites `filename->name` from `/system/bin/su` to
  `/system/bin/sh` when `/data/adb/ksud` exists, so `access()` probing `su` succeeds without exposing
  the real binary. `inline_hook_check.mk` requires `ksu_handle_faccessat` in this file.
- **Diff vs upstream 4.9**: 4.9 implements the whole syscall directly in `SYSCALL_DEFINE3(faccessat)`
  (no `do_faccessat()` helper; 5.10's SUSFS hunk targets `do_faccessat()`). The tree also replaces
  `inode_permission(inode, mode | MAY_ACCESS)` at line 431 with OPLUS's
  `inode_permission2(mnt, inode, mode | MAY_ACCESS)`. File also has OPLUS `do_truncate2` /
  `notify_change2` and `close_range` backports.
- **Proposed 4.9 adaptation**: inside the existing retry loop, allocate
  `struct filename *fname = getname_flags(filename, lookup_flags, NULL)`; check
  `susfs_is_current_proc_no_su()`; when `static_branch_likely(&ksu_su_compat_enabled)` and
  `__ksu_is_allow_uid_for_current(current_uid().val)`, call
  `ksu_handle_faccessat(&dfd, &fname, &mode, NULL)`; then use
  `filename_lookup(dfd, fname, lookup_flags, &path, NULL)` (which consumes `fname`). Preserve the
  OPLUS `mnt = path.mnt` / `inode_permission2()` path and the `retry_estale` loop. Check error paths
  so `fname` is not leaked (4.9 `filename_lookup()` puts it on all paths).

### H4 — read hook (init.rc injection)
- **Site**: `fs/read_write.c`, `SYSCALL_DEFINE3(read)` at line 584 (call before `fdget_pos` or right
  after entry, as long as `fd` is available).
- **Why BakaSU needs it**: BakaSU intercepts init's first read of `/init.rc` or
  `/system/etc/init/hw/init.rc` to insert KSU's init.rc snippet and module init.rc, then proxies
  `file->f_op->read`/`read_iter` (`runtime/ksud_integration.c:600-771`). It gates this with the
  `ksu_is_init_rc_hook_enabled` static key defined under `CONFIG_KSU_SUSFS`
  (`runtime/ksud_integration.c:108`). `inline_hook_check.mk` requires `ksu_handle_sys_read` in
  `fs/read_write.c`; `fs/stat.c` separately needs `ksu_handle_vfs_fstat` to spoof the init.rc size.
- **Diff vs upstream 4.9**: `SYSCALL_DEFINE3(read)` is byte-identical to upstream 4.9.337 (the file
  differs elsewhere: 125 diff lines, e.g. old `kernel_read`/`kernel_write` wrappers). 5.10 SUSFS
  hooks `ksys_read()`/`SYSCALL_DEFINE3(read)` around a helper; 4.9 has no `ksys_read()`.
- **Prototype mismatch to resolve**: SUSFS v2.4.0's 5.10 patch declares
  `extern void ksu_handle_sys_read(unsigned int fd);` (1 arg), but BakaSU main defines
  `int ksu_handle_sys_read(unsigned int fd, char __user **buf_ptr, size_t *count_ptr)`
  (`runtime/ksud_integration.c:764`; it ignores the last two under `CONFIG_KSU_SUSFS`). **Recommended
  fix**: declare BakaSU's 3-arg prototype in `fs/read_write.c` and call
  `ksu_handle_sys_read(fd, &buf, &count);` under the static-key guard. No BakaSU changes, no UB from
  mismatched prototypes.

### H5 — stat hooks (sucompat + init.rc size + SUSFS kstat)
- **Sites**:
  - `fs/stat.c:129` `vfs_statx_fd()` — call `ksu_handle_vfs_fstat(fd, &stat->size)` after
    `vfs_getattr()` under `ksu_is_init_rc_hook_enabled` (this is the 4.9 replacement for the
    `vfs_fstat()` hunk; `vfs_fstat()` is an inline wrapper in `include/linux/fs.h:3028` that calls
    `vfs_statx_fd()`).
  - `fs/stat.c:162` `vfs_statx()` — convert `user_path_at()` at line 181 to
    `getname_flags()` + `filename_lookup()` so `ksu_handle_stat(&dfd, &fname, &flags)` gets a
    `struct filename **` and can rewrite `/system/bin/su` -> `/system/bin/sh` (same gating as H3).
  - `fs/stat.c:378` `readlinkat` / `fs/namei.c:4881` `generic_readlink` — needed for SUSFS
    open_redirect readlink spoofing (see S7); 4.9 has no `vfs_readlink()`.
  - `fs/stat.c:66` `vfs_getattr_nosec` / `generic_fillattr` — SUSFS `SUS_KSTAT` spoofing point.
  - `fs/stat.c:562` `SYSCALL_DEFINE5(statx)` — clear SUSFS private result_mask bits before
    `statx_set_result()`.
- **Why BakaSU needs it**: BakaSU's SUSFS-mode `ksu_handle_stat()` (`feature/sucompat.c:589`) takes
  `struct filename **` and rewrites `su` to `sh` for stat-family calls; `ksu_handle_vfs_fstat()`
  (`runtime/ksud_integration.c:677`) adds the injected init.rc length to the reported size so init's
  stat-size check matches its proxied read. `inline_hook_check.mk` requires both
  `ksu_handle_stat` and `ksu_handle_vfs_fstat` in `fs/stat.c`.
- **Diff vs upstream 4.9**: major backport differences:
  - statx: tree has `result_mask`, `attributes`, 4-arg/2-arg `vfs_getattr*`, `vfs_statx`,
    `vfs_statx_fd`, `sys_statx`; `vfs_fstat`/`vfs_fstatat` are inline wrappers in `include/linux/fs.h`,
    not out-of-line functions in `fs/stat.c` (upstream/SUSFS patch edits `vfs_fstat()` in
    `fs/stat.c`).
  - `struct kstat` has no `mnt_id` and UAPI has no `STATX_MNT_ID`; SUSFS 5.10 patch assignments to
    `stat->mnt_id` and `STATX_MNT_ID` must be dropped (the `spoofed_mnt_id` field in SUSFS's own
    tables still works for proc fdinfo paths).
  - `inode_operations.getattr` already has the modern `(const struct path *, struct kstat *, u32,
    unsigned int)` prototype, so the SUSFS 5.10 getattr wrapper logic fits with minimal changes.
  - `ksu_handle_stat` for `CONFIG_KSU_SUSFS` takes `struct filename **`; BakaSU's non-SUSFS variant
    (user pointer) is not used.
- **Proposed adaptation**: edit `vfs_statx_fd()` directly for the fstat hook; convert `vfs_statx()`
  lookup to `getname_flags`/`filename_lookup`; add `SUS_KSTAT` logic in `vfs_getattr_nosec()` and
  clear `STATX_SUS_KSTAT(_FUSE)` bits in `vfs_statx()` before returning / in `statx_set_result`;
  hook `readlinkat` (and `generic_readlink`) for open_redirect.

### H6 — reboot supercall hook
- **Site**: `kernel/reboot.c`, `SYSCALL_DEFINE4(reboot)` at line 280 (hook at entry, before the
  capability/magic checks).
- **Why BakaSU needs it**: BakaSU's supercall transport is `sys_reboot` with
  `KSU_INSTALL_MAGIC1/2` (install fd) and `SUSFS_MAGIC` for all `ksu_susfs` commands
  (`supercall/supercall.c:111`, `supercall/dispatch.c:1115`). `ksu_handle_sys_reboot()` returns
  `-EINVAL` for foreign magic (fall through to real reboot) and `0` for handled requests (swallow
  reboot). `inline_hook_check.mk` requires `ksu_handle_sys_reboot` in `kernel/reboot.c`.
- **Diff vs upstream 4.9**: `kernel/reboot.c` is byte-identical to upstream 4.9.337.
- **Proposed adaptation**: copy SUSFS 5.10 hunk verbatim (with `extern int
  ksu_handle_sys_reboot(int, int, unsigned, void __user **);` under `#ifdef CONFIG_KSU_SUSFS`):
  `ret = ksu_handle_sys_reboot(magic1, magic2, cmd, &arg); if (ret) goto orig_flow; return ret;
  orig_flow:`.

### H7 — input event hook (volume keys)
- **Site**: `drivers/input/input.c`, `input_handle_event()` at line 380 (after
  `input_get_disposition()`, before random/handler dispatch; matches SUSFS 5.10 placement).
- **Why BakaSU needs it**: `ksu_handle_input_handle_event()` counts volume-down/up presses to detect
  a user-requested recovery/bootloader sequence (`runtime/ksud_integration.c:789`) and is controlled
  by `ksu_is_input_hook_enabled` (defined under `CONFIG_KSU_SUSFS`). `inline_hook_check.mk` requires
  this symbol in `drivers/input/input.c`.
- **Diff vs upstream 4.9**: `drivers/input/input.c` is byte-identical to upstream 4.9.337.
- **Proposed adaptation**: SUSFS 5.10 hunk applies directly: extern static key + 3-pointer prototype;
  call `ksu_handle_input_handle_event(&type, &code, &value)` under
  `static_branch_unlikely(&ksu_is_input_hook_enabled)`; add `<linux/jump_label.h>` if not
  transitively included.

### H8 — BakaSU LSM hooks (registered from BakaSU, no kernel file edit)
- **Site**: no direct edit required; BakaSU `hook/lsm_hooks.c:111-139` registers via
  `security_add_hooks()`.
- **Why needed**: `inode_rename` -> `ksu_handle_rename()` (watches `/data/system/packages.list.tmp`
  rename to detect/refresh manager and prune allowlist; under SUSFS it defers via `task_work` so
  sucompat data reads work); `key_permission` -> captures init's session keyring for `ksu_cred`.
- **Tree vs upstream**: this tree has the 4.10+ 3-argument `security_add_hooks(hooks, count, "ksu")`
  and `char *lsm_names` (`security/security.c:419`, `include/linux/lsm_hooks.h:1485`);
  `kernel_compat.mk` detects `KSU_COMPAT_REQUIRE_PROVIDE_LSM_NAME` and BakaSU selects the 3-arg
  call. LSM hook list support exists (`struct security_hook_list`, arrays in `selinux_hooks[]`).
- **Note**: `bprm_committed_creds` fallback is intentionally *not* enabled because H2 places
  `ksu_handle_post_execveat_sucompat` in `fs/exec.c` (see H2). No kernel source change needed here.

### H9 — SELinux hide integration (BakaSU feature + SUSFS hooks)
- **Sites**: `security/selinux/hooks.c` (add `ksu_selinux_hide_running` marker + wrappers for
  `inode_setxattr`, `inode_post_setxattr`, `setprocattr`), `security/selinux/selinuxfs.c`
  (`sel_open_handle_status`, `sel_write_context`, `sel_write_access`, `write_op[]`),
  `security/selinux/ss/services.c` (context-to-sid / compute-av helpers and policy seqno),
  `security/selinux/avc.c` (AVC log spoofing), `security/selinux/ss/status.c` (status-page updates).
- **Why BakaSU needs it**:
  - `tools/susfs_compat.mk` greps `security/selinux/hooks.c` for `ksu_selinux_hide_running`. If
    present, BakaSU compiles `selinux_hide_susfs.c` (manual `write_op[SEL_ACCESS]` hook) and makes
    `ksu_selinux_hide_running`, `ksu_selinux_hide_enabled`, `fake_status`,
    `fake_status_initialize_key` and `initialize_fake_status` non-static; if absent it falls back to
    `selinux_hide_auto.c`, which patches SELinux internals differently. The SUSFS 5.10 patch adds
    this extern and the handle_* wrappers; keeping that contract lets BakaSU use its SUSFS-native
    path.
  - `ksu_selinux_hide_running` gates `susfs_selinux_inode_setxattr/post_setxattr/setprocattr` and
    the fake status page/selinuxfs access spoof for app UIDs.
  - `selinux_hide_susfs.c` resolves `write_op` via kallsyms (`CONFIG_KALLSYMS_ALL=y`) and patches
    entry `[SEL_ACCESS]`; `selinux_hide.c:239-317` uses `selinux_state.ss->status_lock/status_page`
    through `KSU_COMPAT_USE_SELINUX_STATE` (tree matches).
- **Diff vs upstream 4.9**: this tree's SELinux is an Android-common selinux_state backport:
  - `struct selinux_state` has `avc` and `ss`; `struct selinux_ss` owns `policydb`, `sidtab`
    pointer, `policy_rwlock`, `latest_granting`, `map`, `status_page`, `status_lock`. No
    `selinux_policy` / `policy_mutex` / per-state `status_page` fields.
  - `selinux_initialized(&selinux_state)`, `has_cap_mac_admin()`, `inode_owner_or_capable(inode)`,
    `backing_inode_security()`, `ptrace_parent_sid()`, `current_is_single_threaded()` all exist with
    4.9-compatible signatures; `selinux_inode_setxattr()`/`post_setxattr()`/`setprocattr()` prototypes
    match the 5.10 SUSFS wrappers (no `mnt_userns`/`mnt_idmap`).
  - `selinux_hooks[]` uses `LSM_HOOK_INIT` already; swap entries under `CONFIG_KSU_SUSFS`.
  - `selinuxfs.c` uses `fsi->state`; status page from `selinux_kernel_status_page(fsi->state)`;
    `sel_write_context`/`sel_write_access` use `fse->state` and global `selinux_state` in
    `avc_has_perm`.
  - `services.c` has `security_load_policy()` (not `selinux_policy_commit()`), scalar
    `state->ss->latest_granting`, `security_set_bools(state, len, values)` (int len), and
    `string_to_context_struct()` / `mls_context_to_sid(pol, oldc, p, ctx, sidtabp, def_sid)` in
    4.9 style; SUSFS's `selinux_policy`-based helper copy must be rewritten against
    `state->ss->policydb/sidtab` + `read_lock(&state->ss->policy_rwlock)`.
  - `avc.c` 4.9 uses `avc_dump_query(ab, state, ssid, tsid, tclass)` called from
    `avc_audit_post_callback`; SUSFS's 5.10 patch modifies `avc_audit_post_callback` where `sad` is
    available. Adaptation: inject the tsid/tcontext spoof in `avc_dump_query()` (or pass a spoofed
    tsid from `avc_audit_post_callback`), using BakaSU's exported `susfs_ksu_sid`,
    `susfs_priv_app_sid` and SUSFS's static key.
  - `status.c` uses `state->ss->status_page/status_lock` and currently increments sequence for all
    updates; add `susfs_is_current_ksu_domain()` early-return branches with proper unlock.
- **Proposed adaptation**: port SUSFS wrappers to `selinux_state`/`selinux_ss`, use
  `&selinux_state` in `avc_has_perm`/`security_validate_transition`, rewrite helper functions in
  `services.c` with `state->ss`, keep `ksu_selinux_hide_running` extern in `hooks.c` so BakaSU's
  `susfs_compat.mk` selects `selinux_hide_susfs.c`. Add fake status/`write_op` wrappers in
  `selinuxfs.c`. This is detailed in section 2/S12.

## 2. SUSFS v2.4.0 inline hooks and 4.9 adaptations

### S1 — SUSFS core (`fs/susfs.c`, `include/linux/susfs.h`, `include/linux/susfs_def.h`, `fs/Makefile`)
- **Why**: provides all SUSFS command handlers, tables, static keys and helper hooks used by the
  call sites below; BakaSU's `supercall/dispatch.c` calls the `susfs_*` command handlers and
  `supercall.c` advertises `SUSFS_VERSION`.
- **Tree vs upstream / 4.9 adaptations needed**:
  - `kernel_read(fp, buf, size, &pos)` -> 4.9 `kernel_read(fp, pos, buf, size)`.
  - fsnotify sdcard monitor: rewrite from 5.10 `fsnotify_alloc_group(&ops, 0)` /
    `fsnotify_init_mark(m, group)` / `fsnotify_add_inode_mark()` / `.handle_inode_event` to 4.9
    `fsnotify_alloc_group(&ops)`, `fsnotify_init_mark(m, fsnotify_free_mark)`,
    `fsnotify_add_mark(m, group, inode, NULL, 0)`, and `.handle_event(group, inode, inode_mark,
    vfsmount_mark, mask, data, data_type, file_name, cookie)`. 4.9 does have
    `FS_EVENT_ON_CHILD | FS_ISDIR | FS_OPEN_PERM` (`include/linux/fsnotify_backend.h:43-55`); match
    "Android" from `file_name` or the event path as appropriate.
  - `strscpy`, `kvmalloc`/`kvfree`, `kmemdup_nul`, `DEFINE_SRCU`, `DEFINE_STATIC_KEY_*`,
    `d_backing_inode`, `get_fuse_inode` (`fs/fuse/fuse_i.h: struct fuse_inode { struct inode inode;
    ... }`, so `fi->inode.i_mapping` works), `kfree_rcu` all exist on this tree.
  - `DEFINE_STATIC_KEY_TRUE/FALSE` and `static_branch_*` exist (modern static-key interface).
  - Verify/free bit choices: `TIF_PROC_UMOUNTED=33`, `TIF_PROC_NO_SU=34`,
    `TIF_PROC_UMOUNTED_FOR_ZYGOTE_NEXT=35` and BakaSU's `TIF_PROC_IN_KSU_EXECVE=61` are above
    arm64 4.9's highest used TIF (25, `arch/arm64/include/asm/thread_info.h:77-94`).
    `AS_FLAGS_SUS_MAP=39` etc. are free on 64-bit `mapping->flags` (enum only uses 0–5).
    `VFSMOUNT_MNT_FLAGS_KSU_UNSHARED_MNT=0x80000000` is free on 4.9 `mnt_flags` (highest
    `MNT_UMOUNT=0x8000000`).
  - `ND_STATE_*`/`ND_FLAGS_*` are not present in 4.9; add a `state` field or reuse a free nd flag
    (see S6).
  - `kernel_type` config: `CONFIG_KSU_SUSFS` is a `tristate` dep in BakaSU Kconfig; all SUSFS code
    must be compiled only when `CONFIG_KSU_SUSFS=y`.
  - `#include "fuse/fuse_i.h"` resolves from `fs/` as `fs/fuse/fuse_i.h`.
  - `susfs_switch_to_ksu_domain()` calls BakaSU's `setup_selinux()` and `ksu_cred`; both are global
    on this tree.

### S2 — `fs/namei.c` SUS_PATH + OPEN_REDIRECT
- **Sites** (r5p): `lookup_dcache()` 1609, `lookup_real()` 1637, `__lookup_hash()` 1656,
  `lookup_fast()` 1671, `lookup_slow()` 1763, `walk_component()` 1889, `link_path_walk()` 2176,
  `lookup_last()` 2386, `lookup_open()` 3266, `do_last()` 3399, `do_tmpfile()` 3592,
  `do_o_path()` 3650, `path_openat()` 3662, `generic_readlink()` 4881.
- **Why**: `SUS_PATH` hides added paths (inode mapping flag + fake qstr retry) from user apps in
  lookup/open/getdents/stat; `OPEN_REDIRECT` redirects open/o_path/tmpfile/readlink of a target
  inode to a spoofed filename for configured UID schemes.
- **Diff vs upstream 4.9 / 5.10 SUSFS**:
  - 4.9 has no `nameidata.state` / `ND_STATE_LOOKUP_LAST` / `ND_STATE_OPEN_LAST` /
    `ND_FLAGS_LOOKUP_LAST`; add `unsigned int state` to `struct nameidata` (`fs/namei.c:525`) and
    initialize it in `set_nameidata()`.
  - 4.9 `lookup_slow()` already uses `d_alloc_parallel()` and `again:`, matching the 5.10 shape
    closely; however it has no `ND_FLAGS_LOOKUP_LAST` bridge (`walk_component()` needs to set
    `nd->flags |= ND_FLAGS_LOOKUP_LAST` when `nd->state & ND_STATE_LOOKUP_LAST` before calling
    `lookup_slow()`).
  - 4.9 `__lookup_hash()` calls `lookup_dcache()` then `d_alloc()` + `lookup_real()` (no retry loop);
    add SUS_PATH fake-qstr retry around it.
  - 4.9 has no `open_last_lookups()`: `do_last()` is the final-component routine and opens the file
    itself. Set `nd->state |= ND_STATE_OPEN_LAST` at the top of `do_last()` and apply the
    `lookup_fast`/`lookup_open` SUS_PATH logic there. 4.9 `do_last()` calls `vfs_open()` inside
    itself, so the 5.10 `path_openat()` post-lookup open_redirect trick (which runs before
    `do_open()` in 5.10) cannot be copied literally. Proposed adaptation: resolve the redirected
    path in `do_last()` at `finish_open`/`finish_lookup` (before `may_open`/`vfs_open`) using
    `susfs_open_redirect_spoof_do_sys_openat()` + `filename_lookup(nd->dfd, fake_filename,
    lookup_flags, &fake_path, NULL)` and swap `nd->path`/`nd->inode`; keep the `do_tmpfile()` and
    `do_o_path()` direct hooks (their signatures on 4.9 match the 5.10 logic closely: `do_tmpfile`
    has an extra `int *opened`, `do_o_path` is identical).
  - 4.9 has no `vfs_readlink()`; hook `readlinkat()` (`fs/stat.c:378`, before
    `inode->i_op->readlink`) and `generic_readlink()` (`fs/namei.c:4881`) for open_redirect readlink
    spoofing.
  - Tree OPLUS changes at these sites: `inode_permission2(mnt, ...)` in `may_lookup`/`link_path_walk`
    and create/delete helpers; `success_walk_trace()`; `security_inode_post_create`; `READ_ONCE(
    inode->i_link)`; `vfs_*2()` mount-aware helpers. None conflict with the lookup hooks, but hook
    edits must preserve them (e.g. use `d_backing_inode()`, keep `inode_permission2`).
  - `link_path_walk()` in 4.9 has a different local layout; add the `nd->path.dentry` SUS_PATH check
    at the top of the per-component loop as in 5.10.
  - `lookup_open()` 4.9 is structurally close to 5.10 but has no `ND_STATE_OPEN_LAST` wait; add the
    `found_sus_path`/fake-qstr retry logic.

### S3 — `fs/open.c` sucompat faccessat (with H3)
- Covered in H3. `do_faccessat()` helper does not exist; adapt in `SYSCALL_DEFINE3(faccessat)`.

### S4 — `fs/stat.c` (with H5) SUS_KSTAT + sucompat
- **Sites**: `vfs_getattr_nosec()` 66, `vfs_statx_fd()` 129, `vfs_statx()` 162, `statx` 562,
  `readlinkat()` 378.
- **Why/adaptation**: use `result_mask` bits `STATX_SUS_KSTAT`/`STATX_SUS_KSTAT_FUSE` to flag spoofed
  entries from `susfs_is_inode_sus_kstat()`; call
  `susfs_sus_kstat_spoof_generic_fillattr()` after filesystem `getattr()` or `generic_fillattr()`;
  clear private bits before returning from `statx`; drop `stat->mnt_id` assignments (field absent).
  For sucompat, hook `vfs_statx()` with `getname_flags`/`filename_lookup`; hook `vfs_statx_fd()` for
  `ksu_handle_vfs_fstat`; keep tree's `inode_operations.getattr(path, stat, mask, flags)`.

### S5 — `fs/statfs.c` SUS_KSTAT + SUS_MOUNT
- **Sites**: `statfs_by_dentry()` 49, `vfs_statfs()` 66. File is identical to upstream 4.9.337.
- **Adaptation**: add `statfs_by_dentry_wrapper()` / `calculate_f_flags_wrapper()`,
  `susfs_statfs_by_dentry()` and hook `vfs_statfs()` for `SUS_KSTAT` (`susfs_is_inode_sus_kstat`,
  `susfs_sus_kstat_spoof_vfs_statfs`) and `SUS_MOUNT` (`susfs_is_current_proc_umounted`,
  `susfs_get_non_sus_vfsmnt_from_vfsmnt`); 4.9 has the same `statfs_by_dentry`,
  `calculate_f_flags`, `d_backing_inode`, `security_sb_statfs` APIs. `path` is non-const in 4.9.

### S6 — `fs/readdir.c` + `fs/compat.c` SUS_PATH
- **Sites**: `fs/readdir.c` `fillonedir()` 124, `filldir()` 199, `filldir64()` 289 (and their
  syscall wrappers at 157/248/334); `fs/compat.c` `compat_filldir()` 905,
  `compat_filldir64()` 994 (and compat syscalls at 951/1040).
- **Why**: hide SUS_PATH entries from `getdents`/`getdents64`/`old_readdir` for both native and
  32-bit apps (4.9 places compat getdents in `fs/compat.c`, unlike 5.10 where it lives in
  `fs/readdir.c`).
- **Diff vs upstream 4.9**: both files are byte-identical to pristine 4.9.337; callbacks use old
  `__put_user`/`copy_to_user` loops (no `user_write_access_begin()` API). Add `struct super_block
  *sb` to each callback, initialize from `f.file->f_inode->i_sb`, and in each fill callback do
  `inode = ilookup(buf->sb, ino); if (inode) { if (susfs_is_inode_sus_path(inode)) { iput(inode);
  return 0; } iput(inode); }`. `ilookup()` exists. Respect `__ARCH_WANT_OLD_READDIR` and
  `__ARCH_WANT_COMPAT_SYS_GETDENTS64` guards as in 4.9.

### S7 — open_redirect proc readlink + sus_map proc maps
- **Sites**: `fs/proc/base.c` `do_proc_readlink()` 1837 and `proc_map_files_readdir()` 2335
  (tree differs from upstream 4.9 in unrelated OPLUS code and OPLUS proc additions; target
  functions are 4.9-shaped); `fs/proc/task_mmu.c` `show_map_vma()` 351, `show_smap()` 798 (rollup
  mode backported), `pagemap_read()` 1540.
- **Why**: open_redirect spoofs `/proc/<pid>/fd/<n>` readlink and map file names; `SUS_MAP` hides
  maps/smaps/smaps_rollup/map_files/pagemap entries for flagged inodes.
- **Diff/adaptation**:
  - `do_proc_readlink()` uses `d_path` normally; insert the SUSFS
    `SUSFS_IS_INODE_OPEN_REDIRECT(path->dentry->d_inode)` branch before `d_path`, copying
    `susfs_open_redirect_spoof_do_proc_readlink()` output and jumping to `out` (4.9 has same
    `tmp` page and `len` logic).
  - `proc_map_files_readdir()` loop: skip `SUSFS_IS_INODE_SUS_MAP(file_inode(vma->vm_file))`.
  - `show_map_vma()` 4.9 takes `(m, vma, is_pid)` and uses `seq_file_path()` at the end; add
    open_redirect path construction before standard header? 5.10 patch emits custom header/name; on
    4.9 use `show_vma_header_prefix()` + `seq_file_path`/spoofed path and `seq_pad`/`seq_puts`; skip
    SUS_MAP; apply SUS_KSTAT dev/ino spoof.
  - `show_smap()` 4.9 already has `rollup_mode`/`last_vma` from a 4.9-family backport; add SUS_MAP
    skip in the per-vma path and rollup accumulation (mirror 5.10 `show_smaps_rollup()` logic at the
    two `smap_gather_stats()` call points), and skip `show_map_vma()` for hidden vmas.
  - `pagemap_read()` 4.9 uses `down_read(&mm->mmap_sem)` (no `mmap_read_lock_killable()`); after
    locking, `vma = find_vma(mm, start_vaddr); if (vma && vma->vm_file &&
    SUSFS_IS_INODE_SUS_MAP(file_inode(vma->vm_file))) goto bypass_orig_flow;` then
    `walk_page_range(start_vaddr, end, &pagemap_walk)` (4.9 signature, no mm arg).
  - `fs/proc/base.c`/`task_mmu.c` include vendor OPLUS changes; preserve them.

### S8 — `fs/proc/fd.c` and `fs/notify/fdinfo.c` SUS_MOUNT/SUS_KSTAT
- **Sites**: `fs/proc/fd.c` `seq_show()` 19; `fs/notify/fdinfo.c` `show_fdinfo()` 26,
  `inotify_fdinfo()` 74, `fanotify_fdinfo()` 120.
- **Tree vs upstream**: `fs/proc/fd.c` is identical to upstream 4.9.337 (its fdinfo prints
  `pos/flags/mnt_id` only, no `ino:` line). `fs/notify/fdinfo.c` is identical to upstream except an
  OPLUS `FAN_ENABLE_AUDIT` addition in `fanotify_fdinfo`.
- **Adaptation**:
  - `proc/fd.c`: add SUS_KSTAT spoof branch (spoof mnt_id; do not add an `ino:` line because 4.9
    doesn't print one — avoid making spoofed entries distinguishable) and SUS_MOUNT branch using
    `d_path`/`kern_path` + `susfs_get_non_sus_mnt_id_from_mnt()`; 4.9 `file->f_path` and
    `real_mount()->mnt_id` exist.
  - `fdinfo.c`: 4.9 API passes only `mark`; for SUS_KSTAT use `mark->inode`/`igrab` (already used)
    and spoof ino/dev via `susfs_sus_kstat_spoof_inotify_fdinfo()`. For SUS_MOUNT, thread `struct
    file *f` through `show_fdinfo`/`inotify_fdinfo` as upstream does, and use the inode/mount data
    available in 4.9 (`mark->inode`, `real_mount(file->f_path.mnt)`) with the same fallback logic;
    preserve the OPLUS fanotify audit flag.
  - `fs/proc/task_mmu.c` + proc fd info also touch `show_map_vma` etc. from S7.

### S9 — `fs/proc_namespace.c` SUS_MOUNT
- **Sites**: `show_vfsmnt()` 94, `show_mountinfo()` 130, `show_vfsstat()` 194, `mounts_open_common()`
  239, `mounts_open()` 304, `mountinfo_open()`, `mountstats_open()`.
- **Tree vs upstream**: 24 diff lines only — OPLUS `show_options2` callbacks added in
  `show_vfsmnt()` and `show_mountinfo()`.
- **Adaptation**: add `susfs_show_vfsmnt/mountinfo/vfsstat()` copies that return 0 for
  `r->mnt_id >= DEFAULT_KSU_MNT_ID` and otherwise mirror 4.9 show functions (including OPLUS
  `show_options2`), add static-key checks in the three open functions
  (`susfs_is_hide_sus_mnts_for_non_su_procs_enabled`, `!susfs_is_current_ksu_domain()`). 4.9 uses
  `sb->s_flags & MS_RDONLY` already; `__mnt_is_readonly`, `seq_path_root`, `show_type`,
  `get_dominating_id` exist.

### S10 — `fs/namespace.c` + `fs/super.c` SUS_MOUNT
- **Sites**: `mnt_alloc_id()` 103, `mnt_free_id()` 120, `mnt_alloc_group_id()` 135,
  `alloc_vfsmnt()` 204, `__lookup_mnt()` 644, `clone_mnt()` 1033, `do_new_mount()` 2588,
  `copy_mnt_ns()` 2994; `fs/super.c` `get_anon_bdev()` 925.
- **Tree vs upstream 4.9 / adaptation**:
  - 4.9 uses `DEFINE_IDA` + `ida_pre_get()`/`ida_get_new_above()` with `mnt_id_start` /
    `mnt_group_start` cursors and a spinlock; no `ida_alloc_min/range`. Add helpers that allocate
    from `DEFAULT_KSU_MNT_ID` / `DEFAULT_KSU_MNT_GROUP_ID` **without** advancing the normal
    `*_start` cursors (so normal mounts stay low), and mark unshared cloned mounts with
    `VFSMOUNT_MNT_FLAGS_KSU_UNSHARED_MNT` so `mnt_free_id()` skips `ida_remove()` for them.
  - 4.9 has no `fs_context`/`vfs_create_mount()`; mount creation flows through `vfs_kern_mount()` ->
    `alloc_vfsmnt()` (and submounts through `clone_mnt()`). Apply the KSU-domain/decryption static-key
    decisions inside `alloc_vfsmnt()` and `clone_mnt()` (4.9's alloc has extra initialization:
    `mnt->mnt.data = NULL`, `mnt_fsnotify_marks`, `init_fs_pin`, `mnt_umount`); factor a shared
    allocator instead of duplicating and missing 4.9 init.
  - Add `CL_COPY_MNT_NS` (free bit above `CL_COPY_MNT_NS_FILE` 0x80) and set it in `copy_mnt_ns()`
    for the KSU-unshared clone ID reuse path. For concurrent clone of old high-id mounts
    (`old->mnt_id >= DEFAULT_KSU_MNT_ID`) allocate a new high mnt_id as 5.10 does.
  - `__lookup_mnt()`: add SUS_MOUNT branch for `susfs_is_current_proc_umounted()` returning only
    mounts with `mnt_id < DEFAULT_KSU_MNT_ID`.
  - `fs/super.c:get_anon_bdev()`: 4.9 uses `ida_pre_get()`/`ida_get_new_above()` + spinlock +
    `unnamed_dev_start`; add KSU-domain branch allocating above `DEFAULT_KSU_MNT_MINOR_DEV` (4096)
    while `susfs_is_sdcard_android_data_not_decrypted` is set, without advancing
    `unnamed_dev_start`.
  - Export/define `susfs_get_non_sus_mnt_id_from_mnt()` and
    `susfs_get_non_sus_vfsmnt_from_vfsmnt()` at end of `fs/namespace.c` (4.9 `real_mount`,
    `lock_mount_hash`, `mntget`, `dget` exist; keep `mnt_id` spoof semantics).

### S11 — priority UID filter (`block/ioprio.c`, `kernel/sys.c`)
- **Sites**: `block/ioprio.c` `SYSCALL_DEFINE3(ioprio_set)` 61, `SYSCALL_DEFINE2(ioprio_get)` 181;
  `kernel/sys.c` `SYSCALL_DEFINE3(setpriority)` 186, `SYSCALL_DEFINE2(getpriority)` 256.
- **Why**: hide configured app UIDs from unprivileged app UID enumeration via
  `ioprio_get/set` and `get/setpriority` (side-channel mitigation).
- **Diff/adaptation**: `block/ioprio.c` and `kernel/sys.c` priority functions match upstream 4.9.337
  (except `ns_capable_setid` elsewhere in sys.c). 4.9 `ioprio_get` lacks the `uid_valid()` check
  present in 5.10; keep tree's structure and insert
  `if (current_uid().val >= 10000 && susfs_is_priority_uid_filtered(uid.val)) break;` before
  `find_user(uid)` in the `PRIO_USER`/`IOPRIO_WHO_USER` branches, matching 5.10 semantics.

### S12 — SELinux hooks (`security/selinux/{hooks.c,selinuxfs.c,ss/services.c,avc.c,ss/status.c}`)
- Covered in detail under H9. Additional SUSFS-specific details:
  - `hooks.c`: `susfs_selinux_inode_setxattr()`/`post_setxattr()`/`setprocattr()` use
    `inode->i_sb->s_security`, `backing_inode_security()`, `avc_has_perm(&selinux_state, ...)`,
    `security_validate_transition(&selinux_state, ...)`, `has_cap_mac_admin(true)`,
    `inode_owner_or_capable()`, `current_is_single_threaded()`, `ptrace_parent_sid()`;
    `susfs_security_context_to_sid()`/`_force()` need 4.9 adaptations in `services.c`.
  - `selinuxfs.c`: `sel_open_handle_status()` fake status page branch; `sel_write_context` ->
    `handle_sel_write_context`; `sel_write_access` -> `handle_sel_write_access`; `write_op[]` entries
    swapped under `CONFIG_KSU_SUSFS`; `susfs_security_context_str_to_sid()`/
    `susfs_security_compute_av_user()` signatures take `struct selinux_state *` and use
    `state->ss->policydb/sidtab` + `read_lock(&state->ss->policy_rwlock)`, not RCU/`selinux_policy`.
    `fake_status`, `fake_status_initialize_key`, `initialize_fake_status`,
    `ksu_selinux_hide_running`, `ksu_selinux_hide_enabled` are provided by BakaSU once the
    `ksu_selinux_hide_running` marker exists in `hooks.c`.
  - `ss/services.c`: freeze `state->ss->latest_granting` in `security_load_policy()` reload path
    (and `security_set_bools()`) when `susfs_is_current_ksu_domain()`; add
    `susfs_string_to_context_struct()`/`susfs_security_context_to_sid_core()`/helpers using 4.9
    `state->ss->policydb/sidtab`, `mls_context_to_sid(pol, oldc, p, ctx, sidtabp, def_sid)`,
    `context_add_hash()`/`sidtab_context_to_sid()`, `read_lock(&state->ss->policy_rwlock)` (4.9 has
    no `-ESTALE` sidtab retry loop); `susfs_security_compute_av_user()` computes AV via
    `context_struct_compute_av(policydb, scontext, tcontext, tclass, avd, NULL)` and calls
    `susfs_spoof_avd_allowed_rcu(scontext->type, tcontext->type, tclass, &avd->allowed)`.
    `context_struct_compute_av` is currently static; either export it (as BakaSU docs require only
    for its auto path under `!KALLSYMS_ALL`) or add a wrapper in `services.c`. Prefer a local
    non-static wrapper to avoid changing unrelated ABI.
  - `avc.c`: `avc_dump_query()` (or `avc_audit_post_callback`) swaps `tsid`/`tcontext` when
    `susfs_is_avc_log_spoofing_enabled` static key is set and `tsid == susfs_ksu_sid`, using
    `susfs_priv_app_sid`/`"u:r:priv_app:s0:c512,c768"`.
  - `ss/status.c`: early-return on `susfs_is_current_ksu_domain()` in
    `selinux_status_update_setenforce()` and `selinux_status_update_policyload()` using
    `state->ss->status_page/status_lock`.
  - Tree has `CONFIG_KALLSYMS_ALL=y`, so BakaSU's selinux_hide_susfs path resolves `write_op`
    by name; `selinux_hide.c`'s `initialize_fake_status()` uses
    `selinux_state.ss->status_lock/status_page` (matches tree).

### S13 — `kernel/sys.c` uname spoof + `fs/proc/cmdline.c` cmdline spoof
- **Sites**: `kernel/sys.c` `SYSCALL_DEFINE1(newuname)` 1152; `fs/proc/cmdline.c`
  `cmdline_proc_show()` 6 (4.9 has no `fs/proc/bootconfig.c`; SUSFS's 5.10 patch hooks bootconfig,
  header text says non-GKI uses `/proc/cmdline`).
- **Adaptation**: `newuname` is byte-identical to upstream 4.9; add static-key guarded
  `susfs_spoof_uname(&tmp)` after `memcpy` under `uts_sem`. In `cmdline_proc_show()`, if
  `susfs_is_fake_cmdline_or_bootconfig_buffer_set` static key is set, call
  `susfs_spoof_cmdline_or_bootconfig(m)` and return 0; otherwise existing `seq_printf("%s\n",
  saved_command_line)`. Add `<linux/susfs_def.h>`/`<linux/susfs.h>` as needed.

### S14 — `mm/memory.c` SUS_MAP
- **Site**: `__access_remote_vm()` 4463 (4.9 signature `(tsk, mm, addr, buf, len, gup_flags)`,
  `down_read(&mm->mmap_sem)`, `get_user_pages_remote(tsk, mm, addr, 1, gup_flags, &page, &vma)`).
- **Adaptation**: `vma = find_vma(mm, addr)` before loop; inside loop if `vma && vma->vm_file &&
  SUSFS_IS_INODE_SUS_MAP(file_inode(vma->vm_file)) break;`; to cover 4.9's non-`vma`-return
  path and `VM_IO|VM_PFNMAP`, also re-check after fallback `find_vma(mm, addr)` in the error branch.
  This blocks `/proc/<pid>/mem` reads/writes of hidden mmap mappings.

### S15 — `scripts/kallsyms.c` + `scripts/link-vmlinux.sh` symbol hiding (optional feature)
- **Why**: `CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS` hides KSU/SUSFS symbols from
  `/proc/kallsyms` at build time by teaching `scripts/kallsyms.c` `--ksu-susfs-symbol-hide` and
  adding `--ksu-susfs-symbol-hide` from `link-vmlinux.sh`.
- **Tree vs upstream**: `scripts/kallsyms.c` is byte-identical to 4.9.337; `link-vmlinux.sh`
  differs (342 lines, vendor/Android backports). The SUSFS patch's giant kallsyms prefix/symbol list
  is version-agnostic; port it with the 4.9 script's argument parser (`--base-relative`,
  `--all-symbols` exist; check `--absolute-percpu` support in 4.9). **Recommendation**: backport the
  code but leave `CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS` disabled in the initial defconfig (BakaSU
  default is `n`); enabling it changes vmlinux symbol tables and should be a separate, explicitly
  requested change with on-device kallsyms verification.

### S16 — `fs/exec.c` / `fs/read_write.c` / `kernel/reboot.c` / `drivers/input/input.c`
- Covered in H2/H4/H6/H7; these SUSFS hunks are the source of the `ksu_handle_*` calls BakaSU
  checks for. `fs/exec.c` additionally carries the SUSFS pre-exec sucompat/decryption key decision
  and post-exec hook; `kernel/sys.c` carries BakaSU's `ksu_handle_setresuid` plus SUSFS priority
  filter/uname. No new disk/CPI hooks are needed.

## 3. Approved decisions and implementation

1. **`ksu_handle_sys_read` prototype mismatch**: use BakaSU's 3-argument
   `int ksu_handle_sys_read(unsigned int fd, char __user **buf_ptr, size_t *count_ptr)` in
   `fs/read_write.c` and call `ksu_handle_sys_read(fd, &buf, &count)` under
   `ksu_is_init_rc_hook_enabled`. No mismatched prototype remains.
2. **4.9 `namei` open_redirect strategy**: implemented in 4.9 `do_last()` before
   `may_open()`/`vfs_open()`, plus `do_tmpfile()`, `do_o_path()`, `readlinkat()` and
   `generic_readlink()`. The 5.10 `stat->mnt_id`/`STATX_MNT_ID` assignments were dropped because
   `struct kstat` in this tree has no `mnt_id` field. `susfs_open_redirect_spoof_vfs_readlink()`
   was adapted to return the copied path length instead of 0.
3. **4.9 `nameidata` state storage**: added a dedicated `unsigned int state` field to
   `struct nameidata` under `CONFIG_KSU_SUSFS_SUS_PATH`, initialized in `set_nameidata()`.
4. **SUSFS core/VFS/MM/kernel/SELinux backport**: all SUSFS v2.4.0 inline hooks are guarded by
   `CONFIG_KSU_SUSFS*` and adapted to this tree's 4.9 APIs (`selinux_state`/`selinux_ss`, 4.9
   fsnotify, 4.9 mount IDA, 4.9 `readlink`, 4.9 `kernel_read`, etc.).
5. **SUSFS symbol hiding**: `--ksu-susfs-symbol-hide` was backported into the 4.9
   `scripts/kallsyms.c` `read_symbol()` path and passed from `scripts/link-vmlinux.sh`.
   In b2 `CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS` is **enabled**, and the symbol filter was
   extended with BakaSU/SUSFS exact entries plus `ksu_`/`__ksu_`/`ksud_`/`susfs_`/`kernelsu`
   prefix matching so no KSU/SUSFS names remain in the built kallsyms table.
6. **Defconfig feature set**: `CONFIG_KSU=y`, `CONFIG_KSU_SUSFS=y`, tracepoint/manual hook modes
   off, `KSU_MULTI_MANAGER_SUPPORT=y`, `KSU_DEBUG=n`. Enabled SUSFS features:
   `SUS_PATH`, `SUS_MOUNT`, `SUS_KSTAT`, `SPOOF_UNAME`, `ENABLE_LOG`,
   `SPOOF_CMDLINE_OR_BOOTCONFIG`, `SUS_MAP`, `PRIORITY_UID_FILTER`, `HIDE_KSU_SUSFS_SYMBOLS`
   and `OPEN_REDIRECT`. b2 also forces BakaSU `selinux_hide` with
   `kernelsu.force_feature=selinux_hide:1` via `CONFIG_CMDLINE_EXTEND` and removes
   IKCONFIG/IKHEADERS exposure.
7. **Preinit**: left enabled (`KSU_NO_PREINIT` is not defined anywhere). BakaSU's static preinit
   runner (`preinit/runner.elf`, `preinit/blob.o`, `preinit/preinit.o`) built successfully with
   Proton Clang 13/ld.lld. If it misbehaves on-device, disable it consistently by defining
   `KSU_NO_PREINIT` for both `drivers/kernelsu` and `fs/exec.c`.

## 4. Final commit series

Base: `r5p` @ `657b1c28b9c1` (untouched). Branch: `bakasu-susfs`.

1. **BakaSU submodule/wiring**
   - `56c525c6d5c0` `drivers: add BakaSU as submodule`
2. **Defconfig**
   - `ebcdea8f6645` `configs: enable KSU and SUSFS`
3. **SUSFS v2.4.0 backport** (author `simonpunk <simonpunk2016@gmail.com>`)
   - `dd19bf257cc8` `fs: add SUSFS core (susfs.c and headers)` (3a)
   - `11d792fa9da4` `fs: SUSFS hooks in VFS paths` (3b)
   - `4050e62ac018` `mm/kernel: SUSFS hooks` (3c)
   - `c3d2410ca992` `security: SUSFS SELinux hooks` (3d)
4. **BakaSU inline-hook series** (one hook/subsystem per commit)
   - `ed87bd3622ee` `fs: add BakaSU execve hook`
   - `0a5359c0a030` `fs: add BakaSU faccessat hook`
   - `dc53581c8c43` `fs: add BakaSU stat hooks`
   - `83c228ce6401` `fs: add BakaSU read hook`
   - `dfb2cff032d7` `kernel: add BakaSU setresuid hook`
   - `82d61669fbe2` `kernel: add BakaSU reboot hook`
   - `12ad7e4ddcd3` `input: add BakaSU input hook`
5. **Documentation**
   - This document (`docs: add BakaSU + SUSFS integration guide`). No build-fix commit was needed:
     the first full build after the hook series compiled cleanly.

RedShift b1-b5 commits carry an `Assisted-by: DeepSeek V4.1 Flash <noreply@opencode.ai>` trailer. Five later b6/b7 commits (`77db8e505306`, `9cfcd187b0e6`, `0e5045510867`, `2bdea7a6e5e7`, `e57de5134cbe`) lack the trailer; DeepSeek assistance is credited in the release docs and final release notes. Upstream/base kernel commits retain their original authors and committers.

## 5. Build verification

Toolchain/environment used:
- Proton Clang `13.0.0` (`b4fd512c36ca344a3ff69350219e8b0a67e9472a`)
- Docker image `redshift-build`; target `aarch64-linux-gnu-`, `CROSS_COMPILE_ARM32=arm-linux-gnueabi-`
- `LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++`
- `make O=/out ... vendor/sdm670-perf_defconfig` followed by `make O=/out ... -j$(nproc) Image.gz-dtb dtbs`

Equivalent build command (with Proton bin on `PATH`):

```sh
make O=out ARCH=arm64 \
  CC=clang LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy \
  OBJDUMP=llvm-objdump READELF=llvm-readelf OBJSIZE=llvm-size STRIP=llvm-strip \
  CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnueabi- \
  LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++ \
  vendor/sdm670-perf_defconfig
make O=out ARCH=arm64 \
  CC=clang LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy \
  OBJDUMP=llvm-objdump READELF=llvm-readelf OBJSIZE=llvm-size STRIP=llvm-strip \
  CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnueabi- \
  LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++ \
  -j"$(nproc)" Image.gz-dtb dtbs
```

Stage results (all Proton Clang 13):

| Stage | Target | Result |
| --- | --- | --- |
| SUSFS 3a | `fs/susfs.o` | `rc=0`, clean |
| SUSFS 3b | `make fs/` | `rc=0`, clean |
| SUSFS 3c | `make mm/ kernel/ block/ fs/` | `rc=0`, clean |
| SUSFS 3d | `make security/selinux/` | `rc=0`, clean |
| End of SUSFS series (before hooks) | `Image.gz-dtb` | `rc=2` as expected: stops at BakaSU's `-- You lost ksu_handle_setresuid hook in your kernel` (`inline_hook_check.mk:40`) |
| Each hook commit | touched `.o` | `rc=0`, clean |
| Full build after all hooks | `Image.gz-dtb dtbs` | `rc=0`; all 8 `BakaSU/susfs_inline: ... found` checks pass; `selinux_hide manual hook found`; `SUSFS_VERSION: v2.4.0`; preinit runner built; `Image.gz-dtb` 21 MB; only a benign Kbuild jobserver warning from the preinit sub-make |
| Temporary `OPEN_REDIRECT=y` + `HIDE_KSU_SUSFS_SYMBOLS=y` build | `Image.gz-dtb dtbs` | `rc=0`; kallsyms decoded: representative KSU/SUSFS symbols absent, 150730 -> 150266 kallsyms entries; defconfig restored afterward |
| Final clean build from committed defconfig | `Image.gz-dtb dtbs` | `rc=0`; both optional features confirmed off in `.config` |

Additional checks on the final default build:
- `vmlinux` contains `ksu_handle_setresuid`, `ksu_handle_sys_reboot`,
  `ksu_handle_post_execveat_sucompat`, `ksu_selinux_hide_running`,
  `susfs_security_context_to_sid` and `susfs_is_avc_log_spoofing_enabled`.
- No `TODO`/`FIXME`/debug `printk()` were added; all added code is guarded with the appropriate
  `CONFIG_KSU_SUSFS*` ifdefs.
- No build-fix changes were needed after the hook series.

## 6. On-device verification checklist (not yet performed)

Warning: nothing was flashed during this work. Validate the built boot image on a backup-able
device first (prefer `fastboot boot` if the bootloader supports it, otherwise back up the current
boot partition before flashing).

1. Confirm the kernel boots to Android and `cat /proc/version` shows the Proton Clang 13 build.
2. Check `dmesg` for `BakaSU`, `SUSFS_VERSION: v2.4.0`, and absence of SELinux/init panics.
3. Install the matching BakaSU manager (`v1.0.0-e2a78aaa` or compatible), grant root, and verify
   `su -c id` returns uid 0; verify `/system/bin/su` access/stat behavior through an app and a
   privileged shell.
4. Verify init.rc injection (`ksu_handle_sys_read`/`ksu_handle_vfs_fstat`) by checking BakaSU
   logs/init behavior and that `/init.rc` size matches the proxied read.
5. Exercise SUSFS features with the matching `ksu_susfs` tool: `get_enabled_features`,
   `SUS_PATH` hide check from an app, `SUS_MOUNT` mount visibility, `SUS_KSTAT` spoof,
   `uname`/`/proc/cmdline` spoof, `SUS_MAP`, and priority UID filter.
6. Verify preinit behavior in `dmesg` (runner exec/replacement of `/system/bin/init`); if it fails,
   disable `KSU_NO_PREINIT` consistently for both `drivers/kernelsu` and `fs/exec.c`.
7. Toggle BakaSU's SELinux hide feature and verify `/sys/fs/selinux` status/access/context spoof
   behavior and that `selinux_hide` initializes via the manual-hook path.
8. Test reboot supercalls (`ksu_susfs` commands use the reboot magic) and confirm normal reboots
   still work.
9. Recovery: if the device bootloops, restore the backed-up boot image from fastboot/TWRP.

## 7. Known limitations and notes

- **b2 requires device verification**: build and symbol-level checks are clean, but boot, root,
  the forced selinux_hide path, OPEN_REDIRECT and the WARN fixes must be validated after flashing
  b2.  b1 device verification passed baseline root/hiding.
- **`OPEN_REDIRECT` enabled, no rules by default**: the feature is compiled in b2, but the shipped
  SUSFS profile leaves `open_redirect` empty. Because 4.9 lacks `struct kstat.mnt_id`/
  `STATX_MNT_ID`, SUSFS's `stat->mnt_id` assignments are omitted; `/proc` fdinfo paths still use
  SUSFS's `spoofed_mnt_id` table field.
- **Symbol hiding enabled**: the extended `scripts/kallsyms.c` filter hides all BakaSU/SUSFS
  kallsyms names in the image; verify `/proc/kallsyms` as root after flashing b2 (apps/shell are
  already denied by SELinux).  Generic kernel helpers and BakaSU runtime lookup symbols such as
  `write_op` are intentionally left visible.
- **Default SUSFS profile is opt-in**: `docs/susfs/susfs-default.json` and
  `docs/susfs/fake_cmdline.txt` are shipped documentation; the kernel does not auto-write
  `/data/adb/ksu/.susfs.json`.  Install with `docs/susfs/apply-defaults.sh` and reboot manually.
- **Preinit enabled**: BakaSU's runner is embedded and hooked in `fs/exec.c`; it built cleanly, but
  its runtime behavior (PID 1 `/system/bin/init selinux_setup`) must be confirmed on-device.
- **SELinux implementation details**: `ksu_selinux_hide_running` is declared in
  `security/selinux/hooks.c` so BakaSU selects `selinux_hide_susfs.c`; the fake status page and
  `write_op[]` wrappers live in `selinuxfs.c`; AVC audit spoofing is applied in `avc_dump_query()`;
  `services.c` freezes `state->ss->latest_granting` for KSU-domain policy reload/bool updates; and
  `ss/status.c` skips sequence bumps for the KSU domain.
- **Logging**: `CONFIG_KSU_SUSFS_ENABLE_LOG=y` intentionally emits `susfs:` log messages; disable it
  if a quieter kernel is desired.
- **No bootconfig on this tree**: cmdline spoofing applies to `/proc/cmdline` (there is no
  `fs/proc/bootconfig.c`).
- **Running `make` note**: the only build warning observed is Kbuild's benign
  `jobserver unavailable: using -j1` from the preinit runner sub-make; no compiler diagnostics were
  emitted by the integration.
