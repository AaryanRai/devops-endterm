#!/usr/bin/env bash
# =============================================================================
# health_check.sh - resource and application health monitor for devops-webapp
#
# Checks disk usage, memory usage, CPU utilisation (sampled from /proc/stat
# over an interval, not load average) and the /health endpoint, both through
# Nginx and directly on the Gunicorn upstream. Every result is logged with a
# timestamp and an OK / WARNING / CRITICAL / UNKNOWN status.
#
# Usage: health_check.sh [-c CONFIG] [-l LOGFILE] [-q] [-h]
#   -c CONFIG   KEY=VALUE file (default /etc/devops-webapp/monitor.env if readable)
#   -l LOGFILE  log file (default /var/log/devops-webapp/health_check.log)
#   -q          quiet: write to the log file only
#   -h          help
#
# Precedence: built-in defaults < config file < environment variables < -l.
# Example: DISK_WARN=50 ./health_check.sh     (temporarily lower a threshold)
#
# Exit codes: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN (bad config / check error)
# =============================================================================
set -uo pipefail   # no -e: one failing check must not stop the others

readonly CONFIG_KEYS=(DISK_WARN DISK_CRIT MEM_WARN MEM_CRIT CPU_WARN CPU_CRIT
    DISK_PATHS CPU_SAMPLE_SECONDS HEALTH_URL UPSTREAM_URL CURL_TIMEOUT LOG_FILE)

# ---- defaults ---------------------------------------------------------------
DEF_DISK_WARN=80; DEF_DISK_CRIT=90
DEF_MEM_WARN=80;  DEF_MEM_CRIT=90
DEF_CPU_WARN=80;  DEF_CPU_CRIT=90
DEF_DISK_PATHS="/"
DEF_CPU_SAMPLE_SECONDS=2
DEF_HEALTH_URL="http://127.0.0.1/health"
DEF_UPSTREAM_URL="http://127.0.0.1:8000/health"
DEF_CURL_TIMEOUT=5
DEF_LOG_FILE="/var/log/devops-webapp/health_check.log"

CONFIG_FILE=""
CLI_LOG_FILE=""
QUIET=0
WORST=0            # severity rank: 0 OK, 1 WARNING, 2 UNKNOWN, 3 CRITICAL
declare -A RESULT  # per-check status, used for the diagnosis summary

usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; }

while getopts ":c:l:qh" opt; do
    case "$opt" in
        c) CONFIG_FILE=$OPTARG ;;
        l) CLI_LOG_FILE=$OPTARG ;;
        q) QUIET=1 ;;
        h) usage; exit 0 ;;
        :) echo "Option -$OPTARG requires an argument" >&2; exit 3 ;;
        *) echo "Unknown option -$OPTARG" >&2; usage >&2; exit 3 ;;
    esac
done

# ---- configuration ----------------------------------------------------------
# Remember which settings the caller passed in the environment, so they win.
declare -A FROM_ENV
for key in "${CONFIG_KEYS[@]}"; do
    [[ -n "${!key+x}" ]] && FROM_ENV[$key]=${!key}
done

# Parse KEY=VALUE lines without executing the file (no 'source').
load_config() {
    local file=$1 line key value
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        if [[ "$line" =~ ^[[:space:]]*([A-Z_]+)=(.*)$ ]]; then
            key=${BASH_REMATCH[1]}; value=${BASH_REMATCH[2]}
            value=${value%%[[:space:]]#*}            # strip trailing comment
            value=${value%"${value##*[![:space:]]}"}  # strip trailing spaces
            value=${value#\"}; value=${value%\"}; value=${value#\'}; value=${value%\'}
            if [[ " ${CONFIG_KEYS[*]} " == *" $key "* ]]; then
                printf -v "$key" '%s' "$value"
            else
                echo "WARNING: ignoring unknown key '$key' in $file" >&2
            fi
        fi
    done < "$file"
}

for key in "${CONFIG_KEYS[@]}"; do
    def="DEF_$key"; printf -v "$key" '%s' "${!def}"
done
if [[ -z "$CONFIG_FILE" && -r /etc/devops-webapp/monitor.env ]]; then
    CONFIG_FILE=/etc/devops-webapp/monitor.env
fi
if [[ -n "$CONFIG_FILE" ]]; then
    [[ -r "$CONFIG_FILE" ]] || { echo "UNKNOWN: cannot read config $CONFIG_FILE" >&2; exit 3; }
    load_config "$CONFIG_FILE"
fi
for key in "${!FROM_ENV[@]}"; do printf -v "$key" '%s' "${FROM_ENV[$key]}"; done
[[ -n "$CLI_LOG_FILE" ]] && LOG_FILE=$CLI_LOG_FILE

validate_config() {
    local pair w c ok=1
    for pair in DISK MEM CPU; do
        w="${pair}_WARN"; c="${pair}_CRIT"
        if ! [[ "${!w}" =~ ^[0-9]+$ && "${!c}" =~ ^[0-9]+$ ]] || (( ${!w} > 100 || ${!c} > 100 )); then
            echo "UNKNOWN: ${w}/${c} must be integers 0-100 (got '${!w}'/'${!c}')" >&2; ok=0
        elif (( ${!w} > ${!c} )); then
            echo "UNKNOWN: ${w} (${!w}) must not exceed ${c} (${!c})" >&2; ok=0
        fi
    done
    [[ "$CPU_SAMPLE_SECONDS" =~ ^[1-9][0-9]*$ ]] || { echo "UNKNOWN: CPU_SAMPLE_SECONDS must be a positive integer" >&2; ok=0; }
    [[ "$CURL_TIMEOUT" =~ ^[1-9][0-9]*$ ]] || { echo "UNKNOWN: CURL_TIMEOUT must be a positive integer" >&2; ok=0; }
    (( ok )) || exit 3
}
validate_config

# ---- logging ----------------------------------------------------------------
prepare_log() {
    local dir
    dir=$(dirname "$LOG_FILE")
    if { [[ -e "$LOG_FILE" && -w "$LOG_FILE" ]] || [[ ! -e "$LOG_FILE" && -d "$dir" && -w "$dir" ]]; }; then
        return
    fi
    if [[ ! -e "$dir" ]] && mkdir -p "$dir" 2>/dev/null; then return; fi
    # Fall back to a per-user log instead of failing (e.g. manual run as a normal user)
    local fallback="${XDG_STATE_HOME:-$HOME/.local/state}/devops-webapp/health_check.log"
    echo "NOTE: $LOG_FILE is not writable by $(id -un); logging to $fallback" >&2
    mkdir -p "$(dirname "$fallback")" && LOG_FILE=$fallback
}
prepare_log

log() {  # log STATUS CHECK MESSAGE
    local line
    line=$(printf '%s [%-8s] %-14s %s' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$1" "$2" "$3")
    (( QUIET )) || echo "$line"
    echo "$line" >> "$LOG_FILE" 2>/dev/null || echo "ERROR: cannot write $LOG_FILE" >&2
}

record() {  # record STATUS CHECK MESSAGE
    local status=$1 rank=0
    case "$status" in WARNING) rank=1 ;; UNKNOWN) rank=2 ;; CRITICAL) rank=3 ;; esac
    (( rank > WORST )) && WORST=$rank
    RESULT[$2]=$status
    log "$@"
}

# classify VALUE WARN CRIT -> OK | WARNING | CRITICAL (VALUE may be decimal)
classify() {
    awk -v v="$1" -v w="$2" -v c="$3" \
        'BEGIN { if (v >= c) print "CRITICAL"; else if (v >= w) print "WARNING"; else print "OK" }'
}

# ---- checks -----------------------------------------------------------------
check_disk() {
    local path pct
    for path in $DISK_PATHS; do
        if ! pct=$(df -P -- "$path" 2>/dev/null | awk 'NR==2 { sub("%", "", $5); print $5 }') || [[ -z "$pct" ]]; then
            record UNKNOWN "disk:$path" "cannot read usage with df"
            continue
        fi
        record "$(classify "$pct" "$DISK_WARN" "$DISK_CRIT")" "disk:$path" \
            "usage ${pct}% (warn ${DISK_WARN}%, crit ${DISK_CRIT}%)"
    done
}

check_memory() {
    local total avail pct
    read -r total avail < <(free -b | awk '/^Mem:/ { print $2, $7 }')
    if [[ -z "${total:-}" || "$total" -eq 0 ]]; then
        record UNKNOWN memory "cannot read memory usage with free"; return
    fi
    # used = total - available (available includes reclaimable page cache)
    pct=$(awk -v t="$total" -v a="$avail" 'BEGIN { printf "%.1f", (t - a) * 100 / t }')
    record "$(classify "$pct" "$MEM_WARN" "$MEM_CRIT")" memory \
        "usage ${pct}% ($(( (total - avail) / 1048576 )) MiB of $(( total / 1048576 )) MiB, warn ${MEM_WARN}%, crit ${MEM_CRIT}%)"
}

read_cpu() {  # prints "<total jiffies> <idle jiffies>"
    local _cpu user nice system idle iowait irq softirq steal _rest
    read -r _cpu user nice system idle iowait irq softirq steal _rest < /proc/stat || return 1
    echo "$(( user + nice + system + idle + iowait + irq + softirq + steal )) $(( idle + iowait ))"
}

check_cpu() {
    local t1 i1 t2 i2 pct
    if ! read -r t1 i1 < <(read_cpu); then record UNKNOWN cpu "cannot read /proc/stat"; return; fi
    sleep "$CPU_SAMPLE_SECONDS"
    read -r t2 i2 < <(read_cpu)
    if (( t2 <= t1 )); then record UNKNOWN cpu "no CPU time elapsed between samples"; return; fi
    pct=$(awk -v dt=$(( t2 - t1 )) -v di=$(( i2 - i1 )) 'BEGIN { printf "%.1f", (dt - di) * 100 / dt }')
    record "$(classify "$pct" "$CPU_WARN" "$CPU_CRIT")" cpu \
        "utilisation ${pct}% over ${CPU_SAMPLE_SECONDS}s, $(nproc) CPU(s) (warn ${CPU_WARN}%, crit ${CPU_CRIT}%)"
}

check_http() {  # check_http NAME URL
    local name=$1 url=$2 out rc code time body err tmp errf
    tmp=$(mktemp) && errf=$(mktemp) || { record UNKNOWN "$name" "mktemp failed"; return; }
    out=$(curl -sS -o "$tmp" -w '%{http_code} %{time_total}' --max-time "$CURL_TIMEOUT" "$url" 2>"$errf")
    rc=$?
    body=$(head -c 300 "$tmp" | tr -d '\n')
    err=$(head -n1 "$errf"); rm -f "$tmp" "$errf"
    if (( rc != 0 )); then
        record CRITICAL "$name" "$url unreachable (curl exit $rc: ${err#curl: })"
        return
    fi
    read -r code time <<< "$out"
    if [[ "$code" != "200" ]]; then
        record CRITICAL "$name" "$url returned HTTP $code in ${time}s: ${body:0:120}"
    elif ! grep -Eq '"status" *: *"ok"' <<< "$body"; then
        record CRITICAL "$name" "$url HTTP 200 but body lacks \"status\":\"ok\": ${body:0:120}"
    else
        record OK "$name" "$url HTTP 200 in ${time}s"
    fi
}

diagnose() {
    local nginx=${RESULT[http:nginx]:-} up=${RESULT[http:upstream]:-}
    [[ -z "$up" ]] && return
    if [[ "$nginx" == CRITICAL && "$up" == CRITICAL ]]; then
        log INFO diagnosis "app/Gunicorn is down or unhealthy: systemctl status devops-webapp; journalctl -u devops-webapp -n 50"
    elif [[ "$nginx" == CRITICAL && "$up" == OK ]]; then
        log INFO diagnosis "upstream healthy but Nginx path failing: systemctl status nginx; sudo nginx -t; /var/log/nginx/devops-webapp.error.log"
    fi
}

# ---- main -------------------------------------------------------------------
main() {
    exec 9>"${TMPDIR:-/tmp}/devops-healthcheck.$(id -u).lock"
    if ! flock -n 9; then echo "UNKNOWN: another health_check.sh is running" >&2; exit 3; fi

    log INFO start "host=$(hostname) user=$(id -un) config=${CONFIG_FILE:-defaults}"
    check_disk
    check_memory
    check_cpu
    check_http http:nginx "$HEALTH_URL"
    [[ -n "$UPSTREAM_URL" ]] && check_http http:upstream "$UPSTREAM_URL"
    diagnose

    local overall exit_code
    case $WORST in
        0) overall=OK;       exit_code=0 ;;
        1) overall=WARNING;  exit_code=1 ;;
        2) overall=UNKNOWN;  exit_code=3 ;;
        *) overall=CRITICAL; exit_code=2 ;;
    esac
    log "$overall" summary "overall status $overall (exit $exit_code)"
    exit "$exit_code"
}

main
