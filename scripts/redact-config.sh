#!/bin/sh
# Redact RedShift-specific hardening options from the embedded IKCONFIG blob.
#
# Android 17's Debug.isVmapStack() requires /proc/config.gz to exist, so
# CONFIG_IKCONFIG and CONFIG_IKCONFIG_PROC must stay enabled.  The exposed
# blob, however, does not need to advertise the KernelSU/SUSFS hiding stack,
# the forced feature cmdline, or the custom localversion.  Remove those lines
# only from the copy embedded for /proc/config.gz; the real build .config is
# unchanged.

set -eu

if [ "$#" -ne 1 ]; then
    echo "usage: $0 <kernel .config>" >&2
    exit 2
fi

grep -Ev \
    -e '^CONFIG_KSU([A-Za-z0-9_]*=|$)' \
    -e '^# CONFIG_KSU[A-Za-z0-9_]* is not set$' \
    -e '^# KernelSU' \
    -e 'SUSFS' \
    -e 'BakaSU' \
    -e 'simonpunk' \
    -e 'hook check' \
    -e 'compile failed' \
    -e 'If anything mismatch' \
    -e '^# -+' \
    -e '^CONFIG_LOCALVERSION=' \
    -e '^CONFIG_CMDLINE([A-Za-z0-9_]*=|$)' \
    -e '^# CONFIG_CMDLINE[A-Za-z0-9_]* is not set$' \
    "$1" | awk '
function is_header(i) {
    return lines[i] == "#" && i + 2 <= n &&
           substr(lines[i + 1], 1, 2) == "# " && lines[i + 2] == "#"
}
{ lines[++n] = $0 }
END {
    last_blank = 1
    for (i = 1; i <= n; i++) {
        if (lines[i] == "#") {
            if (is_header(i)) {
                print lines[i]
                print lines[i + 1]
                print lines[i + 2]
                i += 2
                last_blank = 0
            }
            continue
        }
        if (lines[i] == "") {
            if (last_blank)
                continue
            last_blank = 1
        } else {
            last_blank = 0
        }
        print lines[i]
    }
}'
