# shellcheck shell=bash
# shellcheck disable=SC2034  # CFG_* values are used by the other library files.
# Configuration. The file is parsed, never sourced, so it cannot run commands.

config_defaults() {
    CFG_CPU_WARN=80
    CFG_CPU_CRIT=95
    CFG_MEM_WARN=80
    CFG_MEM_CRIT=95
    CFG_DISK_WARN=80
    CFG_DISK_CRIT=90
    CFG_CPU_SAMPLE_SECONDS=1
    CFG_SERVICES="cron"
    CFG_CHECK_FAILED_UNITS=yes
    CFG_TOP_PROCESSES=5
    CFG_REPORT_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/linux-health-monitor"
    CFG_RETENTION_DAYS=7
    CFG_HISTORY=yes
    CFG_HISTORY_DAYS=30
    CFG_ALERT_AFTER=3
    CFG_RECOVER_AFTER=2
    CFG_REMIND_HOURS=24
    CFG_ANOMALY_DETECTION=yes
    CFG_ANOMALY_MARGIN=20
    CFG_DISK_FULL_DAYS=7
    CFG_LOG_LINES=5
    CFG_NOTIFY=""
    CFG_EMAIL_TO=""
}

# parse_settings FILE PREFIX ALLOWED_KEY...: sets PREFIX_KEY for each line.
parse_settings() {
    local file=$1 prefix=$2 line key value number=0
    shift 2
    [[ -f $file && -r $file ]] || hm_die "cannot read config file: $file"

    while IFS= read -r line || [[ -n $line ]]; do
        number=$((number + 1))
        line=${line%$'\r'}
        line=${line#"${line%%[![:space:]]*}"}
        [[ -z $line || $line == '#'* ]] && continue

        [[ $line =~ ^([A-Z_]+)[[:space:]]*=[[:space:]]*(.*)$ ]] ||
            hm_die "$file:$number: expected KEY=value"
        key=${BASH_REMATCH[1]}
        value=${BASH_REMATCH[2]}

        if [[ $value =~ ^\"([^\"]*)\"[[:space:]]*(#.*)?$ ]]; then
            value=${BASH_REMATCH[1]}
        else
            value=${value%%#*}
            value=${value%"${value##*[![:space:]]}"}
        fi

        [[ " $* " == *" $key "* ]] || hm_die "$file:$number: unknown setting: $key"
        printf -v "$prefix$key" '%s' "$value"
    done <"$file"
}

config_load() {
    parse_settings "$1" CFG_ \
        CPU_WARN CPU_CRIT MEM_WARN MEM_CRIT DISK_WARN DISK_CRIT CPU_SAMPLE_SECONDS \
        SERVICES CHECK_FAILED_UNITS TOP_PROCESSES REPORT_DIR RETENTION_DAYS \
        HISTORY HISTORY_DAYS ALERT_AFTER RECOVER_AFTER REMIND_HOURS \
        ANOMALY_DETECTION ANOMALY_MARGIN DISK_FULL_DAYS LOG_LINES NOTIFY EMAIL_TO
}

# require_int NAME MIN MAX
require_int() {
    local var="CFG_$1"
    local value=${!var}
    if ! [[ $value =~ ^(0|[1-9][0-9]{0,4})$ ]] || ((value < $2 || value > $3)); then
        hm_die "$1 must be a whole number from $2 to $3 (got '$value')"
    fi
}

require_yes_no() {
    local var="CFG_$1"
    [[ ${!var} == yes || ${!var} == no ]] || hm_die "$1 must be yes or no"
}

config_validate() {
    local metric warn crit service channel
    local -a services channels
    for metric in CPU MEM DISK; do
        require_int "${metric}_WARN" 1 100
        require_int "${metric}_CRIT" 1 100
        warn="CFG_${metric}_WARN"
        crit="CFG_${metric}_CRIT"
        ((${!warn} < ${!crit})) || hm_die "${metric}_WARN must be lower than ${metric}_CRIT"
    done
    require_int CPU_SAMPLE_SECONDS 1 60
    require_int TOP_PROCESSES 1 50
    require_int RETENTION_DAYS 0 3650

    require_int HISTORY_DAYS 14 3650
    require_int ALERT_AFTER 1 100
    require_int RECOVER_AFTER 1 100
    require_int REMIND_HOURS 0 8760
    require_int ANOMALY_MARGIN 1 100
    require_int DISK_FULL_DAYS 0 365
    require_int LOG_LINES 0 100
    require_yes_no CHECK_FAILED_UNITS
    require_yes_no HISTORY
    require_yes_no ANOMALY_DETECTION

    read -ra services <<<"$CFG_SERVICES"
    for service in "${services[@]}"; do
        [[ $service =~ ^[A-Za-z0-9_][A-Za-z0-9@._:-]*$ ]] ||
            hm_die "SERVICES contains an invalid name: '$service'"
    done

    read -ra channels <<<"$CFG_NOTIFY"
    for channel in "${channels[@]}"; do
        [[ $channel == telegram || $channel == email ]] ||
            hm_die "NOTIFY may contain telegram and email (got '$channel')"
        [[ $channel != email || $CFG_EMAIL_TO =~ ^[A-Za-z0-9][A-Za-z0-9._%+-]*@[A-Za-z0-9.-]+$ ]] ||
            hm_die "EMAIL_TO must be an email address when NOTIFY contains email"
    done

    # The tilde is literal text from the config file, so expand it here.
    # shellcheck disable=SC2088
    [[ $CFG_REPORT_DIR == '~/'* ]] && CFG_REPORT_DIR="$HOME/${CFG_REPORT_DIR#'~/'}"
    [[ $CFG_REPORT_DIR == /?* ]] || hm_die "REPORT_DIR must be an absolute path"
}
