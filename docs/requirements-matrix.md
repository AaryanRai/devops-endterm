# Requirements Matrix and Acceptance Audit

States: **COMPLETE** (implemented and verified) · **PREPARED** (files exist, target test not run) ·
**BLOCKED** (needs credentials, network or the owner's action) · **INCOMPLETE** (not done).

_Last updated 2026-12-21. A status is COMPLETE only where real output exists in `docs/evidence/`._

## 1. Prepare the server

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 1.1 | Project directory structure | repo layout (README §4); server `/opt/devops-webapp`, `/etc/devops-webapp`, `/var/log/devops-webapp` | `ls -la`, `namei -l` | `02-users-permissions.txt` | COMPLETE |
| 1.2 | Dedicated service user | `setup.sh` → `devopsapp` uid 997, `/usr/sbin/nologin` | `getent passwd`, `sudo -l -U devopsapp` → not allowed | `02-users-permissions.txt` | COMPLETE |
| 1.3 | Sensible file permissions | code `root:devopsapp` 0750/0640, app.env `root:root` 0600, logs `devopsapp:adm` 2750 | devopsapp cannot read app.env or modify code; `nobody` cannot list app dir | `02-users-permissions.txt` | COMPLETE |
| 1.4 | Install required packages | `setup.sh install_packages` (missing only) | run 1 installed nginx, python3-pip; run 2 "All required packages already installed" | `setup-run-1.txt`, `setup-run-2.txt` | COMPLETE |

## 2. Deploy the application

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 2.1 | App with `/` and `/health` | `app/` | pytest 11 passed; `/` 200, `/health` 200 JSON, 404 JSON | `pytest.txt`, `04-nginx.txt` | COMPLETE |
| 2.2 | Managed background process under service user | `devops-webapp.service` | `ps -o user -C gunicorn` → devopsapp; `systemctl show -p User` | `03-services.txt` | COMPLETE |
| 2.3 | Starts at boot, restarts on failure | `WantedBy=multi-user.target`, `Restart=on-failure` | `is-enabled` → enabled; SIGKILL → NRestarts 0→1, back in 3 s | `03-services.txt`, `troubleshooting-lab.txt` | COMPLETE |
| 2.4 | Nginx reverse proxy | `deploy/nginx/devops-webapp.conf` | `nginx -t` ok; `curl -i http://127.0.0.1/health` → `Server: nginx`, 200 | `04-nginx.txt` | COMPLETE |
| 2.5 | Gunicorn on 127.0.0.1:8000 only | `config/gunicorn.conf.py` (refuses public bind) | `ss -tlnp` → `127.0.0.1:8000`; bind-guard test | `05-network.txt`, setup runs | COMPLETE |
| 2.6 | Settings in config file and env vars | `app/config.py`, `/etc/devops-webapp/app.env` | `EnvironmentFiles=/etc/devops-webapp/app.env`; `/health` shows `environment: production` from env | `03-services.txt`, `04-nginx.txt` | COMPLETE |

## 3. Secure and network it

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 3.1 | SSH key login | Mac ED25519 key via `ssh-copy-id` | `Accepted publickey for aaryan-rai from 10.0.2.2` (before and after hardening) | `07-ssh.txt`, `mac-checks.txt` | COMPLETE |
| 3.2 | Disable password login after verifying key | `scripts/harden_ssh.sh --apply` | `sshd -T` → `passwordauthentication no`; password-only attempt → `Permission denied (publickey)` | `07-ssh.txt`, `mac-checks.txt` | COMPLETE |
| 3.3 | Firewall allows only SSH, HTTP, HTTPS | `setup.sh configure_firewall` | `ufw status verbose` → deny incoming; 22, 80, 443 only | `06-firewall.txt` | COMPLETE |
| 3.4 | Verify with curl, ss, ping/dig | `collect_evidence.sh` | curl 200 via 127.0.0.1 and 10.0.2.15; ss; dig A/PTR; ping 10.0.2.2/1.1.1.1 | `04-nginx.txt`, `05-network.txt` | COMPLETE |
| 3.5 | Break, diagnose, fix, document | `troubleshoot_lab.sh`, `docs/troubleshooting.md` | 502 → restart; nginx -t error → restore; plus real setup defect | `troubleshooting-lab.txt` | COMPLETE |
| 3.6 | HTTPS | 443 allowed in UFW; **no TLS certificate** (no domain) | `curl https://127.0.0.1/` → connection refused (documented honestly) | `04-nginx.txt` | COMPLETE as firewall rule / TLS not implemented (out of scope without a domain) |
| 3.7 | Access from the Mac via NAT port forward | VirtualBox rule 8080→80 | Nginx log: `10.0.2.2 "GET /health" 200 "curl/8.7.1"` (Mac's curl) | `mac-checks.txt` | COMPLETE |

## 4. Monitor and automate

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 4.1 | Checks disk, memory, CPU, `/health` | `scripts/health_check.sh` | OK run on server | `08-monitoring.txt` | COMPLETE |
| 4.2 | Timestamps and logging | ISO timestamps → `/var/log/devops-webapp/health_check.log` and journald | log tail | `08-monitoring.txt`, `timer-run.txt` | COMPLETE |
| 4.3 | Warning thresholds (configurable, default 80 %) | `monitor.env` + env overrides | `DISK_WARN=10 MEM_WARN=5` → WARNING, exit 1 | `08-monitoring.txt` | COMPLETE |
| 4.4 | Error handling and exit codes | validation, curl errors, flock, 0/1/2/3 | app failure → CRITICAL exit 2; bad config → UNKNOWN exit 3 | `troubleshooting-lab.txt`, `health-check-dev-runs.txt` | COMPLETE |
| 4.5 | Scheduled monitoring | `devops-healthcheck.timer` | first scheduled run 01:25:03 → OK, unit finished | `timer-run.txt` | COMPLETE |
| 4.6 | `setup.sh` reproduces the server | `scripts/setup.sh` | dry run; real run 1 (fresh) → all verified; run 2 → unchanged except one needless restart, fixed in `a75b254` | `setup-run-1.txt`, `setup-run-2.txt`, `09-setup.txt` | COMPLETE (fix logic verified by simulation; server re-run → `setup-run-3/4.txt`) |

## 5. Manage with Git

| ID | Requirement | Implementation | Test / verification | Evidence | Status |
|---|---|---|---|---|---|
| 5.1 | GitHub repository | https://github.com/AaryanRai/devops-endterm (private) | `gh repo view`, `git remote -v` | `10-git.txt` | COMPLETE |
| 5.2 | ≥ 8 meaningful commits | 20+ conventional commits | `git log --oneline` | `10-git.txt` | COMPLETE |
| 5.3 | `.gitignore` | `.gitignore` | venv, caches, `*.env`, keys not tracked | repo | COMPLETE |
| 5.4 | Two feature branches | `feature/health-endpoint`, `feature/system-monitor` | `git branch -a` | `10-git.txt` | COMPLETE |
| 5.5 | Merged via pull requests | PR #1 (`c390e69`), PR #2 (`bb4fff3`) | `gh pr list --state merged` | `git-workflow.md`, screenshot S10 | COMPLETE |
| 5.6 | Merge conflict resolved and documented | README §12, merge `345227f` | real conflict output | `merge-conflict.txt`, `git-workflow.md` | COMPLETE |
| 5.7 | Tag v1.0 | annotated tag on final `main` | `git tag -n`, `git ls-remote --tags` | `10-git.txt` | INCOMPLETE (created after the final setup re-run) |

## 6. Deliverables

| ID | Requirement | File | Status |
|---|---|---|---|
| 6.1 | README: purpose, architecture, setup steps | `README.md` | COMPLETE |
| 6.2 | Scripts, configs, docs folder | `scripts/`, `config/`, `deploy/`, `docs/` | COMPLETE |
| 6.3 | Report 4–6 pages with architecture diagram | `docs/report.md` → `submission/report.pdf` (5 pages), `report.docx` | COMPLETE |
| 6.4 | Key commands with real output | report §3–8, `docs/evidence/` | COMPLETE |
| 6.5 | HTTP request path: layers, DNS, IP | report §5.1, `docs/networking.md` §7 | COMPLETE |
| 6.6 | Troubleshooting write-up | `docs/troubleshooting.md` | COMPLETE |
| 6.7 | Viva preparation | `docs/viva-preparation.md` | COMPLETE |
| 6.8 | Screenshots | `docs/evidence-checklist.md` §B | BLOCKED (must be taken manually by the student) |
