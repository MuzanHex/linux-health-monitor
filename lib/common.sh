# shellcheck shell=bash
# Shared helpers: messages, formatting and escaping.

readonly HM_EXIT_ERROR=3

hm_warn() { printf 'health-monitor: %s\n' "$*" >&2; }

hm_die() {
    hm_warn "$*"
    exit "$HM_EXIT_ERROR"
}

# Percentages are kept as integer tenths (423 = 42.3%) because Bash has no floats.
fmt_tenths() { printf '%d.%d' "$(($1 / 10))" "$(($1 % 10))"; }

# percent_tenths PART WHOLE
percent_tenths() {
    if (($2 <= 0)); then
        printf '0'
    else
        printf '%d' "$((($1 * 1000 + $2 / 2) / $2))"
    fi
}

human_kb() {
    local kb=$1
    if ((kb >= 1048576)); then
        printf '%s GiB' "$(fmt_tenths "$((kb * 10 / 1048576))")"
    elif ((kb >= 1024)); then
        printf '%s MiB' "$(fmt_tenths "$((kb * 10 / 1024))")"
    else
        printf '%d KiB' "$kb"
    fi
}

fmt_uptime() {
    printf '%dd %dh %dm' "$(($1 / 86400))" "$(($1 % 86400 / 3600))" "$(($1 % 3600 / 60))"
}

fmt_days() {
    case $1 in
        0) printf 'less than a day' ;;
        1) printf 'about 1 day' ;;
        *) printf 'about %d days' "$1" ;;
    esac
}

# Process and mount names are untrusted: drop control characters so they cannot
# send escape sequences to the administrator's terminal.
sanitize() { printf '%s' "${1//[[:cntrl:]]/?}"; }

json_string() {
    local s
    s=$(sanitize "$1")
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    printf '"%s"' "$s"
}
