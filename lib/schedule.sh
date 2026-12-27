# shellcheck shell=bash
# Runs the monitor regularly, with either cron or a systemd user timer.
# Only one of them is active at a time, so checks never run twice.

readonly CRON_MARKER='# linux-health-monitor'
readonly UNIT_NAME=linux-health-monitor

unit_dir() { printf '%s/systemd/user' "${XDG_CONFIG_HOME:-$HOME/.config}"; }

# ---------- cron: one marked line in the user's crontab; other lines are kept ----------

read_crontab() {
    local output
    command -v crontab >/dev/null || return 0
    if output=$(crontab -l 2>&1); then
        [[ -z $output ]] || printf '%s\n' "$output"
    elif [[ $output != *"no crontab for"* ]]; then
        # Stop here: treating a read error as "empty" would erase the user's jobs.
        hm_warn "cannot read crontab: $output"
        return 1
    fi
}

without_our_line() {
    local line
    while IFS= read -r line; do
        [[ $line == *"$CRON_MARKER" ]] || printf '%s\n' "$line"
    done
}

# Quote for sh, then escape %, which cron treats as a newline.
cron_quote() {
    local quoted="'${1//\'/\'\\\'\'}'"
    printf '%s' "${quoted//%/\\%}"
}

cron_install() { # MINUTES PROGRAM CONFIG CURRENT_CRONTAB
    local when="*/$1 * * * *"
    case $1 in
        1) when='* * * * *' ;;
        60) when='0 * * * *' ;;
    esac
    {
        [[ -z $4 ]] || without_our_line <<<"$4"
        printf '%s %s check --save --quiet --config %s %s\n' \
            "$when" "$(cron_quote "$2")" "$(cron_quote "$3")" "$CRON_MARKER"
    } | crontab - || hm_die "cannot update crontab"
}

cron_remove() { # CURRENT_CRONTAB
    [[ $1 == *"$CRON_MARKER"* ]] || return 0
    without_our_line <<<"$1" | crontab - || hm_die "cannot update crontab"
}

# ---------- systemd user timer ----------

systemd_quote() {
    local text=${1//\\/\\\\}
    text=${text//\"/\\\"}
    printf '"%s"' "${text//%/%%}"
}

timer_write() { # MINUTES PROGRAM CONFIG
    local dir calendar="*:0/$1"
    (($1 < 60)) || calendar=hourly
    # systemd would replace $NAME in the command with a variable.
    [[ $2$3 != *'$'* ]] || hm_die "the systemd timer does not support \$ in paths"
    dir=$(unit_dir)
    mkdir -p -- "$dir" || hm_die "cannot create $dir"
    cat >"$dir/$UNIT_NAME.service" <<UNIT || hm_die "cannot write to $dir"
[Unit]
Description=Linux Health Monitor check

[Service]
Type=oneshot
ExecStart=$(systemd_quote "$2") check --save --quiet --config $(systemd_quote "$3")
# 1 and 2 mean WARNING and CRITICAL, not that the check itself failed.
SuccessExitStatus=1 2
UNIT
    cat >"$dir/$UNIT_NAME.timer" <<UNIT || hm_die "cannot write to $dir"
[Unit]
Description=Run Linux Health Monitor regularly

[Timer]
OnCalendar=$calendar
AccuracySec=5s

[Install]
WantedBy=timers.target
UNIT
}

timer_install() {
    timer_write "$@"
    if ! systemctl --user daemon-reload || ! systemctl --user enable --now "$UNIT_NAME.timer"; then
        rm -f -- "$(unit_dir)/$UNIT_NAME.service" "$(unit_dir)/$UNIT_NAME.timer"
        hm_die "cannot start the systemd user timer; the old schedule was not changed"
    fi
}

timer_exists() { [[ -f $(unit_dir)/$UNIT_NAME.timer ]]; }

timer_remove() {
    timer_exists || return 0
    systemctl --user disable --now "$UNIT_NAME.timer" || hm_die "cannot stop the systemd timer"
    rm -f -- "$(unit_dir)/$UNIT_NAME.service" "$(unit_dir)/$UNIT_NAME.timer"
    systemctl --user daemon-reload
}

# ---------- commands ----------

# schedule_install MINUTES PROGRAM CONFIG cron|systemd
schedule_install() {
    local current
    [[ $1 =~ ^(1|2|3|4|5|6|10|12|15|20|30|60)$ ]] ||
        hm_die "--every must be 1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30 or 60 minutes"
    current=$(read_crontab) || exit "$HM_EXIT_ERROR"
    # The new schedule is set up before the old one is removed.
    if [[ $4 == systemd ]]; then
        timer_install "$1" "$2" "$3"
        cron_remove "$current"
    else
        cron_install "$1" "$2" "$3" "$current"
        timer_remove
    fi
    printf 'Scheduled with %s: every %d minute(s)\n' "$4" "$1"
}

schedule_remove() {
    local current
    current=$(read_crontab) || exit "$HM_EXIT_ERROR"
    if [[ $current != *"$CRON_MARKER"* ]] && ! timer_exists; then
        printf 'Not scheduled\n'
        return 0
    fi
    cron_remove "$current"
    timer_remove
    printf 'Schedule removed\n'
}

schedule_status() {
    local current line found=no
    current=$(read_crontab) || exit "$HM_EXIT_ERROR"
    while IFS= read -r line; do
        if [[ $line == *"$CRON_MARKER" ]]; then
            printf 'Scheduled with cron: %s\n' "$line"
            found=yes
        fi
    done <<<"$current"
    if timer_exists; then
        printf 'Scheduled with systemd: %s, timer is %s\n' \
            "$(grep '^OnCalendar=' "$(unit_dir)/$UNIT_NAME.timer")" \
            "$(systemctl --user is-active "$UNIT_NAME.timer" 2>/dev/null || true)"
        found=yes
    fi
    [[ $found == yes ]] || printf 'Not scheduled\n'
}
