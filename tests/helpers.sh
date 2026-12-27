# shellcheck shell=bash
# shellcheck disable=SC2034  # Variables such as CODE are read by the test files.
# Shared by the test files. System commands and /proc are replaced with fakes,
# so results do not depend on this machine and the real crontab is never touched.
set -uo pipefail
export LC_ALL=C

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
APP="$ROOT/bin/health-monitor"
export TZ=UTC
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
PASSED=0 FAILED=0

# ---------- helpers ----------
equal() { # DESCRIPTION EXPECTED ACTUAL
    if [[ $2 == "$3" ]]; then
        PASSED=$((PASSED + 1)); printf 'ok    %s\n' "$1"
    else
        FAILED=$((FAILED + 1)); printf 'FAIL  %s\n        expected: %q\n        actual:   %q\n' "$@"
    fi
}
contains() { # DESCRIPTION NEEDLE TEXT
    if [[ $3 == *"$2"* ]]; then equal "$1" yes yes; else equal "$1" "...$2..." "$3"; fi
}
run() { OUTPUT=$("$APP" "$@" 2>&1); CODE=$?; }
json_get() { # JSON PYTHON_EXPRESSION
    # Decode strictly, so broken UTF-8 counts as invalid JSON.
    printf '%s' "$1" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.buffer.read().decode("utf-8"))
print(eval(sys.argv[1]))' "$2" 2>&1
}
yes_no() { if "$@"; then echo yes; else echo no; fi; }
finish() {
    printf '%d passed, %d failed\n' "$PASSED" "$FAILED"
    ((FAILED == 0))
}

# ---------- fake system ----------
FAKE="$WORK/fake"
export HM_PROC_ROOT="$WORK/proc" HOME="$WORK/home" FAKE
unset XDG_CONFIG_HOME XDG_STATE_HOME
mkdir -p "$FAKE" "$HOME" "$HM_PROC_ROOT/sys/kernel" "$HM_PROC_ROOT/10" "$HM_PROC_ROOT/11"
printf 'cpu  100 0 100 800 0 0 0 0 0 0\ncpu0 50 0 50 400\ncpu1 50 0 50 400\n' >"$HM_PROC_ROOT/stat"
echo '0.50 0.40 0.30 1/200 999' >"$HM_PROC_ROOT/loadavg"
echo '90061.55 1000.00' >"$HM_PROC_ROOT/uptime"
echo testhost >"$HM_PROC_ROOT/sys/kernel/hostname"
echo 6.1-test >"$HM_PROC_ROOT/sys/kernel/osrelease"
echo '10 (web server) S 1 1 1 0 -1 0 0 0 0 0 300 200 0 0 20 0 1 0 5' >"$HM_PROC_ROOT/10/stat"
echo '11 (odd) name) Z 1 1 1 0 -1 0 0 0 0 0 5 5 0 0 20 0 1 0 5' >"$HM_PROC_ROOT/11/stat"

cat >"$FAKE/df" <<'SH'
#!/bin/sh
echo 'Filesystem Type 1024-blocks Used Available Capacity Mounted on'
cat "$FAKE/df.out"
SH
cat >"$FAKE/ps" <<'SH'
#!/bin/sh
printf '   10 204800 web server\n   11  1024 say "hi"\\\n'
printf '   12   512 caf\303\n   13   256 \033[31mred\n'
SH
cat >"$FAKE/systemctl" <<'SH'
#!/bin/sh
if [ "$1" = --user ]; then
    echo "$*" >>"$FAKE/user.log"
    [ "$2" = is-active ] && echo active
    [ ! -f "$FAKE/user.denied" ]; exit
fi
if [ "$1" = list-units ]; then cat "$FAKE/failed.out"; exit; fi # missing file = failure
for name; do :; done
case $name in
    good) printf 'LoadState=loaded\nActiveState=active\n' ;;
    dead) printf 'LoadState=loaded\nActiveState=inactive\n' ;;
    broken) exit 1 ;;
    *) printf 'LoadState=not-found\nActiveState=inactive\n' ;;
esac
SH
cat >"$FAKE/crontab" <<'SH'
#!/bin/sh
if [ "$1" = -l ]; then
    if [ -f "$FAKE/cron.denied" ]; then echo 'permission denied' >&2; exit 1; fi
    [ -f "$FAKE/cron.out" ] || { echo 'no crontab for tester' >&2; exit 1; }
    cat "$FAKE/cron.out"
else
    cat >"$FAKE/cron.new" && mv "$FAKE/cron.new" "$FAKE/cron.out"
fi
SH
cat >"$FAKE/journalctl" <<'SH'
#!/bin/sh
echo "$*" >>"$FAKE/journal.log"
case "$*" in
    *--unit=*) echo '2026-06-01T11:00:00+00:00 host dead[1]: cannot open "config"' ;;
    *) printf '2026-06-01T11:59:00+00:00 host app[2]: \033[31mdisk error\n'
       echo '2026-06-01T11:59:00+00:00 host app[2]: second error' ;;
esac
SH
cat >"$FAKE/curl" <<'SH'
#!/bin/sh
echo "$*" >>"$FAKE/curl.args"
cat >>"$FAKE/curl.stdin"
for last; do :; done
[ ! -f "$FAKE/offline" ] || { echo 'curl: (6) Could not resolve host' >&2; exit 6; }
cat "${last#text@}" >>"$FAKE/telegram.out"
SH
cat >"$FAKE/sendmail" <<'SH'
#!/bin/sh
cat >>"$FAKE/mail.out"
SH
printf '#!/bin/sh\nexit 0\n' >"$FAKE/sleep"
chmod +x "$FAKE"/*
export PATH="$FAKE:$PATH"

healthy() {
    printf 'MemTotal: 1000000 kB\nMemFree: 1 kB\nMemAvailable: 600000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' \
        >"$HM_PROC_ROOT/meminfo"
    echo '/dev/a ext4 1000 400 500 45% /' >"$FAKE/df.out"
    : >"$FAKE/failed.out"
    printf 'SERVICES="good"\nREPORT_DIR="%s/reports"\n' "$WORK" >"$WORK/test.conf"
}

# ---------- simulated time and history ----------
START=1780315200 # 2026-06-01 12:00:00 UTC
DB="$WORK/reports/history.db"
LOG="$WORK/reports/alerts.log"

fresh() { rm -rf "${WORK:?}/reports"; healthy; }
at() { # MINUTES_AFTER_START: one saved check at that time
    export HM_NOW=$((START + $1 * 60))
    run --config "$WORK/test.conf" --save --quiet
}
memory() { # PERCENT
    printf 'MemTotal: 1000000 kB\nMemAvailable: %d kB\n' "$(((100 - $1) * 10000))" >"$HM_PROC_ROOT/meminfo"
}
disk() { echo "/dev/a ext4 1000000 $1 $((1000000 - $1)) 0% ${2:-/}" >"$FAKE/df.out"; } # USED_KB [MOUNT]
events() { sed -E 's/^[^ ]+ ([A-Z]+) .*/\1/' "$LOG" | paste -sd ' '; }
sql() { sqlite3 -batch -init /dev/null "$DB" "$1"; }
seed() { # DAYS MINUTE_OFFSET MEMORY_TENTHS...: samples every 5 minutes on earlier days
    local days=$1 offset=$2 day n value query="BEGIN;"
    shift 2
    for ((day = 1; day <= days; day++)); do
        n=0
        for value in "$@"; do
            query+="INSERT OR REPLACE INTO samples SELECT t, (t % 86400) / 60, 0, $value, 0, 0, 1
                FROM (SELECT $START - $day * 86400 + ($offset + $n * 5) * 60 AS t);"
            n=$((n + 1))
        done
    done
    sql "$query COMMIT;"
}
