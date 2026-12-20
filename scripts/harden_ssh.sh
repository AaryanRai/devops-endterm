#!/usr/bin/env bash
# =============================================================================
# harden_ssh.sh - disable SSH password login ONLY after key login is proven
#
#   sudo ./scripts/harden_ssh.sh --check      # read-only report (default)
#   sudo ./scripts/harden_ssh.sh --apply      # harden, with safety checks
#   sudo ./scripts/harden_ssh.sh --rollback   # remove the hardening drop-in
#
# Safety rules enforced by --apply:
#   1. the invoking user's ~/.ssh/authorized_keys contains a valid public key
#   2. the SSH journal shows a successful *publickey* login for that user,
#      i.e. key login has actually been tested, not just installed
#   3. you type 'yes' to confirm a second session can be opened
#   4. sshd_config is backed up and the new config validated with 'sshd -t'
#      before 'systemctl reload ssh' (reload keeps existing sessions open)
# Keep your current SSH session open until a NEW key-based login succeeds.
# =============================================================================
set -Eeuo pipefail

readonly DROPIN=/etc/ssh/sshd_config.d/01-devops-hardening.conf
readonly BACKUP_DIR=/etc/ssh/backup
MODE=check
TARGET_USER=${SUDO_USER:-${USER}}

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
trap 'die "unexpected error at line $LINENO: $BASH_COMMAND"' ERR

case "${1:---check}" in
    --check) MODE=check ;; --apply) MODE=apply ;; --rollback) MODE=rollback ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1 (use --check, --apply or --rollback)" ;;
esac
(( EUID == 0 )) || die "run with sudo"

effective() {
    sshd -T 2>/dev/null | grep -Ei '^(port|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitrootlogin|authenticationmethods) '
}

reload_ssh() {
    sshd -t || die "sshd -t failed; not reloading"
    systemctl reload ssh
    info "ssh reloaded (existing sessions are not interrupted)"
}

home=$(getent passwd "$TARGET_USER" | cut -d: -f6)
auth_keys="${home}/.ssh/authorized_keys"
key_count=0
if [[ -s "$auth_keys" ]]; then
    key_count=$(ssh-keygen -l -f "$auth_keys" 2>/dev/null | wc -l || true)
fi
pubkey_login=$(journalctl -u ssh --since "-14 days" --no-pager 2>/dev/null \
    | grep -c "Accepted publickey for ${TARGET_USER} " || true)

info "Target user: ${TARGET_USER} (home ${home})"
info "Valid keys in ${auth_keys}: ${key_count}"
info "Successful publickey logins for ${TARGET_USER} in the last 14 days: ${pubkey_login}"
info "Effective sshd settings:"; effective | sed 's/^/    /'
[[ -f "$DROPIN" ]] && info "Hardening drop-in present: ${DROPIN}"

case "$MODE" in
check)
    if (( key_count == 0 )); then
        warn "No key installed. From the Mac run:  ssh-copy-id -p <host-port> ${TARGET_USER}@127.0.0.1"
    elif (( pubkey_login == 0 )); then
        warn "Key installed but no key-based login seen yet. Open a NEW session from the Mac first."
    else
        info "Ready: key login verified. Run with --apply to disable password authentication."
    fi
    ;;
apply)
    [[ "$TARGET_USER" != root ]] || die "run via sudo from your normal account, not as root"
    (( key_count > 0 )) || die "no valid public key in ${auth_keys}; refusing to disable passwords"
    (( pubkey_login > 0 )) || die "no 'Accepted publickey for ${TARGET_USER}' in the ssh journal; log in once with the key first"
    stat_line=$(stat -c '%a %U' "$home/.ssh" "$auth_keys" | tr '\n' ' ')
    info "Permissions (.ssh, authorized_keys): ${stat_line}"
    if grep -Eqi '^\s*Match\s' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null; then
        warn "A Match block exists in sshd config; check it does not re-enable passwords"
    fi
    read -r -p "Keep THIS session open. Type 'yes' to disable SSH password login: " answer
    [[ "$answer" == "yes" ]] || die "aborted by user, nothing changed"

    ts=$(date +%Y%m%d-%H%M%S)
    install -d -m 0700 "$BACKUP_DIR"
    cp -p /etc/ssh/sshd_config "${BACKUP_DIR}/sshd_config.${ts}"
    [[ -f "$DROPIN" ]] && cp -p "$DROPIN" "${BACKUP_DIR}/$(basename "$DROPIN").${ts}"
    info "Backed up sshd_config to ${BACKUP_DIR}/sshd_config.${ts}"

    # 01- sorts before other drop-ins; sshd uses the FIRST value it reads.
    cat > "$DROPIN" <<'EOF'
# Managed by devops-webapp scripts/harden_ssh.sh: key-only SSH login
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PubkeyAuthentication yes
PermitRootLogin no
EOF
    chmod 0644 "$DROPIN"
    if ! sshd -t; then
        rm -f "$DROPIN"
        die "new configuration invalid; drop-in removed, nothing applied"
    fi
    reload_ssh
    info "New effective settings:"; effective | sed 's/^/    /'
    cat <<EOF

NEXT (from the Mac, while this session stays open):
  1. Key login must work:      ssh -p <host-port> ${TARGET_USER}@127.0.0.1
  2. Password must be refused: ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password -p <host-port> ${TARGET_USER}@127.0.0.1
     expected: "Permission denied (publickey)."
If step 1 fails, run in THIS session:  sudo $0 --rollback
EOF
    ;;
rollback)
    if [[ -f "$DROPIN" ]]; then
        ts=$(date +%Y%m%d-%H%M%S)
        install -d -m 0700 "$BACKUP_DIR"
        mv "$DROPIN" "${BACKUP_DIR}/$(basename "$DROPIN").removed.${ts}"
        reload_ssh
        info "Hardening removed; settings now:"; effective | sed 's/^/    /'
    else
        info "No hardening drop-in present; nothing to roll back"
    fi
    ;;
esac
