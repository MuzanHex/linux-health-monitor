# shellcheck shell=bash
# shellcheck disable=SC2034  # Results are used by alerts.sh and report.sh.
# SQLite history, and what is learned from it: baselines and disk forecasts.

readonly SEP=$'\x1f' # Cannot appear in stored text, because sanitize removes it.
readonly BASELINE_DAYS=14 BASELINE_MIN_DAYS=3 BASELINE_MIN_SAMPLES=9
readonly FORECAST_DAYS=7 FORECAST_MIN_HOURS=24 FORECAST_MIN_POINTS=12

history_db() { printf '%s/history.db' "$CFG_REPORT_DIR"; }

# Runs SQL from stdin. Extra arguments go to sqlite3.
# -init /dev/null ignores the user's ~/.sqliterc, which could change the output.
db_run() {
    sqlite3 -batch -bail -init /dev/null -cmd '.timeout 5000' \
        -noheader -separator "$SEP" "$@" "$(history_db)"
}

sql_text() { printf "'%s'" "${1//\'/\'\'}"; }

history_failed() {
    HISTORY_OK=no
    add_alert WARNING history "History is not working: $1" history
}

history_check() {
    HISTORY_OK=no
    [[ $CFG_HISTORY == yes ]] || return 0
    if command -v sqlite3 >/dev/null; then
        HISTORY_OK=yes
    else
        history_failed "sqlite3 is not installed"
    fi
}

history_create() {
    db_run <<'SQL'
CREATE TABLE IF NOT EXISTS samples (
    ts INTEGER PRIMARY KEY, minute INTEGER NOT NULL,
    cpu INTEGER NOT NULL, memory INTEGER NOT NULL, swap INTEGER NOT NULL,
    load1 REAL NOT NULL, processes INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS disk_samples (
    ts INTEGER NOT NULL, mount TEXT NOT NULL,
    used_kb INTEGER NOT NULL, available_kb INTEGER NOT NULL,
    PRIMARY KEY (mount, ts)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS alert_state (
    key TEXT PRIMARY KEY, level TEXT NOT NULL, bad INTEGER NOT NULL,
    good INTEGER NOT NULL, firing INTEGER NOT NULL, since INTEGER NOT NULL,
    notified INTEGER NOT NULL, message TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS events (
    id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, type TEXT NOT NULL,
    key TEXT NOT NULL, level TEXT NOT NULL, message TEXT NOT NULL);
SQL
}

# What is usual at this time of day: the 95th percentile of earlier days, one
# hour either side of now. A nightly backup therefore counts as normal at night.
# The last 12 hours are left out, so a problem cannot become its own baseline.
load_baseline() {
    local row
    row=$(db_run -readonly <<SQL
WITH base AS (
    SELECT cpu, memory, CAST(($NOW - ts) / 86400.0 + 0.5 AS INTEGER) AS day
    FROM samples
    WHERE ts BETWEEN $NOW - $BASELINE_DAYS * 86400 - 3600 AND $NOW - 43200
      AND min(abs(minute - $MINUTE_OF_DAY), 1440 - abs(minute - $MINUTE_OF_DAY)) <= 60),
size AS (
    SELECT count(*) AS n, count(DISTINCT day) AS days,
        max((count(*) * 95 + 99) / 100 - 1, 0) AS p95
    FROM base)
SELECT n, days,
    (SELECT cpu FROM base ORDER BY cpu LIMIT 1 OFFSET (SELECT p95 FROM size)),
    (SELECT memory FROM base ORDER BY memory LIMIT 1 OFFSET (SELECT p95 FROM size))
FROM size;
SQL
    ) || return 1
    local samples cpu memory
    IFS=$SEP read -r samples BASELINE_LEARNED_DAYS cpu memory <<<"$row"
    if ((samples >= BASELINE_MIN_SAMPLES && BASELINE_LEARNED_DAYS >= BASELINE_MIN_DAYS)); then
        BASELINE_CPU=$cpu
        BASELINE_MEM=$memory
    fi
}

# Growth in KB per day. The period is split in two halves; each half gives the
# median slope between all pairs of its hourly averages (Theil-Sen), and the
# slower half is used. So one big download, which can only affect one half, is
# not mistaken for steady growth.
load_forecast() {
    local i growth days
    for i in "${!DISK_MOUNT[@]}"; do
        growth=$(db_run -readonly <<SQL
WITH hourly AS (
    SELECT ts / 3600 AS h, avg(used_kb) AS used FROM disk_samples
    WHERE mount = $(sql_text "${DISK_MOUNT[i]}")
      AND ts BETWEEN $NOW - $FORECAST_DAYS * 86400 AND $NOW
    GROUP BY h),
size AS (SELECT count(*) AS n, min(h) AS first, max(h) AS last FROM hourly),
halves AS (SELECT h, used, h * 2 > first + last AS half FROM hourly, size),
slopes AS (
    SELECT a.half AS half, (b.used - a.used) / (b.h - a.h) AS slope
    FROM halves a JOIN halves b ON b.half = a.half AND b.h > a.h),
ranked AS (
    SELECT slope, row_number() OVER (PARTITION BY half ORDER BY slope) AS position,
        count(*) OVER (PARTITION BY half) AS total
    FROM slopes)
SELECT CAST(min(slope) * 24 AS INTEGER) FROM ranked, size
WHERE position = total / 2 + 1
  AND n >= $FORECAST_MIN_POINTS AND last - first >= $FORECAST_MIN_HOURS
HAVING count(*) = 2;
SQL
        ) || return 1
        [[ -n $growth ]] || continue
        DISK_FORECAST[i]=stable
        if ((growth > 0)); then
            days=$((DISK_AVAIL_KB[i] / growth))
            # Beyond a year the estimate means nothing useful.
            ((days > 365)) || DISK_FORECAST[i]=$days
        fi
    done
}

analyze_history() {
    local i
    # DISK_FORECAST is "" (still learning), "stable", or days until full.
    BASELINE_CPU="" BASELINE_MEM="" BASELINE_LEARNED_DAYS=0 DISK_FORECAST=()
    for i in "${!DISK_MOUNT[@]}"; do DISK_FORECAST+=(""); done
    [[ $HISTORY_OK == yes && -f $(history_db) ]] || return 0
    if ! load_baseline || ! load_forecast; then
        history_failed "cannot read $(history_db)"
    fi
}

# Prints SQL that stores this run's measurements and deletes old ones.
sample_sql() {
    local i
    printf 'INSERT OR REPLACE INTO samples VALUES (%d,%d,%d,%d,%d,%s,%d);\n' "$NOW" \
        "$MINUTE_OF_DAY" "$CPU_TENTHS" "$MEM_TENTHS" "$SWAP_TENTHS" "$LOAD_1" "$PROC_TOTAL"
    for i in "${!DISK_MOUNT[@]}"; do
        printf 'INSERT OR REPLACE INTO disk_samples VALUES (%d,%s,%d,%d);\n' "$NOW" \
            "$(sql_text "${DISK_MOUNT[i]}")" "${DISK_USED_KB[i]}" "${DISK_AVAIL_KB[i]}"
    done
    for i in samples disk_samples events; do
        printf 'DELETE FROM %s WHERE ts < %d;\n' "$i" "$((NOW - CFG_HISTORY_DAYS * 86400))"
    done
}

show_history() {
    local row day checks cpu_avg cpu_max mem_avg mem_max time type level message
    command -v sqlite3 >/dev/null || hm_die "sqlite3 is not installed"
    [[ -f $(history_db) ]] || hm_die "no history yet: run with --save first"

    row=$(db_run -readonly <<'SQL'
SELECT date(ts, 'unixepoch', 'localtime') AS day, count(*),
    CAST(avg(cpu) AS INTEGER), max(cpu), CAST(avg(memory) AS INTEGER), max(memory)
FROM samples GROUP BY day ORDER BY day DESC LIMIT 7;
SQL
    ) || hm_die "cannot read $(history_db)"
    printf 'LAST 7 DAYS WITH DATA\n'
    printf '  %-10s  %6s  %7s  %7s  %7s  %7s\n' Day Checks "CPU avg" "CPU max" "Mem avg" "Mem max"
    while IFS=$SEP read -r day checks cpu_avg cpu_max mem_avg mem_max; do
        [[ -n $day ]] || continue
        printf '  %-10s  %6d  %6s%%  %6s%%  %6s%%  %6s%%\n' "$day" "$checks" \
            "$(fmt_tenths "$cpu_avg")" "$(fmt_tenths "$cpu_max")" \
            "$(fmt_tenths "$mem_avg")" "$(fmt_tenths "$mem_max")"
    done <<<"$row"

    row=$(db_run -readonly <<'SQL'
SELECT datetime(ts, 'unixepoch', 'localtime'), type, level, message
FROM events ORDER BY id DESC LIMIT 10;
SQL
    ) || hm_die "cannot read $(history_db)"
    printf '\nLATEST ALERT EVENTS\n'
    [[ -n $row ]] || { printf '  None\n'; return 0; }
    while IFS=$SEP read -r time type level message; do
        printf '  %s  %-9s [%s] %s\n' "$time" "$type" "$level" "$message"
    done <<<"$row"
}
