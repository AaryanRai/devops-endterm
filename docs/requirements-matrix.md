# Requirements Matrix and Acceptance Audit

States: **COMPLETE** (implemented and verified) · **PREPARED** (files exist, target test not run) ·
**BLOCKED** (needs credentials, network or the owner's action) · **INCOMPLETE** (not done).

_Last updated: 2026-12-21. Status reflects only what has been verified with real output._

## 1. Prepare the server (part of 8 marks)

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 1.1 | Project directory structure | repo layout (README §4); server: `/opt/devops-webapp`, `/etc/devops-webapp`, `/var/log/devops-webapp` | `ls -la`, `namei -l` | `02-users-permissions.txt` | PREPARED |
| 1.2 | Dedicated service user | `setup.sh` `create_service_account` (`devopsapp`, system, nologin) | `id devopsapp`, `getent passwd`, `sudo -l -U` | `02-users-permissions.txt` | PREPARED |
| 1.3 | Sensible file permissions | `setup.sh` `create_directories`, `deploy_code`, `install_env_files` | service cannot read app.env / modify code | `02-users-permissions.txt` | PREPARED |
| 1.4 | Install required packages | `setup.sh` `install_packages` (only missing) | setup run log | `09-setup.txt` | PREPARED |

## 2. Deploy the application

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 2.1 | App with `/` and `/health` | `app/__init__.py`, `tests/` | `pytest -v` | `pytest.txt` | PREPARED |
| 2.2 | Managed background process under service user | `deploy/systemd/devops-webapp.service` | `systemctl status`, `ps -o user -C gunicorn` | `03-services.txt` | PREPARED |
| 2.3 | Starts at boot, restarts on failure | `WantedBy=multi-user.target`, `Restart=on-failure` | `is-enabled`; SIGKILL → NRestarts+1 | `03-services.txt`, `troubleshooting-lab.txt` | PREPARED |
| 2.4 | Nginx reverse proxy | `deploy/nginx/devops-webapp.conf` | `nginx -t`, `curl -i http://127.0.0.1/health` | `04-nginx.txt` | PREPARED |
| 2.5 | Gunicorn bound to 127.0.0.1:8000 only | `config/gunicorn.conf.py` (refuses other binds) | `ss -tlnp` | `05-network.txt` | PREPARED |
| 2.6 | Settings in config file + env vars | `app/config.py`, `config/app.env.example` → `/etc/devops-webapp/app.env` (0600) | config tests; `systemctl show -p EnvironmentFiles` | `pytest.txt`, `03-services.txt` | PREPARED |

## 3. Secure and network it (7 marks)

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 3.1 | SSH key login | `ssh-copy-id` from the Mac | `Accepted publickey` in journal | `07-ssh.txt`, `mac-checks.txt` | BLOCKED (key must be installed from the Mac) |
| 3.2 | Disable password login (after verifying key) | `scripts/harden_ssh.sh` | `sshd -T` → `passwordauthentication no`; password attempt refused | `07-ssh.txt` | BLOCKED (depends on 3.1) |
| 3.3 | Firewall: only SSH, HTTP, HTTPS | `setup.sh` `configure_firewall` | `ufw status verbose` | `06-firewall.txt` | PREPARED |
| 3.4 | Verify with curl, ss, ping/dig | `collect_evidence.sh` | real outputs | `04-nginx.txt`, `05-network.txt` | PREPARED |
| 3.5 | Break something, diagnose, fix, document | `scripts/troubleshoot_lab.sh`, `docs/troubleshooting.md` | lab output | `troubleshooting-lab.txt` | PREPARED |
| 3.6 | HTTPS | UFW allows 443; no certificate (no domain) | `curl https://127.0.0.1` | `04-nginx.txt` | PREPARED (honest: TLS not configured, see networking.md) |
| 3.7 | Access from Mac via port forward | VirtualBox NAT rule 8080→80 | `curl http://127.0.0.1:8080/health` on Mac | `mac-checks.txt`, screenshot S1 | BLOCKED (rule must be added on the Mac) |

## 4. Monitor and automate (10 marks)

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 4.1 | Script checks disk, memory, CPU, `/health` | `scripts/health_check.sh` | runs as user in dev (OK / WARNING / CRITICAL / UNKNOWN cases) | session output; `08-monitoring.txt` | PREPARED (logic tested locally; server run pending) |
| 4.2 | Timestamps, logging | log lines `YYYY-MM-DDTHH:MM:SS+zone [STATUS]` → `/var/log/devops-webapp/health_check.log` | tail log | `08-monitoring.txt` | PREPARED |
| 4.3 | Configurable warning thresholds (default 80 %) | `monitor.env`, env overrides | `DISK_WARN=10` → WARNING | `08-monitoring.txt` | PREPARED |
| 4.4 | Error handling, exit codes | validation, curl errors, flock; 0/1/2/3 | invalid config → exit 3 | session output | PREPARED |
| 4.5 | Scheduled monitoring | `devops-healthcheck.timer` (5 min) | `systemctl list-timers` | `08-monitoring.txt` | PREPARED |
| 4.6 | `setup.sh` reproduces the server | `scripts/setup.sh` | dry run (done); real run + repeated run | `09-setup.txt`, `setup-run-*.txt` | PREPARED (dry run verified) |

## 5. Manage with Git (10 marks)

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 5.1 | GitHub repository | `devops-endterm` (private) | `git remote -v`, `gh repo view` | `10-git.txt` | BLOCKED (GitHub CLI not installed/authenticated) |
| 5.2 | ≥ 8 meaningful commits | conventional commits | `git log --oneline` | `10-git.txt` | COMPLETE (locally; pushing pending) |
| 5.3 | `.gitignore` | `.gitignore` | `git status` clean of venv/caches | repo | COMPLETE |
| 5.4 | Two feature branches | `feature/health-endpoint`, `feature/system-monitor` | `git branch -a` | `10-git.txt` | COMPLETE (locally) |
| 5.5 | Merge via pull requests | GitHub PRs | `gh pr list --state merged` | screenshot S10 | BLOCKED (needs GitHub) |
| 5.6 | Merge conflict resolved and documented | `docs/git-workflow.md` | merge commit | `10-git.txt` | INCOMPLETE |
| 5.7 | Tag v1.0 | annotated tag | `git tag -n` | `10-git.txt` | INCOMPLETE |

## 6. Deliverables (documentation 5 marks)

| ID | Requirement | File | Status |
|---|---|---|---|
| 6.1 | README: purpose, architecture, setup steps | `README.md` | COMPLETE |
| 6.2 | Scripts, configs, docs folder | `scripts/`, `config/`, `deploy/`, `docs/` | COMPLETE |
| 6.3 | Report 4–6 pages with architecture diagram | `docs/report.md`, `submission/` | INCOMPLETE |
| 6.4 | Key commands with real output | `docs/report.md`, `docs/evidence/` | INCOMPLETE |
| 6.5 | HTTP request path: layers, DNS, IP | `docs/networking.md` §7, report | COMPLETE (text) |
| 6.6 | Troubleshooting write-up | `docs/troubleshooting.md` | PREPARED |
| 6.7 | Viva preparation | `docs/viva-preparation.md` | COMPLETE |
