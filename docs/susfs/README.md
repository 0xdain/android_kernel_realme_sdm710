# RedShift default SUSFS profile

RedShift enables the SUSFS v2.4.0 kernel features, but BakaSU/SUSFS keeps its
runtime rules in a userspace persisted file (`/data/adb/ksu/.susfs.json`).
The profile in this directory is the documented, conservative default for
RMX1971 builds.  It is shipped here for review and manual installation; the
kernel build does not silently write it to `/data/adb`.

## Files

- `susfs-default.json` — complete SUSFS config version 2 backup accepted by
  `ksu_susfs config restore`.
- `fake_cmdline.txt` — sanitized fake `/proc/cmdline` used by the profile.
- `apply-defaults.sh` — optional root helper that copies the cmdline file and
  restores the JSON.  It does **not** reboot the phone.

## Install (manual, from a root shell)

Review the rules below first.  Then, from the directory containing these files:

```sh
sh apply-defaults.sh
```

Or manually:

```sh
cp fake_cmdline.txt /data/adb/ksu/susfs_cmdline.txt
chmod 600 /data/adb/ksu/susfs_cmdline.txt
ksu_susfs config restore susfs-default.json
```

The profile is applied by BakaSU's existing `post-fs-data` and
`boot-completed` SUSFS hooks on the next boot; reboot manually when ready.
Do not install it with `ksu_susfs config restore` and expect immediate
effect without a reboot.

Read-only verification after install/reboot:

```sh
ksu_susfs config list_all
ksu_susfs show enabled_features
uname -r
cat /proc/cmdline
```

## Rules and safety rationale

| Rule | Default | Why it is safe |
| --- | --- | --- |
| `sus_path` | `/data/adb` (`is_loop: false`) | Hides the entire KSU/module/root data tree from ordinary app UIDs (`>= 10000`) in path lookups and directory listings. Normal apps already have no access to `/data/adb`; root, `ksu`-domain processes and the BakaSU manager remain able to reach it. `is_loop` is off because the directory inode is stable; enable it only if a target path is frequently replaced. |
| `sus_kstat` | `/system/etc/hosts`, `Statically`, atime/mtime/ctime `1230768000` (2009-01-01 UTC) | Spoofs only the timestamps to the stock Android system-image epoch; `ino`, `dev`, `nlink`, `size`, `blocks` and `blksize` are `null` so they are preserved. This hides timestamp changes if a hosts/adblock module replaces the file and is inert when the stock file is in place. It avoids hard-coded device inode/device numbers or fake file sizes that could break readers. |
| `uname` | release `4.9.337-perf+`, version `#1 SMP PREEMPT Fri Jan 1 00:00:00 UTC 2027` | Hides the custom `-RedShift` suffix and build timestamp while keeping the 4.9.337 ABI/version. Only the `uname(2)` strings change; module ABI and kernel behavior are untouched. Use `"default"` for either field to disable that spoof, or replace both with your stock ROM's `uname -r` / `uname -v` values. |
| `cmdline_or_bootconfig` | `/data/adb/ksu/susfs_cmdline.txt` | Spoofs `/proc/cmdline` from `fake_cmdline.txt` (effective for all processes). The file removes the forced `kernelsu.force_feature=selinux_hide:1` token, uses placeholder serial/`PARTUUID`, and reports `verifiedbootstate=green` / `realmebootstate=green`. Android init has already parsed the real cmdline before this boot-completed spoof is applied. If the file is missing, SUSFS logs a warning and leaves cmdline spoofing off. Regenerate the file from the real cmdline if your ROM/bootloader arguments differ. |
| `avc_log_spoofing` | `true` | Masks the `su`/KSU target context in AVC audit messages so `/proc/<pid>`/log-based domain enumeration does not expose it. Set to `false` temporarily when debugging SELinux denials. |
| `hide_sus_mnts_for_non_su_procs` | `false` | Intentionally off: Zygisk/ZygiskSU needs to see SUS mounts while loading modules. Enable only if you are not using Zygisk (or use a compatible module such as TreatWheel); otherwise module mounting can break. |
| `logging` | `false` | Keeps SUSFS runtime logging out of `dmesg` in normal production use. The compile-time `CONFIG_KSU_SUSFS_ENABLE_LOG` feature remains available for diagnostics. |
| `sus_path_uid_filter` | `com.resukisu.resukisu` | Explicitly allows the BakaSU manager app to see `/data/adb` so direct manager/WebUI/module file access keeps working. Every other app UID is still hidden from SUS paths. |
| `open_redirect` | empty | The kernel feature is enabled, but no redirects are invented by default: both target and redirected paths must exist, the caller must clone permissions/SELinux context, and redirects are only active for the chosen UID scheme (`0` NonApp, `1` RootExceptSu, `2` NonSu, `3` UnmountedApp, `4` Unmounted). Add one only when you have a specific file to redirect. |
| `sus_map` | empty | Hides selected mmapped files from proc maps; no default because arbitrary paths can affect app behavior. Add the real backing path only for a mapping you intend to hide. |
| `priority_uid_filter` | empty | Optional anti-enumeration filter for `get/setpriority` and `ioprio_get/set`; no app is filtered unless you add its package name. |

`open_redirect` and `sus_map` are opt-in on purpose.  A safe open-redirect
example (requires both paths to exist and matching permissions/context):

```json
"open_redirect": [
  {
    "target_path": "/system/etc/hosts",
    "redirected_path": "/data/adb/ksu/hosts",
    "uid_scheme": "NonApp"
  }
]
```

## Notes and rollback

- `selinux_hide` is not part of this JSON; RedShift forces BakaSU's
  `selinux_hide` feature at boot with
  `kernelsu.force_feature=selinux_hide:1` in `CONFIG_CMDLINE_EXTEND`. It is
  therefore active independently of the SUSFS profile.
- Roll back the profile with `ksu_susfs config restore` (no path) or by
  removing `/data/adb/ksu/.susfs.json` and
  `/data/adb/ksu/susfs_cmdline.txt`, then reboot.
- For an unmodified raw b2 image, before installing this profile, `uname -r`
  reports `4.9.337-RedShift` and `/proc/cmdline` contains the forced
  `kernelsu.force_feature=selinux_hide:1` token. That is expected; the profile
  is what hides those user-visible strings.
