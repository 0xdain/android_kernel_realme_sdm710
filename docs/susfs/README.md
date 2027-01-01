# RedShift default SUSFS profile

RedShift enables the SUSFS v2.4.0 kernel features, but BakaSU/SUSFS keeps its
runtime rules in a userspace persisted file (`/data/adb/ksu/.susfs.json`).
To make the safe defaults work with zero configuration, RedShift b5 embeds
this profile in the kernel and seeds it on first boot.  The profile in this
directory is the source of truth for that embedded copy.

## Files

- `susfs-default.json` — complete SUSFS config version 2 backup accepted by
  `ksu_susfs config restore`.
- `fake_cmdline.txt` — sanitized fake `/proc/cmdline` used by the profile.
- `apply-defaults.sh` — optional root helper for manual recovery or for
  restoring the documented profile after customizing it.  It does **not**
  reboot the phone.

## Zero-config first boot

On the first `post-fs-data`, before BakaSU's SUSFS hook reads its persisted
config, the kernel checks `/data/adb/ksu`:

- If `.redshift_profile_disabled` exists, auto-seeding is off.
- If `.susfs.json` **or** `susfs_cmdline.txt` already exists, the kernel
  leaves the existing configuration untouched.
- Otherwise it writes the embedded `susfs_cmdline.txt` and `.susfs.json`
  (mode `0600`, fsynced), then records the current boot ID in
  `.redshift_profile_boot_id`.

The existing ksud hooks then apply the seeded profile in the same boot:
`post-fs-data` applies uname spoofing, AVC log spoofing, logging and SUSFS
mount options; `boot-completed` applies cmdline spoofing, static kstat and
`sus_path` rules.  No user script or manual configuration is required.

If any of the writes fail, the kernel removes the partial files and does not
create a tracking marker, so the next boot can retry safely.  Seeded files
are created with `O_EXCL` and are never written over an existing file.

### Success tracking and automatic rollback

At kernel `on_boot_completed()`, if the tracking marker matches the current
boot ID, the kernel writes `.redshift_profile_success_boot_id` with that boot
ID.  On the next boot:

- If the previous tracked boot reached `boot-completed`, the profile stays
  active and the tracking marker is advanced to the new boot ID.
- If the previous tracked boot did **not** reach `boot-completed`, the kernel
  treats the boot as a failure: it removes `.susfs.json` and
  `susfs_cmdline.txt` only if they still byte-for-byte match the embedded
  defaults, removes the tracking markers, and creates
  `.redshift_profile_disabled`.  The following boots leave auto-seeding off.
  Any user-modified files are preserved rather than deleted.

The kernel uses its own success marker because ksud deletes
`.last_success_boot_id` immediately before reporting `post-fs-data` to the
kernel.  The standard ksud file is still written by ksud at boot completion
and is not modified by this mechanism.

**On-device validation (2027-01-01):** on the RMX1971 running b7 (same kernel
source as final b8), after backing up the profile files,
`.redshift_profile_boot_id` was set to a synthetic stale boot ID while
`.redshift_profile_success_boot_id` held the current boot ID. After reboot
the kernel logged `zero-config: previous boot did not complete; rolling back
default profile` and `zero-config: rolled back and disabled auto-seeding`;
it removed `.susfs.json` and `susfs_cmdline.txt`, removed both markers and
created `.redshift_profile_disabled`. The device booted normally with the
real uname/cmdline and no data or module loss. Restoring the backed-up files
and deleting the disabled marker, then rebooting, logged
`zero-config: default profile active` and advanced both markers to the new
boot ID. See `docs/releases/20270101-b8.md` for the recorded results.

### Changing, disabling or re-enabling

- **Edit through BakaSU/ksud**: once `.susfs.json` differs from the embedded
  defaults (or either seeded file is removed), the next boot preserves the
  files, stops kernel tracking, and writes `.redshift_profile_disabled`.
  Your configuration continues to be applied by ksud.
- **Disable auto-seeding explicitly**:

  ```sh
  touch /data/adb/ksu/.redshift_profile_disabled
  ```

  Existing profile files are still read by ksud; remove them too if you want
  no SUSFS profile at all:

  ```sh
  rm -f /data/adb/ksu/.susfs.json /data/adb/ksu/susfs_cmdline.txt
  ```

- **Re-enable after rollback**: remove the disabled marker and, to regenerate
  the exact defaults, remove both profile files, then reboot:

  ```sh
  rm -f /data/adb/ksu/.redshift_profile_disabled \
        /data/adb/ksu/.redshift_profile_boot_id \
        /data/adb/ksu/.redshift_profile_success_boot_id \
        /data/adb/ksu/.susfs.json \
        /data/adb/ksu/susfs_cmdline.txt
  ```

- **Manual restore**: run `sh apply-defaults.sh` from a root shell (review the
  values below first).  Reboot manually for the hooks to apply the config.

Internal state files (all under `/data/adb/ksu`):

| File | Purpose |
| --- | --- |
| `.redshift_profile_boot_id` | Boot ID of the current tracked seed attempt. |
| `.redshift_profile_success_boot_id` | Boot ID of the last tracked boot that reached boot-completed. |
| `.redshift_profile_disabled` | Sticky opt-out written by rollback/user divergence or created manually. |

Read-only verification after install/reboot:

```sh
ksu_susfs config list_all
ksu_susfs show enabled_features
uname -r
uname -v
cat /proc/cmdline
```

## Rules and safety rationale

| Rule | Default | Why it is safe |
| --- | --- | --- |
| `sus_path` | `/data/adb` (`is_loop: false`) | Hides the entire KSU/module/root data tree from ordinary app UIDs (`>= 10000`) in path lookups and directory listings. Normal apps already have no access to `/data/adb`; root, `ksu`-domain processes, `su`, and the active BakaSU manager remain able to reach it. The kernel always exempts the active manager UID in addition to the explicit package filter, so dynamic/alternate manager package names keep working. `is_loop` is off because the directory inode is stable; enable it only if a target path is frequently replaced. |
| `sus_kstat` | `/system/etc/hosts`, `Statically`, atime/mtime/ctime `1230768000` (2009-01-01 UTC) | Spoofs only the timestamps to the stock Android system-image epoch; `ino`, `dev`, `nlink`, `size`, `blocks` and `blksize` are `null` so they are preserved. This hides timestamp changes if a hosts/adblock module replaces the file and is inert when the stock file is in place. It avoids hard-coded device inode/device numbers or fake file sizes that could break readers. |
| `uname` | release `4.9.337-perf+`, version `#1 SMP PREEMPT Fri Jun 23 08:45:12 UTC 2023` | Hides the custom `-RedShift` suffix and build timestamp while keeping the 4.9.337 ABI/version. The values are a plausible generic 4.9.337 identity, not a claim to match a specific ROM's stock build; adjust them if your ROM expects different values. Use `"default"` for either field to disable that spoof, or replace both with your ROM's real `uname -r` / `uname -v` values. Only the `uname(2)` strings change; module ABI and kernel behavior are untouched. |
| `cmdline_or_bootconfig` | `/data/adb/ksu/susfs_cmdline.txt` | Spoofs `/proc/cmdline` from `fake_cmdline.txt` (effective for all processes). The file removes the forced `kernelsu.force_feature=selinux_hide:1` token, uses placeholder serial/`PARTUUID`, and reports `verifiedbootstate=green` / `realmebootstate=green`. Android init has already parsed the real cmdline before this boot-completed spoof is applied. If the file is missing, SUSFS logs a warning and leaves cmdline spoofing off. Regenerate the file from the real cmdline if your ROM/bootloader arguments differ. |
| `avc_log_spoofing` | `true` | Masks the `su`/KSU target context in AVC audit messages so `/proc/<pid>`/log-based domain enumeration does not expose it. Set to `false` temporarily when debugging SELinux denials. |
| `hide_sus_mnts_for_non_su_procs` | `false` | Intentionally off: Zygisk/ZygiskSU needs to see SUS mounts while loading modules. Enable only if you are not using Zygisk (or use a compatible module such as TreatWheel); otherwise module mounting can break. |
| `logging` | `false` | Keeps SUSFS runtime logging out of `dmesg` in normal production use. The compile-time `CONFIG_KSU_SUSFS_ENABLE_LOG` feature remains available for diagnostics. |
| `sus_path_uid_filter` | `com.resukisu.resukisu` | Explicitly allows the BakaSU manager app to see `/data/adb` so direct manager/WebUI/module file access keeps working. Every other app UID is still hidden from SUS paths. The kernel also exempts the active manager UID registered by KernelSU, covering alternate/dynamic managers even when this list is stale. |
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

## Compatibility notes

- **Manager and `su`**: manager UID exemption in the SUSFS `sus_path` filter
  and the explicit package entry keep manager/module management working.
  `su` runs in the `ksu` domain and root UIDs are not subject to the app
  `sus_path` filter, so root shells and module scripts still see `/data/adb`.
- **Zygisk and common modules**: `hide_sus_mnts_for_non_su_procs` is false so
  Zygisk can see SUS mounts while loading modules. `sus_path` only hides
  `/data/adb` lookups from unprivileged app UIDs, not the mount namespace used
  by root module daemons. If you do not use Zygisk and want stronger mount
  hiding, enable it in the manager (or edit the JSON) and reboot.
- **Existing user configuration**: the seeder only runs when both profile
  files are absent. Upgrading from b4 leaves any manually installed profile
  untouched. Deleting both files with no disabled marker causes the defaults
  to be seeded again on the next boot.

## Kernel and detection limits

The kernel-side changes do not make the device attest as a locked stock ROM:

- **Verified boot state remains observable**: the bootloader still unlocks
  the device. `/proc/cmdline` is spoofed to `androidboot.verifiedbootstate=green`
  and `androidboot.realmebootstate=green` after boot-completed, but Android
  properties such as `ro.boot.verifiedbootstate` and
  `ro.boot.realmebootstate` still read `orange` (and bootloader/vbmeta state
  remains unlocked).
- **Play Integrity hardware attestation** still sees the real boot state and
  key attestation; SUSFS profile spoofing does not forge a locked hardware
  chain.
- **Custom ROM and system properties** (build fingerprint, ROM name, package
  manager signatures, SELinux policy differences) are outside this profile.
- **`/proc/version`** is not rewritten by SUSFS uname spoofing: contexts
  allowed to read it (shell/root/ksu) still see the built-in
  `4.9.337-RedShift` banner with the Proton Clang build string. Untrusted app
  contexts are denied by SELinux on the tested ROM, but this is a remaining
  surface for contexts that can read it.
- **Early boot window**: ksud applies the cmdline spoof at `boot-completed`
  (after waiting for the FUSE mount), and `sus_path` rules are also applied
  at `boot-completed`. Very early processes or processes started before the
  hook runs may observe the real `/proc/cmdline` or paths.
- **Real cmdline in the boot image**: the forced
  `kernelsu.force_feature=selinux_hide:1` token still exists in the kernel
  command line at boot time; only `/proc/cmdline` is spoofed after
  boot-completed.
- **`/proc/config.gz` stays present** for Android 17's
  `Debug.isVmapStack()` check. The embedded copy is redacted at build time to
  remove `CONFIG_KSU*`, `CONFIG_KSU_SUSFS*`, `CONFIG_CMDLINE*` and
  `CONFIG_LOCALVERSION` values, but other generic kernel configuration
  remains visible.
- **Mount visibility**: with `hide_sus_mnts_for_non_su_procs=false`, mounted
  module files may remain visible to non-su processes that can inspect SUS
  mounts; this trade-off is required for Zygisk compatibility.
- **SELinux is still enforcing** and real denials are still audited. The b5
  App Zygote errno normalization only reports `-EINVAL` for failed `current`
  writes from `u:r:app_zygote:*` instead of `-EPERM`/`-EACCES`, preserving
  the denial and audit record.
- **Fingerprint/touch**: b5 keeps b4's `oppo_fp_common` fallback; the
  pre-existing `hx83112a_nf` touchpanel firmware reload warning on screen
  wake is unrelated to hiding and remains in kernel logs.
