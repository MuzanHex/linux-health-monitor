#!/usr/bin/env bash
# Tests for alert events: confirmation, repeats, reminders and recovery.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

fresh; memory 85
at 0; at 5
equal "two bad memory checks stay quiet" "" "$(events)"
at 10
equal "the third bad check in a row sends one alert" "NEW" "$(events)"
at 15; at 20
equal "the same alert is not repeated" "NEW" "$(events)"
contains "alerts name the top process" "top process: web server (PID 10)" "$(<"$LOG")"
memory 97; at 25; memory 85; at 30; memory 97; at 35
equal "getting worse is reported only once" "NEW WORSE" "$(events)"
memory 40; at 40
equal "one good check is not a recovery" "NEW WORSE" "$(events)"
memory 85; at 45; memory 40; at 50
equal "a new bad check restarts the recovery count" "NEW WORSE" "$(events)"
at 55
equal "two good checks are a recovery" "NEW WORSE RECOVERED" "$(events)"
contains "recovery shows how long it lasted" "After 0d 0h 55m" "$(tail -1 "$LOG")"

fresh; memory 85; at 0; at 5; memory 40; at 10; memory 85; at 15; at 20
equal "short peaks never send an alert" "" "$(events)"
fresh; memory 85; at 0; at 5; at 600
equal "checks before a long gap do not count" "" "$(events)"

fresh; disk 850000; at 0
equal "a full disk is reported at once" "NEW" "$(events)"
at 1435; at 1440; at 1445
equal "an active alert is repeated after 24 hours" "NEW REMINDER" "$(events)"
: >"$FAKE/df.out"; at 1450; at 1455; at 1460
equal "missing disk data is not a recovery" "NEW REMINDER NEW" "$(events)"
disk 100000; at 1465; at 1470
equal "disk recovers when data is back" "NEW REMINDER NEW RECOVERED RECOVERED" "$(events)"

fresh; echo 'bad.service loaded failed failed Bad' >"$FAKE/failed.out"; at 0
rm "$FAKE/failed.out"; at 5; at 10
equal "unreadable systemd state is not a recovery" "NEW NEW" "$(events)"

fresh; echo 'SERVICES="dead"' >>"$WORK/test.conf"
echo 'dead.service loaded failed failed Dead' >"$FAKE/failed.out"; at 0
equal "a failed service is reported once, not twice" "NEW" "$(events)"

finish
