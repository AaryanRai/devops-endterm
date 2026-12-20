#!/usr/bin/env bash
# =============================================================================
# troubleshoot_lab.sh - controlled, reversible failure exercises
#
#   sudo ./scripts/troubleshoot_lab.sh                  # exercises 1 and 2
#   sudo ./scripts/troubleshoot_lab.sh --with-firewall  # also exercise 3
#
# 1. Stop the app service -> observe Nginx 502, diagnose, restart, verify.
# 2. Put a syntax error in the Nginx site (after backing it up) -> nginx -t
#    and logs pinpoint it, the running Nginx keeps serving, restore, verify.
# 3. (optional) Insert a UFW deny for 80/tcp -> test from the Mac, then the
#    rule is deleted. SSH (22) is never touched.
#
# Every command and its real output is written to
# docs/evidence/troubleshooting-lab.txt. A trap restores the service, the Nginx
# config and the firewall rule even if the script is interrupted.
# =============================================================================
set -Euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${REPO_DIR}/docs/evidence/troubleshooting-lab.txt"
SITE=/etc/nginx/sites-available/devops-webapp
BACKUP_DIR=/var/backups/devops-webapp
WITH_FW=0
SITE_BACKUP=""
SITE_BROKEN=0
FW_RULE=0

[[ "${1:-}" == "--with-firewall" ]] && WITH_FW=1
(( EUID == 0 )) || { echo "run with sudo" >&2; exit 1; }
for u in devops-webapp nginx; do
    systemctl is-active --quiet "$u" || { echo "$u is not running; run setup.sh first" >&2; exit 1; }
done

mkdir -p "$(dirname "$OUT")"
exec > >(tee "$OUT") 2>&1

banner() { printf '\n%s\n## %s\n%s\n' "================================================================" "$*" "================================================================"; }
note()   { printf '\n# %s\n' "$*"; }
cmd()    { printf '\n$ %s\n' "$*"; bash -c "$*" 2>&1; printf '[exit %s]\n' "$?"; }

cleanup() {
    local rc=$?
    if (( SITE_BROKEN )) && [[ -n "$SITE_BACKUP" ]]; then
        echo "!! trap: restoring Nginx site from $SITE_BACKUP"
        cp -p "$SITE_BACKUP" "$SITE" && nginx -t && systemctl reload nginx
    fi
    if (( FW_RULE )); then
        echo "!! trap: removing temporary UFW deny rule"
        ufw delete deny 80/tcp || true
    fi
    if ! systemctl is-active --quiet devops-webapp; then
        echo "!! trap: starting devops-webapp"
        systemctl start devops-webapp
    fi
    [[ -n "${SUDO_USER:-}" ]] && chown "$SUDO_USER:" "$OUT" 2>/dev/null
    exit "$rc"
}
trap cleanup EXIT INT TERM

wait_http() {  # wait_http URL CODE
    local i
    for i in $(seq 1 20); do
        [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$1")" == "$2" ]] && return 0
        sleep 0.5
    done
    return 1
}

echo "Troubleshooting lab run: $(date '+%Y-%m-%d %H:%M:%S %Z') on $(hostname) by ${SUDO_USER:-root}"

# -----------------------------------------------------------------------------
banner "EXERCISE 1: application service stopped (upstream failure)"
note "Baseline: everything healthy"
cmd "systemctl is-active devops-webapp nginx"
cmd "curl -sS -i http://127.0.0.1/health"

note "BREAK: stop the Gunicorn service"
T1=$(date '+%Y-%m-%d %H:%M:%S')
cmd "systemctl stop devops-webapp"

note "SYMPTOM: Nginx is up, but returns 502 Bad Gateway"
cmd "curl -sS -i http://127.0.0.1/health"
note "DIAGNOSE layer by layer"
cmd "curl -sS http://127.0.0.1:8000/health"
cmd "ss -tlnp | grep -E ':(80|8000)\\b'"
cmd "systemctl status devops-webapp --no-pager -n 5"
cmd "tail -n 3 /var/log/nginx/devops-webapp.error.log"
cmd "journalctl -u devops-webapp --since '$T1' --no-pager"
cmd "runuser -u devopsapp -- /opt/devops-webapp/scripts/health_check.sh -c /etc/devops-webapp/monitor.env"

note "ROOT CAUSE: no process listening on 127.0.0.1:8000, so Nginx's connect() to the upstream is refused (errno 111)"
note "FIX: start the service and verify each layer"
cmd "systemctl start devops-webapp"
wait_http http://127.0.0.1:8000/health 200 || echo "!! upstream did not come back in 10 s"
cmd "systemctl is-active devops-webapp"
cmd "ss -tlnp | grep -E ':(80|8000)\\b'"
cmd "curl -sS -i http://127.0.0.1/health"
cmd "runuser -u devopsapp -- /opt/devops-webapp/scripts/health_check.sh -c /etc/devops-webapp/monitor.env"

note "BONUS: Restart=on-failure (process killed instead of stopped cleanly)"
cmd "systemctl show devops-webapp -p MainPID -p NRestarts"
cmd "systemctl kill --signal=SIGKILL devops-webapp"
sleep 5
wait_http http://127.0.0.1:8000/health 200 || echo "!! service did not auto-restart"
cmd "systemctl show devops-webapp -p MainPID -p NRestarts"
cmd "journalctl -u devops-webapp --since '-15s' --no-pager | grep -Ei 'killed|restart|Started|Booting' | tail -n 6"
cmd "curl -sS -o /dev/null -w 'HTTP %{http_code}\\n' http://127.0.0.1/health"

# -----------------------------------------------------------------------------
banner "EXERCISE 2: invalid Nginx configuration"
mkdir -p "$BACKUP_DIR"
SITE_BACKUP="${BACKUP_DIR}/nginx-site.$(date +%Y%m%d-%H%M%S).conf"
note "SAFETY: back up the known-good site config first"
cmd "cp -p $SITE $SITE_BACKUP && sha256sum $SITE $SITE_BACKUP"

note "BREAK: delete the semicolon after the first proxy_pass (a classic typo)"
T2=$(date '+%Y-%m-%d %H:%M:%S')
SITE_BROKEN=1
sed -i '0,/proxy_pass http:\/\/devops_webapp;/s//proxy_pass http:\/\/devops_webapp/' "$SITE"
cmd "diff -u $SITE_BACKUP $SITE"

note "DIAGNOSE: nginx -t names the file, line and directive"
cmd "nginx -t"
note "A reload is refused, so the running Nginx keeps the last good config"
cmd "systemctl reload nginx"
cmd "systemctl is-active nginx"
cmd "curl -sS -o /dev/null -w 'site still served: HTTP %{http_code}\\n' http://127.0.0.1/health"
cmd "journalctl -u nginx --since '$T2' --no-pager"
note "DANGER avoided: a full restart with this config would take the site down"
note "  (not executed: 'systemctl restart nginx' would fail ExecStartPre=nginx -t)"

note "FIX: restore the backup, validate, reload, verify"
cmd "cp -p $SITE_BACKUP $SITE && sha256sum $SITE $SITE_BACKUP"
cmd "nginx -t"
cmd "systemctl reload nginx"
SITE_BROKEN=0
cmd "curl -sS -i http://127.0.0.1/health"

# -----------------------------------------------------------------------------
if (( WITH_FW )); then
    banner "EXERCISE 3: firewall blocks HTTP (test from the Mac)"
    cmd "ufw status numbered"
    note "BREAK: insert a deny rule for 80/tcp above the allow rule (SSH untouched)"
    FW_RULE=1
    cmd "ufw insert 1 deny 80/tcp comment 'lab: temporary block'"
    cmd "ufw status numbered"
    echo
    echo ">>> On the Mac run:  curl -m 5 -I http://127.0.0.1:8080/   (expect a timeout)"
    read -r -p ">>> Press Enter here when done to remove the block... " _ </dev/tty
    note "Loopback is always allowed by UFW, so a local test still works:"
    cmd "curl -sS -o /dev/null -w 'local: HTTP %{http_code}\\n' http://127.0.0.1/health"
    cmd "grep -c 'UFW BLOCK' /var/log/ufw.log || true"
    cmd "ufw delete deny 80/tcp"
    FW_RULE=0
    cmd "ufw status numbered"
    echo ">>> On the Mac run again:  curl -I http://127.0.0.1:8080/   (expect HTTP 200)"
fi

banner "LAB COMPLETE: all services restored"
cmd "systemctl is-active devops-webapp nginx"
cmd "curl -sS -o /dev/null -w 'final: HTTP %{http_code}\\n' http://127.0.0.1/"
echo "Output saved to $OUT"
