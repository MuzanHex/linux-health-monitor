#!/usr/bin/env bash
# Tests for metrics, thresholds, reports, configuration and scheduling.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

# ---------- unit tests ----------
for file in common config collect alerts history events report schedule; do
    # shellcheck source=/dev/null
    source "$ROOT/lib/$file.sh"
done

equal "format tenths" 42.3 "$(fmt_tenths 423)"
equal "percentage is rounded" 333 "$(percent_tenths 1 3)"
equal "percentage of zero does not divide by zero" 0 "$(percent_tenths 5 0)"
equal "sizes are readable" "1.5 GiB" "$(human_kb 1572864)"
equal "CPU usage from two samples" 750 "$(cpu_usage_tenths 1000 800 1100 825)"
equal "CPU usage with no elapsed time" 0 "$(cpu_usage_tenths 1000 800 1000 800)"
equal "CPU usage never goes above 100%" 1000 "$(cpu_usage_tenths 1000 800 1100 790)"
equal "CPU total does not count guest time twice" "1000 800" "$(cpu_times)"
equal "process names may contain spaces and brackets" \
    $'10 500 S web server\n11 10 Z odd) name' "$(process_snapshot)"
equal "top CPU is measured between samples" $'1000 1 busy app\n200 2 b' \
    "$(top_cpu $'1 100 S busy app\n2 900 S b\n3 5 S idle' $'1 150 S busy app\n2 910 S b\n3 5 S idle\n4 99 S new' 100 2 5)"
equal "top CPU ignores a reused PID" "" "$(top_cpu '1 100 S old' '1 150 S new' 100 2 5)"
equal "JSON strings are escaped" '"a\"b\\c?"' "$(json_string $'a"b\\c\n')"

threshold_level() { # TENTHS
    reset_alerts
    check_threshold cpu CPU "$1" 80 95 cpu
    printf '%s' "$OVERALL_STATUS"
}
equal "just below warning is OK" OK "$(threshold_level 799)"
equal "exactly at warning" WARNING "$(threshold_level 800)"
equal "exactly at critical" CRITICAL "$(threshold_level 950)"

# ---------- whole program ----------
healthy
run --config "$WORK/test.conf"
equal "healthy system exits 0" 0 "$CODE"
contains "text report shows status" "Status:    OK" "$OUTPUT"
contains "memory uses MemAvailable" "Memory    40.0%" "$OUTPUT"
contains "zombies are counted" "2 total, 1 zombie" "$OUTPUT"
contains "uptime is readable" "1d 1h 1m" "$OUTPUT"
equal "text report has no terminal escape codes" no \
    "$([[ $OUTPUT == *$'\033'* ]] && echo yes || echo no)"

run --config "$WORK/test.conf" --format json
equal "JSON is valid even with odd process names" $'say "hi"\\' \
    "$(json_get "$OUTPUT" 'd["processes"]["top_memory"][1]["name"]')"
equal "JSON disk percentage" 44.4 "$(json_get "$OUTPUT" 'd["disks"][0]["used_percent"]')"
equal "JSON alerts are empty when healthy" "[]" "$(json_get "$OUTPUT" 'd["alerts"]')"

echo '/dev/b ext4 1000 850 150 85% /my data' >>"$FAKE/df.out"
run --config "$WORK/test.conf"
equal "disk warning exits 1" 1 "$CODE"
contains "mount points may contain spaces" "[WARNING] Disk /my data is at 85.0% (limit 80%)" "$OUTPUT"

sed -i 's/600000/40000/' "$HM_PROC_ROOT/meminfo"
run --config "$WORK/test.conf" --format json
equal "critical memory exits 2" 2 "$CODE"
equal "critical is the overall status" CRITICAL "$(json_get "$OUTPUT" 'd["status"]')"
equal "all alerts are reported" "['memory', 'disk']" \
    "$(json_get "$OUTPUT" '[a["metric"] for a in d["alerts"]]')"

healthy
: >"$FAKE/df.out"
run --config "$WORK/test.conf"
equal "missing disk data is not reported as healthy" 1 "$CODE"

healthy
echo 'SERVICES="good dead missing broken"' >>"$WORK/test.conf"
echo 'bad.service loaded failed failed Bad' >"$FAKE/failed.out"
run --config "$WORK/test.conf"
equal "stopped service is critical" 2 "$CODE"
contains "stopped service is named" "[CRITICAL] Service dead is inactive" "$OUTPUT"
contains "unknown service is a warning" "[WARNING] Service missing is not-found" "$OUTPUT"
contains "unreadable service is a warning" "[WARNING] Service broken is unknown" "$OUTPUT"
contains "failed units are reported" "[WARNING] Systemd unit bad.service has failed" "$OUTPUT"

# ---------- saving ----------
healthy
mkdir -p "$WORK/reports"
touch -d '30 days ago' "$WORK/reports/health-old.json" "$WORK/reports/notes.txt"
run --config "$WORK/test.conf" --save --quiet
equal "save succeeds" 0 "$CODE"
equal "quiet prints nothing" "" "$OUTPUT"
equal "latest.json is valid" OK "$(json_get "$(<"$WORK/reports/latest.json")" 'd["status"]')"
contains "latest.txt is saved" "LINUX HEALTH REPORT" "$(<"$WORK/reports/latest.txt")"
equal "old reports are deleted" no "$([[ -e $WORK/reports/health-old.json ]] && echo yes || echo no)"
equal "other old files are kept" yes "$([[ -e $WORK/reports/notes.txt ]] && echo yes || echo no)"
equal "reports are private" 600 "$(stat -Lc %a "$WORK/reports/latest.json")"
exec 8>"$WORK/reports/.lock"; flock -n 8
run --config "$WORK/test.conf" --save
equal "overlapping run is refused" 3 "$CODE"
exec 8>&-

# ---------- configuration ----------
bad_config() { # DESCRIPTION LINE MESSAGE
    printf '%s\n' "$2" >"$WORK/bad.conf"
    run --config "$WORK/bad.conf"
    equal "$1 exits 3" 3 "$CODE"
    contains "$1 is explained" "$3" "$OUTPUT"
}
bad_config "non-numeric threshold" 'CPU_WARN=high' "CPU_WARN must be a whole number"
bad_config "warning above critical" 'DISK_WARN=95' "DISK_WARN must be lower than DISK_CRIT"
bad_config "unknown setting" 'CPU_WRAN=70' "unknown setting: CPU_WRAN"
# shellcheck disable=SC2016
bad_config "command in config" 'CPU_WARN=$(touch "$FAKE/hacked")' "CPU_WARN must be"
equal "config file cannot run commands" no "$([[ -e $FAKE/hacked ]] && echo yes || echo no)"
run --config "$WORK/none.conf"; equal "missing config exits 3" 3 "$CODE"
run --nonsense; equal "unknown option exits 3" 3 "$CODE"
run --format; equal "option without value exits 3" 3 "$CODE"
printf 'CPU_WARN = 70  # comment\nSERVICES="a b" # comment\n' >"$WORK/ok.conf"
equal "spaces and comments are accepted" "70|a b" \
    "$(config_defaults; config_load "$WORK/ok.conf"; echo "$CFG_CPU_WARN|$CFG_SERVICES")"

# ---------- schedule ----------
run schedule status; equal "empty crontab is not scheduled" "Not scheduled" "$OUTPUT"
echo '0 1 * * * /my/backup' >"$FAKE/cron.out"
cp "$WORK/test.conf" "$WORK/it's 100%.conf"
run schedule install --every 10 --config "$WORK/it's 100%.conf"
equal "install succeeds" 0 "$CODE"
run schedule install --every 5 --config "$WORK/it's 100%.conf"
equal "installing twice keeps one line" 1 "$(grep -c '# linux-health-monitor$' "$FAKE/cron.out")"
contains "other cron jobs are kept" "/my/backup" "$(<"$FAKE/cron.out")"
rm -rf "$WORK/reports"
command_line=$(sed -n 's/^\*\/5 \* \* \* \* //p' "$FAKE/cron.out")
sh -c "${command_line//\\%/%}"
equal "the scheduled command really works" yes "$([[ -e $WORK/reports/latest.json ]] && echo yes || echo no)"
run schedule install --every 7; equal "uneven interval is refused" 3 "$CODE"
touch "$FAKE/cron.denied"; before=$(<"$FAKE/cron.out")
run schedule install; equal "unreadable crontab stops install" 3 "$CODE"
equal "unreadable crontab is not overwritten" "$before" "$(<"$FAKE/cron.out")"
rm "$FAKE/cron.denied"
run schedule remove
equal "remove leaves only other jobs" '0 1 * * * /my/backup' "$(<"$FAKE/cron.out")"

finish
