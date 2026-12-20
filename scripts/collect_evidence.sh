#!/usr/bin/env bash
# =============================================================================
# collect_evidence.sh - capture real verification output into docs/evidence/
#
#   sudo ./scripts/collect_evidence.sh
#
# Writes one text file per topic (system, permissions, services, nginx,
# network, firewall, ssh, monitoring, setup, git). Secrets are never printed:
# for /etc/devops-webapp/app.env only ownership and mode are shown.
# Root is needed for ufw status, ss -p, nginx -t and sshd -T.
# =============================================================================
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EV="${REPO_DIR}/docs/evidence"
OWNER=${SUDO_USER:-$(id -un)}
(( EUID == 0 )) || { echo "run with sudo" >&2; exit 1; }
mkdir -p "$EV"

CUR=""
section() { CUR="${EV}/$1.txt"; printf '# %s\n# captured %s on %s\n' "$2" "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$(hostname)" > "$CUR"; echo "-> $CUR"; }
cmd()     { { printf '\n$ %s\n' "$*"; bash -c "$*" 2>&1; printf '[exit %s]\n' "$?"; } >> "$CUR"; }

section 01-system "System information"
cmd "cat /etc/os-release | head -4"
cmd "uname -a"
cmd "hostnamectl | grep -Ev 'Machine ID|Boot ID'"
cmd "uptime"
cmd "nproc; free -h"
cmd "df -h /"

section 02-users-permissions "Service account and least-privilege permissions"
cmd "id devopsapp"
cmd "getent passwd devopsapp"
cmd "sudo -l -U devopsapp"
cmd "ls -la /opt/devops-webapp /opt/devops-webapp/app"
cmd "namei -l /opt/devops-webapp/app/__init__.py"
cmd "stat -c '%A %U:%G %n' /etc/devops-webapp /etc/devops-webapp/*"
cmd "ls -la /var/log/devops-webapp"
cmd "runuser -u devopsapp -- test -r /etc/devops-webapp/app.env && echo 'app.env READABLE by devopsapp' || echo 'app.env not readable by devopsapp (expected: systemd reads it as root)'"
cmd "runuser -u devopsapp -- touch /opt/devops-webapp/app/probe 2>&1 || echo 'devopsapp cannot modify its own code (expected)'"
cmd "runuser -u nobody -- ls /opt/devops-webapp 2>&1 || echo 'other users cannot read the app directory (expected)'"
cmd "grep -c '^[A-Z_]*=' /etc/devops-webapp/app.env | sed 's/^/number of settings in app.env (values not shown): /'"

section 03-services "systemd services"
cmd "systemctl status devops-webapp --no-pager -n 0"
cmd "systemctl is-enabled devops-webapp nginx devops-healthcheck.timer"
cmd "systemctl show devops-webapp -p User -p Group -p Restart -p RestartUSec -p NRestarts -p MainPID -p EnvironmentFiles"
cmd "ps -o user,pid,ppid,cmd -C gunicorn"
cmd "journalctl -u devops-webapp -n 15 --no-pager"
cmd "systemd-analyze verify /etc/systemd/system/devops-webapp.service && echo 'unit verified'"
cmd "systemd-analyze security devops-webapp --no-pager | tail -n 1"

section 04-nginx "Nginx reverse proxy and HTTP verification"
cmd "nginx -v"
cmd "nginx -t"
cmd "ls -l /etc/nginx/sites-enabled/"
cmd "systemctl status nginx --no-pager -n 0"
cmd "curl -sS -i http://127.0.0.1/ | head -n 12"
cmd "curl -sS -i http://127.0.0.1/health"
cmd "curl -sS -i http://127.0.0.1/no-such-page"
cmd "curl -sS http://127.0.0.1:8000/health"
cmd "curl -sS -o /dev/null -w 'via VM IP: HTTP %{http_code} in %{time_total}s\n' http://$(hostname -I | awk '{print $1}')/health"
cmd "curl -sS -v http://127.0.0.1/health 2>&1 | grep -E '^(\\*|>|<)' | head -n 25"
cmd "curl -sk -o /dev/null -w 'HTTPS: %{http_code}\n' --max-time 3 https://127.0.0.1/ || echo 'HTTPS not served: no TLS certificate/listener configured (port 443 only allowed in UFW)'"
cmd "tail -n 5 /var/log/nginx/devops-webapp.access.log"

section 05-network "Networking: addresses, listeners, DNS, ICMP"
cmd "ip -br addr"
cmd "ip route"
cmd "ss -tlnp"
cmd "ss -tn state established '( sport = :22 )'"
cmd "resolvectl status | grep -E 'Current DNS|DNS Servers|Link' | head"
cmd "cat /etc/resolv.conf | grep -v '^#'"
cmd "dig example.com A +noall +answer +stats"
cmd "dig +short github.com"
cmd "dig @1.1.1.1 example.com A +short"
cmd "dig -x 1.1.1.1 +short"
cmd "ping -c 3 -W 2 10.0.2.2"
cmd "ping -c 3 -W 2 1.1.1.1"
cmd "ping -c 3 -W 2 example.com"
cmd "ping -c 2 -W 2 127.0.0.1"

section 06-firewall "UFW firewall"
cmd "ufw status verbose"
cmd "ufw status numbered"

section 07-ssh "SSH configuration and authentication"
cmd "sshd -T | grep -Ei '^(port|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitrootlogin) '"
cmd "ls -l /etc/ssh/sshd_config.d/"
cmd "cat /etc/ssh/sshd_config.d/01-devops-hardening.conf 2>/dev/null || echo 'hardening drop-in not installed yet'"
cmd "stat -c '%a %U %n' ~${OWNER}/.ssh ~${OWNER}/.ssh/authorized_keys"
cmd "ssh-keygen -l -f ~${OWNER}/.ssh/authorized_keys || echo 'no keys installed'"
cmd "journalctl -u ssh --no-pager | grep -E 'Accepted (password|publickey)' | tail -n 6"
cmd "runuser -u ${OWNER} -- ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive ${OWNER}@127.0.0.1 true"

section 08-monitoring "Health check script and timer"
cmd "runuser -u devopsapp -- /opt/devops-webapp/scripts/health_check.sh -c /etc/devops-webapp/monitor.env"
cmd "runuser -u devopsapp -- env DISK_WARN=10 MEM_WARN=5 /opt/devops-webapp/scripts/health_check.sh -c /etc/devops-webapp/monitor.env"
cmd "runuser -u devopsapp -- env HEALTH_URL=http://127.0.0.1/does-not-exist UPSTREAM_URL=http://127.0.0.1:8001/health /opt/devops-webapp/scripts/health_check.sh -c /etc/devops-webapp/monitor.env"
cmd "systemctl list-timers devops-healthcheck.timer --no-pager"
cmd "systemctl status devops-healthcheck.service --no-pager -n 0"
cmd "journalctl -u devops-healthcheck.service -n 12 --no-pager"
cmd "tail -n 20 /var/log/devops-webapp/health_check.log"

section 09-setup "setup.sh runs (idempotency)"
cmd "grep -E 'setup.sh starting|unchanged|Preserving|All required packages|already running|installing:|Setup complete|ERROR' /var/log/devops-webapp/setup.log | tail -n 60"

section 10-git "Git history"
cmd "cd '$REPO_DIR' && runuser -u $OWNER -- git log --oneline --graph --all --decorate | head -n 40"
cmd "cd '$REPO_DIR' && runuser -u $OWNER -- git tag -n"
cmd "cd '$REPO_DIR' && runuser -u $OWNER -- git branch -a"
cmd "cd '$REPO_DIR' && runuser -u $OWNER -- git remote -v"

chown -R "$OWNER:" "$EV"
echo "Evidence written to $EV (review before committing)"
