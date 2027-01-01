# Metamodule compatibility and essential modules (RMX1971, 4.9.337, BakaSU v1.0.0)

Analysis date: 2027-01-01. This is a source/requirements review plus on-device
validation on the connected RMX1971 running b7 (`4.9.337-RedShift`,
`4.9.337-perf+` uname spoof, Android 17 / SDK 37) with BakaSU v1.0.0
(manager `35365/7`, kernel driver `v1.0.0-8824fb23`, UAPI 7, SUSFS v2.4.0).
b7 and final b8 share the same kernel source. The device originally had
Hybrid Mount 6.3.0 and Zygisk Next 1.5.4 installed by Abdullah. With
Abdullah's approval, temporary test modules were installed for the remaining
gap tests and then uninstalled: the Hybrid Mount config, module list, profile
markers and system file state were verified restored afterward.

## Relevant kernel and BakaSU facts

- Kernel config (`build-output/r5p-b7-release/.config`):
  `CONFIG_OVERLAY_FS=y`, `CONFIG_TMPFS=y`, `CONFIG_TMPFS_XATTR=y`,
  `CONFIG_TMPFS_POSIX_ACL=y`, `CONFIG_EXT4_FS=y`, `CONFIG_F2FS_FS=y`,
  `CONFIG_BLK_DEV_LOOP=y`, `CONFIG_KEYS=y`, `CONFIG_SDCARD_FS=y`,
  `CONFIG_KALLSYMS_ALL=y`, `CONFIG_KPROBES=y`.
- Kernel module loading constraints: `CONFIG_MODULES=y`,
  `CONFIG_MODULE_SIG=y`, `CONFIG_MODULE_SIG_FORCE=y`,
  `CONFIG_MODULE_SIG_ALL=y`, `CONFIG_MODVERSIONS=y`. No `CONFIG_NOMOUNT`
  and no `CONFIG_HYBRIDMOUNT` is built in.
- Device root filesystem layout: `/` is read-only ext4 (`/dev/block/sda11`);
  `/system` is a directory on `/`; `/product` and `/system_ext` are symlinks
  into `/system`; `/vendor` and `/odm` are separate read-only mounts.
  `/vendor` has child mounts (`/vendor/bt_firmware`, `/vendor/dsp`,
  `/vendor/firmware_mnt`). `/debug_ramdisk` exists as an empty directory.
- BakaSU v1.0.0 metamodule support is in userspace `ksud`
  (`KernelSU/userspace/ksud/src/android/init_event.rs`,
  `late_load/mod.rs`, `module/module.rs`, `module/metamodule.rs`): it
  recognises `metamodule=1`/`true`, creates `/data/adb/metamodule -> module`,
  runs metamodule `post-fs-data`/mount scripts before regular modules, and
  allows only one metamodule. It also supports `ksud insmod` with kernel
  symbol lookup, `ksud kernel nuke-ext4-sysfs` and
  `ksud kernel notify-module-mounted`.
- BakaSU v1.0.0 has kernelsu driver UAPI 7. Zygisk Next 1.5.4 requires
  KernelSU UAPI 7+ (3.3.2+), which this setup satisfies.

## Compatibility matrix

| Metamodule | Version / upstream state | 4.9 kernel fit | BakaSU v1.0.0 fit | Verdict |
| --- | --- | --- | --- | --- |
| **meta-hybrid_mount** (Hybrid Mount) | 6.3.0, active (2026-12-23); GPL-3.0; listed in official KernelSU module registry | **Good for OverlayFS/Magic Mount.** Source falls back from `fsopen` to legacy `mount(2)` for overlay and from `open_tree`/`move_mount` to recursive bind `mount(2)`. Needs `CONFIG_OVERLAY_FS` (yes for overlay), `CONFIG_TMPFS_XATTR` (yes for tmpfs staging), or ext4+loop (yes) for ext4 staging. **VFS backend unavailable:** prebuilt `hybridmount` LKMs are only 5.10–6.18; no 4.9 build and no built-in provider. VFS rules are skipped when no provider exists. | **Fits and already runs.** `ksud module list` shows `hybrid_mount`, `metamodule=1`, enabled; `/data/adb/metamodule` points to it; b7 ksud boot log shows metamodule `boot-completed.sh` executed successfully. `ksud kernel nuke-ext4-sysfs` exists on BakaSU (kernel `do_nuke_ext4_sysfs` handler). | **Best pick for this kernel.** Keep current install. Current config `default_mode="overlay"`, `overlay_mode="ext4"`. **Validated on device (2027-01-01):** temporary `redshift_mount_test` module with `system/etc/redshift-mount-test.conf` mounted correctly in both modes: overlay mode created `KSU` overlay on `/system/etc` (fsopen returned ENOSYS and Hybrid Mount fell back to legacy `mount(2)`; ext4 staging image and BakaSU `nuke-ext4-sysfs` ioctl succeeded), and magic mode created a `KSU` tmpfs on `/system/etc` with the test file bind-mounted from `/data`. Test module and config change were removed and the clean state verified. Do not select `vfs` mode on 4.9. |
| **meta-magic_mount-rs** (Magic Mount-rs) | 4.3.1 (v4.3.1-1017), active (2026-12-26); GPL-3.0 | **Good.** Uses only standard tmpfs/mount(2)/bind/remount/move syscalls via `rustix`; no overlayfs and no kernel module. Mounts tmpfs at `/debug_ramdisk` (exists) and uses `mountsource = "KSU"`. Binary is aarch64 Android NDK r27d ELF. | **Fits.** Uses BakaSU UAPI `MANAGE_TRY_UMOUNT` (present, `KSU_IOCTL_MANAGE_TRY_UMOUNT`) and runs `/data/adb/ksud kernel notify-module-mounted` (present). README explicitly mentions BakaSU (including Wear WebUI layout). Installer follows metamodule protocol (`metainstall.sh`). | **Best alternative if you want Magic Mount only** (no overlayfs/ext4 image) or if Hybrid Mount overlay content later has an issue. Not installed or runtime-tested on this device; flag as untested. Do not run two metamodules; BakaSU refuses a second one. |
| **meta-magic_mount** (original C/C++ Magic Mount) | Upstream `7a72/meta-magic_mount` and `backslashxx/meta-magic_mount` return 404. Archived registry snapshot `KernelSU-Modules-Repo/meta-mm` v1.0.1-sprout (2026-01-11). Forks/mirrors exist but are unofficial. | Technically a tmpfs+bind Magic Mount implementation with no special kernel requirement, so it should run on 4.9 if a trustworthy copy is obtained. | Standard metamodule scripts; likely compatible, but the upstream support policy only covered official KernelSU and the project is unmaintained/archived. | **Not recommended.** No official maintained upstream or download; archived snapshot only; prefer maintained `meta-magic_mount-rs`. Untested. |
| **mountify** | Official `backslashxx/mountify` returns 404 (deleted upstream, last release 205, 2026-10-15). No maintained successor; only unofficial mirrors. | Kernel requirements `CONFIG_OVERLAY_FS=y` and `CONFIG_TMPFS_XATTR=y` are both satisfied; BakaSU version code is above mountify's metamodule minimum (`KSU_VER_CODE >= 22098`). | Would be compatible on paper (OverlayFS metamodule). | **Not recommended.** No official source or release remains; installing an unverifiable mirror is a root-risk. |
| **NoMount** | v2.4.1 (2.4.1-release-900, 2026-12-28), active; GPL-2.0 kernel / GPL-3.0 userspace | **Does not work here as shipped.** Release ZIP contains LKMs only for Android 12/5.10, 13/5.10, 13/5.15, 14/5.15, 14/6.1, 15/6.6, 16/6.12, 17/6.18 (plus x86_64 variants); there is no 4.9 LKM. On `4.9.337-perf+`, `customize.sh` finds no matching `nomount*-4.9*.ko` and aborts `Kernel module not detected`. b7 has no built-in `CONFIG_NOMOUNT`. A compile check of `v2.4.1` `kernel/src` against this exact 4.9.337 tree with Proton Clang 13 failed: `nomount.c:1365: error: no member named 'attributes_mask' in 'struct kstat'` (the driver assumes STATX-era `kstat` fields absent from this 4.9 tree). | Needs kernel-side integration, not just a metamodule install. Also `CONFIG_MODULE_SIG_FORCE=y` + `CONFIG_MODVERSIONS=y` blocks unsigned ad-hoc LKMs (BakaSU `ksud insmod` resolves symbols but does not bypass `module_sig_check`), so either a kernel rebuild with a ported built-in driver or a separately signed/module-version-matched LKM would be needed. NoMount and Hybrid Mount VFS hijack inode operations/key types and cannot coexist. | **No — not functional on b7.** Requires kernel patch/port and rebuild; no on-device install attempted. |
| **meta-overlayfs** (official reference) | v1.3.1 (2025-12-02); repository archived 2026-10-21 | **Partial / broken on 4.9.** Uses `fsopen`/`fsconfig`/`fsmount`/`move_mount` (5.2+ syscalls); overlay mount falls back to `mount(2)`, so `/system` overlay can work. However `bind_mount()` uses `open_tree`+`move_mount` with no fallback; on 4.9 these return `ENOSYS`. When a module has `/vendor` content, rebuilding `/vendor`'s child mounts (`/vendor/bt_firmware`, `/vendor/dsp`, `/vendor/firmware_mnt`) fails and the vendor overlay is reverted. OverlayFS, ext4, loop and the KSU `nuke-ext4-sysfs` ioctl themselves are available. | Scripts follow the metamodule protocol and BakaSU supports the `nuke-ext4-sysfs` ioctl, but the userspace backend's 5.2+ syscall assumption is the blocker on 4.9. | **Not recommended.** Archived official reference; only a partial 4.9 fit (system layer may work, vendor layer fails) and untested here. Prefer Hybrid Mount. |

## Recommendation: best metamodule for this kernel

**Pick `meta-hybrid_mount` (Hybrid Mount 6.3.0)**, which is already installed on
the device, as long as it stays in `overlay` or `magic` mode (not `vfs`):

- It is the only review candidate that is both actively maintained and
  proven to integrate with BakaSU v1.0.0 on this device (metamodule symlink,
  script execution, `ksud module list` status).
- Its OverlayFS and Magic Mount paths have explicit 4.9-compatible legacy
  `mount(2)` fallbacks; kernel config supplies all filesystem primitives it
  requires. Both modes were validated on-device with a real `system/`
  content test module on 2027-01-01, including the legacy overlay fallback,
  ext4 staging, `nuke-ext4-sysfs` and magic tmpfs/bind mounting.
- Its VFS backend is not available on this kernel (no 4.9 provider/LKM); keep
  `default_mode` as `overlay` (current) or `magic`.
- The test module and config edits were removed after validation; the device
  was restored to `default_mode="overlay"`, `overlay_mode="ext4"` with only
  Hybrid Mount and Zygisk Next installed.

`meta-magic_mount-rs` 4.3.1 is the recommended alternative if you specifically
want pure tmpfs+bind Magic Mount without overlayfs/ext4; it is untested here.
Avoid NoMount, mountify, archived meta-mm and archived meta-overlayfs on b7.

## Essential modules to install after the kernel (in order)

Only the first item is actually mandatory for ordinary module use; add the
second only if you need Zygisk/Xposed modules. Nothing else is needed for
root hiding on this kernel.

1. **Hybrid Mount 6.3.0 (metamodule)** — required by BakaSU v1.0.0 before any
   module that ships `system/` files; provides OverlayFS/Magic Mount.
   - Download: <https://github.com/Hybrid-Mount/meta-hybrid_mount/releases/download/v6.3.0/Hybrid-Mount-6.3.0-2209.zip>
   - Release page: <https://github.com/Hybrid-Mount/meta-hybrid_mount/releases/tag/v6.3.0>
   - Device status: **already installed** and validated in overlay and magic
     modes on b7/final b8 source; no reflash needed. Keep `overlay`/`magic`
     mode; do not use `vfs` on 4.9.
2. **Zygisk Next 1.5.4** — only if you install Zygisk/LSPosed modules;
   standalone Zygisk implementation for KernelSU-family roots (BakaSU UAPI 7+
   supported, Android 17 supported).
   - Download: <https://github.com/Dr-TSNG/ZygiskNext/releases/download/v1.5.4/Zygisk-Next-1.5.4-905-8e766fa-release.zip>
   - Release page: <https://github.com/Dr-TSNG/ZygiskNext/releases/tag/v1.5.4>
   - Device status: **already installed** as `zygisksu` 1.5.4 (905); daemons
     `zn-daemon`, `zn-nsdaemon-zygote`, `zn-nsdaemon-zygote_secondary` are
     running; module.prop reports `Root: KernelSU (35367)`. **Injection
     validated on device (2027-01-01)** with a temporary real Zygisk module
     (Zygisk Assistant v2.1.4 debug): Zygisk Next logged
     `loaded zygisk-assistant` for 64/32-bit, spawned its companion, and its
     `ZygiskAssistant/JNI` hook logs appeared in ordinary app processes
     (including Settings uid 1000 and user app processes). The test module
     was uninstalled and Zygisk Next returned to its clean description. Use
     exactly one Zygisk provider.
   - Zygisk variant note: Zygisk Next is the known-working match here. If you
     require open source, **NeoZygisk v2.4** (Android 17 support) is the
     closest alternative, and **ReZygisk v1.0.0** predates final Android 17
     release; neither was tested on this BakaSU/4.9 setup. Do not install
     multiple Zygisk providers.
     - <https://github.com/JingMatrix/NeoZygisk/releases/tag/v2.4>
     - <https://github.com/PerformanC/ReZygisk/releases/tag/v1.0.0>
3. **Optional, only if you use Xposed modules: LSPosed** (requires Zygisk
   Next). Not installed or tested here; not required for root/SUSFS hiding.
   - <https://github.com/LSPosed/LSPosed/releases>

### What the kernel/BakaSU already covers — do not double-install

b7 already includes BakaSU v1.0.0 with SUSFS v2.4.0 inline hooks and the
zero-config profile (`/data/adb/ksu/.susfs.json`, `susfs_cmdline.txt`):

- SUSFS features compiled/runtime-enabled: `SUS_PATH`, `SUS_MOUNT`,
  `SUS_KSTAT`, `SPOOF_UNAME`, `SPOOF_CMDLINE_OR_BOOTCONFIG`, `OPEN_REDIRECT`,
  `SUS_MAP`, `PRIORITY_UID_FILTER`, `HIDE_KSU_SUSFS_SYMBOLS`,
  `ENABLE_LOG`.
- Root/SUSFS hiding from app UIDs: `/data/adb` path hiding, manager UID
  exemption, uname and `/proc/cmdline` spoofing, static hosts kstat, AVC log
  spoofing, SELinux root-type/probe hiding with forced `selinux_hide`, app
  process unmount (`handle umount`), kallsyms symbol hiding, and
  `/proc/config.gz` redaction (verified on b7: 0 kallsyms leaks, 0 sensitive
  IKCONFIG matches, SELinux Enforcing).
- Therefore do **not** install sidex15's external `susfs4ksu` module or
  simonpunk's userspace SUSFS module: BakaSU already manages SUSFS and
  external modules are outdated/incompatible with SUSFS v2.4.0.
- Do **not** stack Shamiko, Zygisk Assistant, Treat Wheel, NoHello or similar
  hiding modules by default. SUSFS already covers mount/path hiding in the
  kernel, and stacking hiding modules can conflict; Zygisk Next itself also
  has umount/deny settings. If one specific app still detects Zygisk, first
  enable per-app "Umount modules"/exclude modifications in BakaSU Manager and
  test one change at a time. Zygisk Assistant v2.1.4 (last release Feb 2025)
  was used only as a temporary Zygisk-injection vehicle; its root-hiding
  behavior was not evaluated and it is not part of the recommended baseline.
- Play Integrity Fix/Integrity Box-style modules are not kernel or BakaSU
  essentials and cannot change hardware attestation or the unlocked
  bootloader (`ro.boot.verifiedbootstate=orange`); do not present them as
  required kernel companion modules.
