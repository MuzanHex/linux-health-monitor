#!/usr/bin/env bash
# Shows the smart features on a simulated server: four quiet days, then a
# memory leak. Nothing on this computer is changed.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

echo demo-server >"$HM_PROC_ROOT/sys/kernel/hostname"
printf '#!/bin/sh\necho "2210 5242880 java"; echo "1804 524288 postgres"\n' >"$FAKE/ps"
printf '#!/bin/sh\necho "2026-06-01T12:03:12+00:00 demo-server java[2210]: OutOfMemoryError: Java heap space"\n' \
    >"$FAKE/journalctl"
usage() { # PERCENT of 8 GiB
    printf 'MemTotal: 8388608 kB\nMemAvailable: %d kB\n' "$(((100 - $1) * 83886))" >"$HM_PROC_ROOT/meminfo"
}

fresh
echo '/dev/sda1 ext4 104857600 41943040 57671680 43% /' >"$FAKE/df.out"
usage 38; at -10000
calm=(); for ((i = 0; i < 24; i++)); do calm+=(380); done
seed 4 -60 "${calm[@]}"

minute=0
for percent in 39 66 72 78 85 91 96 40 39; do
    usage "$percent"; at "$minute"
    printf '%s  memory %s%%  ->  %s\n' "$(date -d "@$HM_NOW" '+%H:%M')" "$percent" \
        "$(sed -n 's/^Status: *//p' "$WORK/reports/latest.txt")"
    [[ $percent != 78 ]] || report=$(<"$WORK/reports/latest.txt")
    minute=$((minute + 5))
done
printf '\n--- alerts.log: only the changes that matter ---\n'
cat "$LOG"
printf '\n--- the report at 12:15 ---\n%s\n' "$report"
