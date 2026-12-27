#!/usr/bin/env bash
# Tests for the history database and running without it.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

fresh; disk 100000 "/it's; DROP TABLE samples;--"; at 0; at 5
equal "mount names cannot inject SQL" "2|/it's; DROP TABLE samples;--" \
    "$(sql 'SELECT count(*), mount FROM disk_samples JOIN samples USING (ts)')"
before=$(sql .dump | cksum)
run --config "$WORK/test.conf"
equal "looking at a report changes nothing" "$before" "$(sql .dump | cksum)"
at $((40 * 1440))
equal "old history is deleted" 1 "$(sql 'SELECT count(*) FROM samples')"
equal "the database is private" 600 "$(stat -c %a "$DB")"

fresh; disk 850000; at 0; run history --config "$WORK/test.conf"
contains "history lists days" "2026-06-01       1" "$OUTPUT"
contains "history lists events" "NEW       [WARNING] Disk / is at 85.0%" "$OUTPUT"
rm -rf "$WORK/reports"; run history --config "$WORK/test.conf"
equal "history without data exits 3" 3 "$CODE"

fresh; mkdir -p "$WORK/reports"; echo 'this is not a database, only some text' >"$DB"; disk 950000; at 0
equal "a damaged database does not stop monitoring" 2 "$CODE"
contains "a damaged database is reported" "History is not working" "$(<"$WORK/reports/latest.txt")"
contains "alerts are still logged without history" "Disk / is at 95.0%" "$(<"$LOG")"

fresh; mkdir "$WORK/nosql"
for tool in awk bash cat date dirname env find flock grep iconv ln mkdir mktemp mv ps readlink rm sort timeout; do
    ln -s "$(command -v "$tool")" "$WORK/nosql/$tool"
done
for tool in df ps systemctl sleep; do ln -sf "$FAKE/$tool" "$WORK/nosql/$tool"; done
OUTPUT=$(PATH="$WORK/nosql" "$APP" --config "$WORK/test.conf" --save 2>&1); CODE=$?
equal "missing sqlite3 is a warning" 1 "$CODE"
contains "missing sqlite3 is explained" "sqlite3 is not installed" "$OUTPUT"
echo 'HISTORY=no' >>"$WORK/test.conf"
OUTPUT=$(PATH="$WORK/nosql" "$APP" --config "$WORK/test.conf" --save 2>&1); CODE=$?
equal "sqlite3 is not needed with HISTORY=no" 0 "$CODE"

fresh; "$APP" --config "$WORK/test.conf" --save | true
equal "reports are saved even if output is cut" yes "$(yes_no test -s "$WORK/reports/latest.txt")"

finish
