# Kernel hygiene and boot-warning notes

This file records the release-hardening audit for RedShift b2-b8 and the
root causes of the four boot-time WARN traces observed on the b1 build.

## Final b8

- b8 has identical kernel source and `.config` to b7 (key objects and
  alternative-section sizes byte-identical) and rebuilds cleanly with Proton
  Clang 13.0.0. Final on-device verification (boot ID
  `74ba7d45-1f10-49c0-b059-f8a3a62985bb`): `tainted=0`, zero touch IRQ/WARN
  lines across three screen off/on cycles, fingerprint/SUSFS/kallsyms/
  SELinux/manager/su and four cold-launch app spot checks pass.
- Final gap validation on the same kernel code: Hybrid Mount 6.3.0 content
  mounting passed in overlay (legacy `mount(2)` fallback, ext4 staging,
  nuke-ext4-sysfs) and magic (tmpfs + bind) modes; real Zygisk injection with
  Zygisk Assistant v2.1.4 debug under Zygisk Next 1.5.4 passed; controlled
  zero-config profile rollback and restore passed on real boots. Test modules
  and config edits were removed and device state restored.
- LSE still shows no measured gain (Proton name kept); see
  `docs/releases/20270101-b8.md`.

## Applied in b7

- **Touch IRQ teardown serialized with LCD-triggered TP firmware reset**
  (`77db8e505306`, `touchpanel_common_driver.c`): `free_irq()` moved from
  `tp_resume()` into `speedup_resume()` under `ts->mutex`, the same mutex
  held by the `lcd_trigger_load_tp_fw` reset worker. This stops
  `free_irq()` from resetting the IRQ depth between the worker's
  `disable_irq_nosync()` and `enable_irq()`, fixing the
  `Unbalanced enable for IRQ 272` warning/taint on resume. The test
  RMX1971 has a non-original replacement panel that may affect the
  firmware-reload timing; the fix is an IRQ ordering fix, not a
  panel-specific workaround.
- **ARM64 LSE atomics enabled** (`9cfcd187b0e6`): `CONFIG_ARM64_LSE_ATOMICS=y`,
  Clang `-march=armv8.1-a` target when the config is enabled, and
  `__nops(1)` padding in `arch_spin_trylock()` so the LL/SC alternative
  matches the 28-byte LSE sequence. Runtime alternatives still fall back
  to LL/SC on CPUs without LSE. THP was rejected and is unchanged.
- **On-device b7 verification** (boot ID
  `c30bc6cb-1b9b-4608-b809-3041ebb818b1`): `tainted=0`, zero
  IRQ/touch WARN/BUG lines across the observed boot off/on resume,
  fingerprint/SUSFS profile/kallsyms/SELinux/manager checks pass. Median
  Settings cold start 585 ms vs b6 595 ms and 128 MiB SHA-256 1081 ms vs
  b6 1031 ms are inside noise (no gain), so the Proton name is kept.
  See `docs/releases/20270101-b7.md`; metamodule analysis is in
  `docs/modules-compatibility.md`.

## Applied in b6

- **SUSFS hidden-type registration on all `add_type()` branches** (`KernelSU`
  submodule `8824fb233173`): the 4.9 flex_array legacy branch previously did
  not call `susfs_add_sus_type()`, so `ksu` and `ksu_file` were not rejected
  by SUSFS app-UID context resolution.
- **App-UID SELinux root-type probe filtering**
  (`security/selinux/ss/services.c`): `susfs_string_to_context_struct()`
  rejects stock/fallback root-related type names (`adbroot`, `ksu`,
  `ksu_file`, `su`, `magisk*`, `lsposed_file`, `xposed_data`, `xposed_file`,
  `apatch`, `kpatch`) for app UIDs (`>= 10000`), returning `-EINVAL` as for
  unknown contexts. Kernel SELinux enforcement and root/su paths are
  unchanged. This closes SecIron envdetect's `kernelSU`/`adbRoot` probes
  used by POSPAY 3.0.1 (verified on-device on b6: `kernelSU=false`,
  `adbRoot=false`, summary `OK: no dirty sepolicy found`; POSPAY's residual
  block is a server-side Everisk device risk record created by the b5
  detection, confirmed because the same Alert ID returned after app data
  was cleared, not this probe). Details and real b5/b6 test evidence are in
  `docs/releases/20270101-b6.md`.

## Applied in b5

- **IKCONFIG exposure redacted while keeping `/proc/config.gz`**
  (`scripts/redact-config.sh`, `kernel/Makefile`): Android 17 requires
  `/proc/config.gz` to exist and be readable, so `CONFIG_IKCONFIG` and
  `CONFIG_IKCONFIG_PROC` stay enabled. The embedded gzip stream is filtered
  at build time to omit `CONFIG_KSU*`, `CONFIG_KSU_SUSFS*`, `CONFIG_CMDLINE*`,
  `CONFIG_LOCALVERSION` values and the KernelSU/SUSFS warning header. The
  real build `.config` is unchanged; the resulting `/proc/config.gz` is still
  valid gzip and reports `# CONFIG_HAVE_ARCH_VMAP_STACK is not set` plus the
  generic kernel options.
- **Zero-config SUSFS profile** (`KernelSU` submodule commit `559f5e32`,
  `docs/susfs/README.md`): the kernel seeds `.susfs.json` and
  `susfs_cmdline.txt` on first boot only when no persisted config exists,
  with a success marker written at `on_boot_completed()` and automatic
  rollback/opt-out markers on failure. `hide_sus_mnts_for_non_su_procs`
  remains `false` for Zygisk compatibility.
- **App Zygote SELinux probe normalization** (`security/selinux/hooks.c`):
  failed writes of `current` from `u:r:app_zygote:*` return `-EINVAL`
  instead of `-EPERM`/`-EACCES` in both the normal and SUSFS setprocattr
  paths, while keeping the denial and audit record.
- **Manager exemption from `sus_path` hiding** (`fs/susfs.c`): the active
  manager UID is always allowed to see `/data/adb`, in addition to the
  default `sus_path_uid_filter` package entry, so alternate/dynamic managers
  keep working.

## Applied in b2/b3

- **IKHEADERS exposure removed** (`CONFIG_IKHEADERS` disabled). b1 exposed
  `/sys/kernel/kheaders.tar.xz` (3.1 MB), which is not needed at runtime.
  `CONFIG_IKCONFIG` and `CONFIG_IKCONFIG_PROC` are intentionally **kept**:
  Android 17's `Debug.isVmapStack()` requires `/proc/config.gz` and aborts
  `system_server` if it is missing (see the b2 postmortem below).
- **SUSFS symbol hiding completed** (`scripts/kallsyms.c`): the upstream
  v2.4.0 table predated current BakaSU symbols. The exact list was extended
  for the BakaSU/SUSFS objects and prefix rules now cover `ksu_`, `__ksu_`,
  `ksud_`, `susfs_`, `kernelsu`, `__initcall_kernelsu` and
  `__exitcall_kernelsu`. Generic kernel helpers and BakaSU runtime lookup
  symbols (`write_op`, `module_blacklist`, `kallsyms_on_each_symbol`, etc.)
  remain visible to the kernel resolver.
- **SELinux hide enabled by default** via
  `CONFIG_CMDLINE="kernelsu.force_feature=selinux_hide:1"` and
  `CONFIG_CMDLINE_EXTEND=y`. BakaSU's supported `force_feature` parameter is
  applied by `ksu_feature_apply_forced()` after the policy backup exists.
- **OPEN_REDIRECT enabled** (`CONFIG_KSU_SUSFS_OPEN_REDIRECT=y`) using the
  4.9 `do_last()`/`do_tmpfile()`/`do_o_path()`/`readlinkat()` hooks. No
  redirect entries are configured by default.

## b2 bootloop postmortem and b3 fix

- b2 booted through the kernel and BakaSU init but `system_server` aborted
  repeatedly with:
  `Check failed: result == OK Kernel configs could not be fetched. b/151092221`
  in `android_os_Debug_isVmapStack()` called from
  `MemInfoReader.getKernelUsedSizeKb()`/`AppProfiler`.
- Root cause: b2 disabled `CONFIG_IKCONFIG` and `CONFIG_IKCONFIG_PROC`, which
  removed `/proc/config.gz`. Android 17 userspace reads that file to check
  kernel config (`VMAP_STACK`) and aborts `system_server` when it is absent,
  causing the zygote/system_server restart loop at the ROM logo.
- Fix in b3 (`0ce6b95c7f2a`): restore `CONFIG_IKCONFIG=y` and
  `CONFIG_IKCONFIG_PROC=y`; keep `CONFIG_IKHEADERS` disabled. All other b2
  hiding/fix changes remain. b2 is superseded and should not be flashed.

## Boot WARN root causes resolved in b2/b4

1. **`gpio_to_desc: invalid GPIO -517`** (`oppo_fp_common_probe`)
   - Root cause: the FPC device trees specify
     `oplus,fp_gpio_0 = <&pm660_gpios 6 GPIO_ACTIVE_LOW>`, but
     `pm660_gpios` declares `qcom,gpios-disallowed = <1 5 6 7 8 10>`.
     `pmic_gpio_of_xlate()` rejects GPIO 6, and gpiolib-of reports the
     resulting "no matching gpiochip" condition as `-EPROBE_DEFER` forever.
     In b1 the unsigned `struct fp_data.gpio_index[]` wrapped -517, bypassed
     the `< 0` check, and passed it to `gpio_get_value()`, which warned and
     returned 0; that 0 matched the `fpc_fingerprint` fp-id 0 child and let
     probe succeed by accident.
   - b2/b3 regression: storing GPIO numbers as signed and propagating
     `-EPROBE_DEFER` silenced the warning but made the probe defer forever:
     `soc:oplus_fp_common` never bound, `/proc/fp_id` did not exist, and the
     fingerprint HAL looped with `read_proc_string_data open error` and
     `oppo_fp_type_init fp read err`.
   - b4 fix (`6f2b524e0399`): treat an unavailable ID GPIO as the legacy
     default `fp_id = 0` in both parent and one-gpio-for-three-IC parsing,
     and do not call `gpio_get_value()` on the invalid GPIO number. This
     keeps the invalid-GPIO WARN gone while allowing the driver to bind,
     register `/proc/fp_id` (`F_1511`, `FP_FPC_1511`), and clear
     `fp_data_ptr` on probe failure.
   - On-device check after flashing b4: no `invalid GPIO` WARN,
     `/proc/fp_id` reports `F_1511`, and the fingerprint HAL registers.

2. **`proc_dir_entry 'devinfo/ufs_version' already registered` and
   `proc_dir_entry 'devinfo/ufs' already registered`** (x2)
   - Root cause: `ufshcd_scsi_add_wlus()` registered both proc entries after
     adding the UFS device WLUN and then fell through to the shared `out:`
     label which registered them a second time. The `out:` path also
     dereferenced `hba->sdev_ufs_device` on failure paths.
   - Fix: removed the duplicate registration from the `out:` label; entries
     are created once after successful WLUN addition.

3. **`A device is required for dma_sync`** (`ion_pages_sync_for_device`)
   - Root cause: `alloc_buffer_page()` called
     `ion_pages_sync_for_device(NULL, ...)` for cached pages from the system
     heap, triggering `WARN_ONCE(!dev, ...)`.
   - Fix: pass the system heap's device (`heap->heap.priv`) instead of NULL.

All four traces were boot-time, before or unrelated to BakaSU init, and
none were KSU/SUSFS stack traces.

## Defconfig hardenings already present

- `CONFIG_MODULE_SIG=y`, `CONFIG_MODULE_SIG_FORCE=y`,
  `CONFIG_MODULE_SIG_ALL=y`, `CONFIG_MODULE_SIG_SHA512=y`.
- `CONFIG_HARDENED_USERCOPY=y`, `CONFIG_FORTIFY_SOURCE=y`,
  `CONFIG_STACKPROTECTOR_STRONG=y`, `CONFIG_DEFAULT_SECURITY_SELINUX=y`,
  `CONFIG_SECURITY_PERF_EVENTS_RESTRICT=y`.
- `# CONFIG_DEVMEM is not set`, `# CONFIG_DEVKMEM is not set`,
  `# CONFIG_DEVPORT is not set`, `# CONFIG_DEBUG_INFO is not set`,
  `# CONFIG_SLUB_DEBUG is not set`, `# CONFIG_KSU_DEBUG is not set`.
- `CONFIG_KALLSYMS=y` / `CONFIG_KALLSYMS_ALL=y` are intentionally kept:
  BakaSU's symbol resolver and the compile-time kallsyms filter depend on
  the kallsyms table even when KSU/SUSFS names are hidden.
- `CONFIG_KPROBES=y` / `CONFIG_KPROBE_EVENT=y` / `CONFIG_FTRACE=y` are used
  by vendor debugging/perfetto tracing paths on this platform; not changed
  without approval.

## Proposed for a later release (not applied in b2)

These are intentionally left for explicit approval and on-device boot/root
validation:

| Proposal | Reason | Risk to validate |
| --- | --- | --- |
| `CONFIG_SECURITY_SELINUX_DEVELOP=n` | Removes `enforcing=` boot param and runtime `selinux/enforce` write; guarantees enforcing mode and removes `selinux_state.enforcing` field. | Android init/manager `setenforce` behavior; BakaSU selinux_hide status page must be verified on boot. |
| `CONFIG_MODULE_FORCE_UNLOAD=n` | Prevents forced unload of in-use/signed modules; root hardening. | Vendor module unload/recovery workflows. |
| `CONFIG_MAGIC_SYSRQ=n` | Removes SysRq trigger surface (debug facility, not needed in daily use). | Recovery/debug tooling that injects SysRq over USB/keyboard. |
| `CONFIG_KPROBE_EVENT=n`, `CONFIG_BPF_EVENTS=n`, `CONFIG_PROBE_EVENTS=n`, `CONFIG_FTRACE=n`, `CONFIG_SCHED_DEBUG=n`, `CONFIG_SCHEDSTATS=n` | Reduce tracing/debug sysfs surface and kernel size for release. | Perfetto/GPU/WiFi vendor tracing and performance tooling; keep if used. |
| `CONFIG_IOMMU_DEBUG=n`, `CONFIG_IOMMU_DEBUG_TRACKING=n`, `CONFIG_IOMMU_TESTS=n` | Remove debug/test IOMMU paths and overhead. | Vendor IOMMU stability on SDM710; needs boot/display/storage testing. |
| `CONFIG_MMC_TEST=n`, `CONFIG_USB_EHSET_TEST_FIXTURE=n`, `CONFIG_USB_LINK_LAYER_TEST=n`, `CONFIG_QMP_DEBUGFS_CLIENT=n` | Test/debug drivers not needed in production. | Low risk, but unrelated vendor test tooling. |
| `CONFIG_KSU_SUSFS_ENABLE_LOG=n` | Compiles out SUSFS `pr_info` logging strings; reduces dmesg traces and size. | Loses runtime SUSFS logging even when manager logging is enabled; keep for diagnostics if desired. |
| `CONFIG_IPC_LOGGING=n`, `CONFIG_CPU_FREQ_SWITCH_PROFILER=n` | Vendor debug/profiling instrumentation. | Vendor diagnostics/monitor daemons; validate with ROM telemetry. |
| `CONFIG_KPROBES=n` / `CONFIG_KPROBE_EVENT=n` (if vendor allows) | Removes unused kprobe surface; BakaSU SUSFS inline mode does not use kprobes. | Vendor drivers/perfetto may rely on kprobes; needs matrix testing. |

Note: the legacy `#ifdef VENDOR_EDIT` / `#ifdef OPLUS_*` comment-style lines
in the vendor defconfig are ignored by Kconfig and were left untouched to
avoid breaking vendor project build scripts.
