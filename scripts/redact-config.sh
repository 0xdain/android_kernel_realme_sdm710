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
    "$1"
