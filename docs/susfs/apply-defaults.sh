#!/system/bin/sh
# Restore the RedShift default SUSFS profile manually from a root shell.
# b5 normally seeds this profile automatically on first boot; use this script
# for manual recovery or after customizing the profile.  Review
# docs/susfs/README.md first.  This script does not reboot the device; reboot
# manually for post-fs-data/boot-completed hooks to apply the configuration.
set -e

DIR=$(dirname "$0")
ADB_KSU=/data/adb/ksu

if [ "$(id -u)" != "0" ]; then
    echo "error: run as root" >&2
    exit 1
fi

if [ ! -x /data/adb/ksu/bin/ksu_susfs ]; then
    echo "error: /data/adb/ksu/bin/ksu_susfs not found" >&2
    exit 1
fi

mkdir -p "$ADB_KSU"
cp "$DIR/fake_cmdline.txt" "$ADB_KSU/susfs_cmdline.txt"
chmod 600 "$ADB_KSU/susfs_cmdline.txt"

/data/adb/ksu/bin/ksu_susfs config restore "$DIR/susfs-default.json"
echo "Default SUSFS config installed; reboot to apply."
echo "Note: auto-seeding stays disabled if /data/adb/ksu/.redshift_profile_disabled exists."
