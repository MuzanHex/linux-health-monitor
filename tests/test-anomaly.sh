#!/usr/bin/env bash
# Tests for anomaly detection.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

calm=(); for ((i = 0; i < 24; i++)); do calm+=(400); done
backup=("${calm[@]}"); backup[10]=780 backup[11]=780 backup[12]=780

fresh; at -10000; seed 4 -60 "${calm[@]}"; memory 70
at 0
equal "unusual use is a warning" 1 "$CODE"
contains "the usual level is explained" "Memory usage is unusual: 70.0%, normally up to 40.0% at this time" \
    "$(<"$WORK/reports/latest.txt")"
at 5; at 10
equal "an anomaly also needs three checks" "NEW" "$(events)"
memory 85; at 15; at 20; at 25
equal "crossing the limit does not end the anomaly" "NEW NEW" "$(events)"

fresh; at -10000; seed 4 -60 "${calm[@]}"; memory 55; at 0
equal "a small rise is not an anomaly" 0 "$CODE"
fresh; at -10000; seed 4 -60 "${backup[@]}"; memory 78; at 0
equal "a daily backup is normal at its usual time" 0 "$CODE"
fresh; at -10000; seed 4 300 "${backup[@]}"; seed 4 -60 "${calm[@]}"; memory 78; at 0
equal "the same backup at another time is unusual" 1 "$CODE"
fresh; at -10000; seed 2 -60 "${calm[@]}"; memory 70; at 0
equal "two days are not enough to judge" 0 "$CODE"
contains "learning progress is shown" "2 of 3 days" "$(<"$WORK/reports/latest.txt")"
echo 'ANOMALY_DETECTION=no' >>"$WORK/test.conf"; seed 4 -60 "${calm[@]}"; at 5
equal "anomaly detection can be turned off" 0 "$CODE"

finish
