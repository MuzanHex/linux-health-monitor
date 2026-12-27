#!/usr/bin/env bash
# Tests for disk-full forecasts.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

grow() { # KB_PER_HOUR JUMP_KB HOURS MOUNT [JUMP_HOURS_AGO]: usage reaches 500000 now
    sql "WITH RECURSIVE h(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM h WHERE n < $3)
        INSERT INTO disk_samples SELECT $START - n * 3600, '$4',
            500000 - n * $1 - (CASE WHEN n > ${5:-24} THEN $2 ELSE 0 END), 0 FROM h;"
}
forecast() { json_get "$(<"$WORK/reports/latest.json")" 'd["disks"][0]["days_until_full"]'; }
fresh; disk 500000; at -20000; grow 5000 0 48 /; at 0
equal "steady growth gives the days until full" 4 "$(forecast)"
contains "a disk that fills soon is a warning" "Disk / will be full in about 4 days" \
    "$(<"$WORK/reports/latest.txt")"
fresh; disk 500000; at -20000; grow 500 0 48 /; at 0
equal "a distant date is shown without an alert" "41 0" "$(forecast) $CODE"
for hours_ago in 6 12 24 36; do
    fresh; disk 500000; at -20000; grow 0 200000 48 / "$hours_ago"; at 0
    equal "a big download $hours_ago hours ago is not steady growth" "None 0" "$(forecast) $CODE"
done
fresh; disk 500000; at -20000; grow 5000 100000 48 / 12; at 0
equal "steady growth is still seen despite a big download" 4 "$(forecast)"
fresh; disk 500000; at -20000; grow 5000 0 20 /; at 0
equal "less than a day of data gives no forecast" "None 0" "$(forecast) $CODE"

finish
