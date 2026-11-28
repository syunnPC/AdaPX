#!/bin/sh
# SPDX-License-Identifier: Apache-2.0

set -eu

host=$1
object=$2
input=$3
expected=$4
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM

if ! "$host" --serial-boot --steps "${GDP_TEST_STEPS:-8000000}" \
    --storage-arrays "${GDP_TEST_STORAGE_ARRAYS:-1}" --serial-in "$input" \
    --serial-out "$work/serial" "$object" 2> "$work/diagnostics"; then
    cat "$work/diagnostics" >&2
    exit 1
fi
if ! grep -Eq '^Breakpoint at IP=[0-9]+$' "$work/diagnostics"; then
    cat "$work/diagnostics" >&2
    cat "$work/serial" >&2
    exit 1
fi

if [ "${5:-}" = --clocks ]; then
    clock_pattern='[0-9a-f]{8}'
    sed -nE "s/^clock ($clock_pattern)$/\1/p" "$work/serial" > "$work/clocks"
    {
        read -r first
        read -r second
        test "$((0x$first))" -gt 0
        test "$((0x$first))" -lt "$((0x$second))"
    } < "$work/clocks"
    sed -E "s/^clock $clock_pattern$/clock/" "$work/serial" > "$work/normalized"
    cmp "$expected" "$work/normalized"
else
    cmp "$expected" "$work/serial"
fi
