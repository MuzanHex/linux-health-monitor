#!/usr/bin/env bash
# Tests for the systemd timer. The cron tests are in test-core.sh.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

UNITS="$HOME/.config/systemd/user"
healthy
cp "$WORK/test.conf" "$WORK/it's 100%.conf"
echo '0 1 * * * /my/backup' >"$FAKE/cron.out"
run schedule install --every 5 --config "$WORK/test.conf"

run schedule install --with systemd --every 10 --config "$WORK/it's 100%.conf"
equal "timer install succeeds" 0 "$CODE"
contains "timer has the interval" "OnCalendar=*:0/10" "$(<"$UNITS/linux-health-monitor.timer")"
contains "paths are quoted for systemd" "--config \"$WORK/it's 100%%.conf\"" \
    "$(<"$UNITS/linux-health-monitor.service")"
contains "alerts do not count as unit failures" "SuccessExitStatus=1 2" \
    "$(<"$UNITS/linux-health-monitor.service")"
contains "timer is started" "enable --now linux-health-monitor.timer" "$(<"$FAKE/user.log")"
equal "the cron schedule is replaced" '0 1 * * * /my/backup' "$(<"$FAKE/cron.out")"
run schedule status
contains "status shows the timer" "Scheduled with systemd: OnCalendar=*:0/10, timer is active" "$OUTPUT"

run schedule install --every 60 --config "$WORK/test.conf"
equal "cron replaces the timer" no "$(yes_no test -e "$UNITS/linux-health-monitor.timer")"
contains "hourly cron is used" "0 * * * * " "$(<"$FAKE/cron.out")"

before=$(<"$FAKE/cron.out"); touch "$FAKE/user.denied"
run schedule install --with systemd --config "$WORK/test.conf"
equal "a timer that cannot start exits 3" 3 "$CODE"
equal "the old schedule then stays" "$before" "$(<"$FAKE/cron.out")"
equal "no unit files are left behind" no "$(yes_no test -e "$UNITS/linux-health-monitor.service")"
rm "${FAKE:?}/user.denied"

run schedule install --with systemd --every 60 --config "$WORK/test.conf"
contains "hourly timer is used" "OnCalendar=hourly" "$(<"$UNITS/linux-health-monitor.timer")"
run schedule remove; run schedule status
equal "remove stops the timer" "Not scheduled" "$OUTPUT"
run schedule install --with magic
equal "an unknown method is refused" 3 "$CODE"

finish
