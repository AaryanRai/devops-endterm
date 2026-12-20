#!/usr/bin/env bash
# =============================================================================
# setup.sh - reproduce the devops-webapp server on a fresh Ubuntu 24.04 VM
#
#   sudo ./scripts/setup.sh              # full install / update (idempotent)
#   sudo ./scripts/setup.sh --dry-run    # show what would be done, change nothing
#   ./scripts/setup.sh --dry-run         # dry run also works without root
#   sudo ./scripts/setup.sh --skip-ufw   # leave the firewall untouched
#
# What it does: validates the OS, installs packages, creates the devopsapp
# service account and directories, deploys the code into a virtualenv,
# installs config (never overwriting an existing /etc/devops-webapp/app.env),
# installs and validates the systemd unit and Nginx site, configures UFW
# (SSH + HTTP + HTTPS, never reset) and verifies the result end-to-end.
#
# SSH password hardening is deliberately NOT done here: see harden_ssh.sh.
# =============================================================================
set -Eeuo pipefail

readonly APP_NAME="devops-webapp"
readonly APP_USER="devopsapp"
readonly APP_DIR="/opt/devops-webapp"
readonly VENV_DIR="${APP_DIR}/venv"
readonly CONF_DIR="/etc/devops-webapp"
readonly LOG_DIR="/var/log/devops-webapp"
readonly NGINX_SITE="/etc/nginx/sites-available/${APP_NAME}"
readonly NGINX_LINK="/etc/nginx/sites-enabled/${APP_NAME}"
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SRC_DIR

readonly PACKAGES=(python3 python3-venv python3-pip nginx ufw curl bind9-dnsutils
                   iputils-ping iproute2 rsync logrotate ca-certificates)

DRY_RUN=0
CONFIGURE_UFW=1
FORCE=0
CHANGED_APP=0      # code, dependencies or unit changed -> restart service
CHANGED_UNITS=0    # unit files changed -> daemon-reload

# ----------------------------------------------------------------- helpers ---
log()   { printf '%s [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2"; }
info()  { log INFO "$*"; }
warn()  { log WARN "$*" >&2; }
die()   { log ERROR "$*" >&2; exit 1; }
step()  { printf '\n==> %s\n' "$*"; }

# Execute a command, or only print it in dry-run mode.
run() {
    if (( DRY_RUN )); then
        printf '    [dry-run] %s\n' "$*"
    else
        "$@"
    fi
}

on_error() {
    local rc=$? line=$1
    log ERROR "Command failed (exit ${rc}) at line ${line}: ${BASH_COMMAND}" >&2
    log ERROR "Nothing is left half-configured that a re-run will not fix: correct the cause and run setup.sh again." >&2
    exit "$rc"
}
trap 'on_error $LINENO' ERR

usage() {
    sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    cat <<EOF
Options:
  -n, --dry-run    print the actions without changing the system
      --skip-ufw   do not touch the firewall
      --force      continue on a non-24.04 Ubuntu release
  -h, --help       show this help
EOF
}

# install_if_changed SRC DEST MODE OWNER:GROUP -> returns 0 if file was (re)installed
install_if_changed() {
    local src=$1 dest=$2 mode=$3 owner=$4
    if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
        info "unchanged: ${dest}"
        run chmod "$mode" "$dest"
        run chown "$owner" "$dest"
        return 1
    fi
    info "installing: ${dest}"
    run install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$src" "$dest"
    return 0
}

# systemd-analyze verify also reports problems in unrelated system units;
# only findings that mention our own units are fatal.
verify_units() {
    local out rc
    out=$(systemd-analyze verify "$@" 2>&1) && rc=0 || rc=$?
    if [[ -n "$out" ]] && grep -q "devops-" <<< "$out"; then
        printf '    %s\n' "$out"
        die "systemd-analyze verify reported problems in: $*"
    fi
    [[ -n "$out" ]] && warn "systemd-analyze (unrelated units, rc=${rc}): $(head -n 3 <<< "$out" | tr '\n' ' ')"
    info "systemd-analyze verify OK: $(basename -a "$@" | tr '\n' ' ')"
}

# ------------------------------------------------------------------- steps ---
parse_args() {
    while (( $# )); do
        case "$1" in
            -n|--dry-run) DRY_RUN=1 ;;
            --skip-ufw)   CONFIGURE_UFW=0 ;;
            --force)      FORCE=1 ;;
            -h|--help)    usage; exit 0 ;;
            *) usage >&2; die "Unknown option: $1" ;;
        esac
        shift
    done
}

preflight() {
    step "Preflight checks"
    [[ -r /etc/os-release ]] || die "/etc/os-release not found: unsupported system"
    # shellcheck disable=SC1091
    . /etc/os-release
    [[ "${ID:-}" == "ubuntu" ]] || die "This script supports Ubuntu only (found ${ID:-unknown})"
    if [[ "${VERSION_ID:-}" != "24.04" ]]; then
        (( FORCE )) || die "Tested on Ubuntu 24.04, found ${VERSION_ID:-?}. Use --force to continue anyway."
        warn "Continuing on Ubuntu ${VERSION_ID} because --force was given"
    fi
    info "OS: ${PRETTY_NAME} ($(uname -m))"

    if (( EUID != 0 )); then
        (( DRY_RUN )) || die "Root privileges required. Run: sudo $0 $*"
        warn "Not root: dry run only, some checks are skipped"
    fi

    command -v systemctl >/dev/null || die "systemd is required"
    command -v apt-get   >/dev/null || die "apt-get is required"

    local f
    for f in app/__init__.py app/wsgi.py requirements.txt config/gunicorn.conf.py \
             config/app.env.example deploy/systemd/${APP_NAME}.service \
             deploy/nginx/${APP_NAME}.conf deploy/logrotate/${APP_NAME}; do
        [[ -f "${SRC_DIR}/${f}" ]] || die "Missing source file: ${SRC_DIR}/${f}"
    done
    info "Source directory: ${SRC_DIR}"
}

install_packages() {
    step "Installing packages"
    local missing=() pkg
    for pkg in "${PACKAGES[@]}"; do
        dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed" \
            || missing+=("$pkg")
    done
    if (( ${#missing[@]} == 0 )); then
        info "All required packages already installed"
        return
    fi
    info "Missing packages: ${missing[*]}"
    run apt-get update -q
    run env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${missing[@]}"
}

create_service_account() {
    step "Service account '${APP_USER}'"
    if ! getent group "$APP_USER" >/dev/null; then
        run groupadd --system "$APP_USER"
    fi
    if id "$APP_USER" >/dev/null 2>&1; then
        info "User ${APP_USER} exists: $(id "$APP_USER")"
        if [[ "$(getent passwd "$APP_USER" | cut -d: -f7)" != "/usr/sbin/nologin" ]]; then
            run usermod --shell /usr/sbin/nologin "$APP_USER"
        fi
    else
        run useradd --system --gid "$APP_USER" --home-dir "$APP_DIR" --no-create-home \
            --shell /usr/sbin/nologin --comment "devops-webapp service account" "$APP_USER"
    fi
}

create_directories() {
    step "Directories and permissions"
    # Code is owned by root and only readable by the service group:
    # the app can run its code but cannot modify it.
    run install -d -o root -g "$APP_USER" -m 0750 "$APP_DIR" "$APP_DIR/config" "$APP_DIR/scripts"
    run install -d -o root -g root -m 0755 "$CONF_DIR"
    # setgid so log files inherit group adm (readable by administrators)
    run install -d -o "$APP_USER" -g adm -m 2750 "$LOG_DIR"
}

deploy_code() {
    step "Deploying application code to ${APP_DIR}"
    local changes
    if (( DRY_RUN )); then
        rsync -a --delete --dry-run --itemize-changes --exclude '__pycache__/' \
            "${SRC_DIR}/app/" "${APP_DIR}/app/" 2>/dev/null | sed 's/^/    [dry-run] /' || true
        return
    fi
    # Ignore pure directory-timestamp updates (".d..t......"): compiling .pyc
    # files below changes directory mtimes and must not count as a code change.
    local raw
    raw=$(rsync -a --delete --itemize-changes --exclude '__pycache__/' \
        --chown="root:${APP_USER}" --chmod=D0750,F0640 \
        "${SRC_DIR}/app/" "${APP_DIR}/app/")
    changes=$(grep -Ev '^\.d\.\.t\.+ ' <<< "$raw" || true)
    if [[ -n "$changes" ]]; then
        info "Application files updated:"; printf '    %s\n' "$changes"
        CHANGED_APP=1
    else
        info "Application files unchanged"
    fi
    install_if_changed "${SRC_DIR}/config/gunicorn.conf.py" "${APP_DIR}/config/gunicorn.conf.py" 0640 "root:${APP_USER}" && CHANGED_APP=1
    install_if_changed "${SRC_DIR}/requirements.txt" "${APP_DIR}/requirements.txt" 0640 "root:${APP_USER}" || true
    # Precompile as root: ProtectSystem=strict stops the service writing .pyc files.
    python3 -m compileall -q "${APP_DIR}/app" "${APP_DIR}/config" >/dev/null
    find "${APP_DIR}/app" "${APP_DIR}/config" -name '__pycache__' -type d \
        -exec chown -R "root:${APP_USER}" {} + -exec chmod -R u=rwX,g=rX,o= {} +
}

create_virtualenv() {
    step "Python virtual environment ${VENV_DIR}"
    if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
        run python3 -m venv "$VENV_DIR"
    else
        info "virtualenv exists ($("${VENV_DIR}/bin/python" --version))"
    fi
    local want have=""
    want=$(sha256sum "${SRC_DIR}/requirements.txt" | cut -d' ' -f1)
    [[ -f "${VENV_DIR}/.requirements.sha256" ]] && have=$(<"${VENV_DIR}/.requirements.sha256")
    if [[ "$want" == "$have" ]]; then
        info "Dependencies up to date (requirements.txt unchanged)"
    else
        run "${VENV_DIR}/bin/pip" install --quiet --disable-pip-version-check --upgrade pip
        run "${VENV_DIR}/bin/pip" install --quiet --disable-pip-version-check -r "${SRC_DIR}/requirements.txt"
        (( DRY_RUN )) || echo "$want" > "${VENV_DIR}/.requirements.sha256"
        CHANGED_APP=1
    fi
    run chown -R "root:${APP_USER}" "$VENV_DIR"
    run chmod -R u=rwX,g=rX,o= "$VENV_DIR"
}

install_env_files() {
    step "Runtime configuration in ${CONF_DIR}"
    local env_file="${CONF_DIR}/app.env"
    if [[ -f "$env_file" ]]; then
        info "Preserving existing ${env_file} (not overwritten)"
    else
        info "Creating ${env_file} from template with a random SECRET_KEY"
        if (( ! DRY_RUN )); then
            local secret tmp
            secret=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
            tmp=$(mktemp)
            sed "s/^SECRET_KEY=.*/SECRET_KEY=${secret}/" "${SRC_DIR}/config/app.env.example" > "$tmp"
            install -m 0600 -o root -g root "$tmp" "$env_file"
            rm -f "$tmp"
            CHANGED_APP=1
        fi
    fi
    # Enforce least privilege every run: systemd (root) reads it, nobody else.
    run chown root:root "$env_file"
    run chmod 0600 "$env_file"
}

install_systemd_unit() {
    step "systemd service ${APP_NAME}.service"
    if install_if_changed "${SRC_DIR}/deploy/systemd/${APP_NAME}.service" \
            "/etc/systemd/system/${APP_NAME}.service" 0644 root:root; then
        CHANGED_UNITS=1; CHANGED_APP=1
    fi
    (( CHANGED_UNITS )) && run systemctl daemon-reload
    if (( ! DRY_RUN )); then
        verify_units "/etc/systemd/system/${APP_NAME}.service"
    fi
    run systemctl enable "${APP_NAME}.service" --quiet
    if (( CHANGED_APP )) || ! systemctl is-active --quiet "${APP_NAME}.service"; then
        info "(Re)starting ${APP_NAME}.service"
        run systemctl restart "${APP_NAME}.service"
    else
        info "${APP_NAME}.service already running with current code"
    fi
}

configure_nginx() {
    step "Nginx reverse proxy"
    local backup=""
    if [[ -f "$NGINX_SITE" ]] && ! cmp -s "${SRC_DIR}/deploy/nginx/${APP_NAME}.conf" "$NGINX_SITE"; then
        backup="${NGINX_SITE}.bak.$(date +%Y%m%d%H%M%S)"
        run cp -p "$NGINX_SITE" "$backup"
        info "Backed up previous site config to ${backup}"
    fi
    install_if_changed "${SRC_DIR}/deploy/nginx/${APP_NAME}.conf" "$NGINX_SITE" 0644 root:root || true
    run ln -sfn "$NGINX_SITE" "$NGINX_LINK"

    # The stock 'default' site also claims default_server on :80. Disabling it
    # only removes the symlink; /etc/nginx/sites-available/default is kept.
    if [[ -L /etc/nginx/sites-enabled/default ]]; then
        run rm /etc/nginx/sites-enabled/default
        info "Disabled stock default site (sites-available/default kept)"
    elif [[ -e /etc/nginx/sites-enabled/default ]]; then
        run mv /etc/nginx/sites-enabled/default /etc/nginx/sites-available/default.disabled-by-setup
    fi

    if (( ! DRY_RUN )); then
        if ! nginx -t 2>&1 | sed 's/^/    /'; then :; fi
        if ! nginx -t >/dev/null 2>&1; then
            if [[ -n "$backup" ]]; then
                cp -p "$backup" "$NGINX_SITE"
                warn "Restored previous site config from ${backup}"
            fi
            die "nginx -t failed: Nginx configuration is invalid, not reloading"
        fi
    fi
    run systemctl enable nginx --quiet
    if systemctl is-active --quiet nginx; then
        run systemctl reload nginx
    else
        run systemctl start nginx
    fi
}

install_logrotate() {
    step "Log rotation"
    install_if_changed "${SRC_DIR}/deploy/logrotate/${APP_NAME}" \
        "/etc/logrotate.d/${APP_NAME}" 0644 root:root || true
}

install_monitoring() {
    step "Monitoring: health_check.sh + systemd timer"
    local changed=0 f
    for f in scripts/health_check.sh config/monitor.env.example \
             deploy/systemd/devops-healthcheck.service deploy/systemd/devops-healthcheck.timer; do
        [[ -f "${SRC_DIR}/${f}" ]] || die "Missing source file: ${SRC_DIR}/${f}"
    done
    install_if_changed "${SRC_DIR}/scripts/health_check.sh" "${APP_DIR}/scripts/health_check.sh" \
        0750 "root:${APP_USER}" || true

    local mon_env="${CONF_DIR}/monitor.env"
    if [[ -f "$mon_env" ]]; then
        info "Preserving existing ${mon_env}"
    else
        run install -m 0644 -o root -g root "${SRC_DIR}/config/monitor.env.example" "$mon_env"
    fi

    for f in devops-healthcheck.service devops-healthcheck.timer; do
        install_if_changed "${SRC_DIR}/deploy/systemd/${f}" "/etc/systemd/system/${f}" 0644 root:root \
            && changed=1
    done
    if (( changed )); then
        run systemctl daemon-reload
    fi
    if (( ! DRY_RUN )); then
        verify_units /etc/systemd/system/devops-healthcheck.service \
            /etc/systemd/system/devops-healthcheck.timer
    fi
    run systemctl enable --now devops-healthcheck.timer --quiet
}

ssh_ports() {
    # Ports sshd is configured for, plus anything sshd/ssh.socket actually
    # listens on. Never the VirtualBox host-side forward (e.g. 2222).
    {
        sshd -T 2>/dev/null | awk '$1 == "port" {print $2}'
        ss -Htlnp 2>/dev/null | awk '/"sshd"|ssh\.socket/ {n=split($4,a,":"); print a[n]}'
    } | grep -E '^[0-9]+$' | sort -un
}

configure_firewall() {
    step "Firewall (UFW)"
    if (( ! CONFIGURE_UFW )); then
        info "--skip-ufw given: firewall left unchanged"; return
    fi
    local ports port
    ports=$(ssh_ports | paste -sd' ' - || true)
    [[ -n "$ports" ]] || { warn "Could not detect SSH port, assuming 22"; ports=22; }
    info "Detected SSH port(s) in the guest: ${ports}"

    # Allow rules FIRST so enabling the firewall can never cut off SSH.
    for port in $ports; do
        run ufw allow "${port}/tcp" comment 'SSH'
    done
    run ufw allow 80/tcp comment 'HTTP (nginx)'
    run ufw allow 443/tcp comment 'HTTPS (nginx)'
    if ufw status verbose 2>/dev/null | grep -q "Default: deny (incoming), allow (outgoing)"; then
        info "UFW defaults already deny incoming / allow outgoing"
    else
        run ufw default deny incoming
        run ufw default allow outgoing
    fi
    # Note: we never run 'ufw reset'.
    if ufw status 2>/dev/null | grep -q "^Status: active"; then
        info "UFW already active; rules updated"
    else
        run ufw --force enable
    fi

    local extra
    extra=$(ufw status 2>/dev/null | awk 'NR>4 && /ALLOW/' \
        | grep -vE "^(${ports// /|}|80|443)(/tcp)?( \(v6\))? " || true)
    [[ -z "$extra" ]] || warn "Other ALLOW rules exist (review and remove if not needed):"$'\n'"$extra"
}

verify() {
    step "Verification"
    if (( DRY_RUN )); then info "Dry run: skipping live verification"; return; fi
    local svc
    for svc in "${APP_NAME}" nginx; do
        systemctl is-active --quiet "$svc" || die "${svc} is not active: journalctl -u ${svc} -n 50"
        info "${svc}: active ($(systemctl is-enabled "$svc"))"
    done

    local i code=""
    for i in $(seq 1 15); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8000/ || true)
        [[ "$code" == "200" ]] && break
        sleep 1
    done
    [[ "$code" == "200" ]] || die "Gunicorn did not answer on 127.0.0.1:8000 (HTTP ${code:-none})"
    info "Gunicorn upstream http://127.0.0.1:8000/ -> HTTP ${code}"

    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1/)
    [[ "$code" == "200" ]] || die "Nginx did not proxy / correctly (HTTP ${code})"
    info "Through Nginx http://127.0.0.1/ -> HTTP ${code}"

    local body
    body=$(curl -s --max-time 5 -w '\n%{http_code}' http://127.0.0.1/health)
    code=${body##*$'\n'}
    [[ "$code" == "200" ]] || die "/health through Nginx returned HTTP ${code}: ${body%$'\n'*}"
    info "Through Nginx http://127.0.0.1/health -> HTTP ${code} ${body%$'\n'*}"

    info "Listening sockets (app must be on 127.0.0.1:8000 only):"
    ss -Htlnp | awk '$4 ~ /:(80|8000)$/' | sed 's/^/    /'
    if ss -Htln | awk '{print $4}' | grep -Eq '^(0\.0\.0\.0|\*|\[::\]):8000$'; then
        die "Gunicorn is listening on a public interface"
    fi
    info "Running health_check.sh once as ${APP_USER}:"
    local rc out
    # 'a && b || c' form: a non-zero status here is data, not a script error
    out=$(runuser -u "$APP_USER" -- "${APP_DIR}/scripts/health_check.sh" \
        -c "${CONF_DIR}/monitor.env" 2>&1) && rc=0 || rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    case $rc in
        0) info "health_check.sh: OK" ;;
        1) warn "health_check.sh: WARNING (threshold exceeded, see above)" ;;
        *) die "health_check.sh reported CRITICAL/UNKNOWN (exit ${rc})" ;;
    esac
    systemctl list-timers devops-healthcheck.timer --no-pager | sed 's/^/    /'
    (( CONFIGURE_UFW )) && ufw status verbose | sed 's/^/    /'
    info "Setup complete. Open http://<vm-ip>/ or the VirtualBox-forwarded host port."
}

main() {
    parse_args "$@"
    if (( ! DRY_RUN )) && (( EUID == 0 )); then
        install -d -m 0750 "$LOG_DIR" 2>/dev/null || true
        exec > >(tee -a "${LOG_DIR}/setup.log") 2>&1
    fi
    info "setup.sh starting (dry-run=${DRY_RUN})"
    preflight "$@"
    install_packages
    create_service_account
    create_directories
    deploy_code
    create_virtualenv
    install_env_files
    install_systemd_unit
    configure_nginx
    install_logrotate
    install_monitoring
    configure_firewall
    verify
}

main "$@"
