# devops-webapp: DevOps 1 End-Term Project

**Course:** DevOps 1 (STDE202), Vijaybhoomi University, End-Term Project [CO4]

A small Flask web application deployed on **Ubuntu Server 24.04 (ARM64, VirtualBox on
an Apple-silicon Mac)** the way a production service would be: a dedicated non-login service
account, Gunicorn managed by systemd, Nginx as reverse proxy, a UFW firewall, SSH key
authentication, Bash monitoring on a systemd timer, and a reproducible, idempotent `setup.sh`.
Everything is kept in Git so a teammate can review and reproduce it.

---

## 1. Purpose

> *"Your team has a simple web app ready to go live. You are the DevOps engineer."*

The goal is the operation of the app, not the app itself. The repository shows how to:

* prepare a Linux server (directories, service user, permissions, packages)
* run the app as a managed background service behind a reverse proxy
* keep configuration out of the code (`/etc/devops-webapp/app.env`)
* secure the host (SSH keys only, firewall allowing only SSH/HTTP/HTTPS)
* monitor resources and application health, and troubleshoot failures
* automate the whole setup and manage the work with a Git branching/PR workflow

## 2. Architecture

```mermaid
flowchart LR
    U["Browser / curl<br/>(Mac host)"] -->|"http://127.0.0.1:8080<br/>VirtualBox NAT port-forward"| NAT["VirtualBox NAT<br/>10.0.2.2"]
    NAT -->|"TCP → guest 10.0.2.15:80"| UFW["UFW firewall<br/>allow 22, 80, 443"]
    UFW --> NGX["Nginx :80<br/>reverse proxy"]
    NGX -->|"proxy_pass<br/>127.0.0.1:8000"| GUN["Gunicorn (2 workers)<br/>user devopsapp"]
    GUN --> APP["Flask app<br/>/ and /health"]
    SYS["systemd"] -. "manages, restarts" .-> GUN
    ENV["/etc/devops-webapp/app.env<br/>root:root 0600"] -. EnvironmentFile .-> SYS
    TMR["devops-healthcheck.timer<br/>every 5 min"] -. runs .-> HC["health_check.sh"]
    HC -. "curl /health" .-> NGX
    HC -. logs .-> LOG["/var/log/devops-webapp/"]
```

| Layer | Component | Listens on | Runs as |
|---|---|---|---|
| Firewall | UFW (netfilter) | n/a | kernel |
| Reverse proxy | Nginx 1.24 | `0.0.0.0:80`, `[::]:80` | master `root`, workers `www-data` |
| App server | Gunicorn | `127.0.0.1:8000` **only** | `devopsapp` |
| Application | Flask 3 | inside Gunicorn | `devopsapp` |
| Supervisor | systemd unit `devops-webapp.service` | n/a | PID 1 |
| Monitoring | `health_check.sh` via `devops-healthcheck.timer` | n/a | `devopsapp` |

More detail: [docs/architecture.md](docs/architecture.md).

## 3. Technologies

Ubuntu Server 24.04 LTS (arm64) · Python 3.12 · Flask 3 · Gunicorn · systemd · Nginx · UFW ·
OpenSSH · Bash · curl/ss/ping/dig · Git & GitHub (CLI `gh`) · pytest.
Docker, Kubernetes, Terraform and CI/CD pipelines are **not** used (not required).

## 4. Repository layout

```
.
├── app/                      Flask application (factory, config, templates)
│   ├── __init__.py           routes /, /health, error handlers, logging
│   ├── config.py             all settings from environment variables
│   ├── wsgi.py               Gunicorn entry point (app.wsgi:app)
│   └── templates/index.html  home page explaining the deployment
├── tests/                    pytest suite
├── config/
│   ├── app.env.example       template for /etc/devops-webapp/app.env
│   ├── monitor.env.example   thresholds for health_check.sh
│   └── gunicorn.conf.py      Gunicorn settings (refuses non-loopback bind)
├── deploy/
│   ├── nginx/devops-webapp.conf
│   ├── systemd/devops-webapp.service
│   ├── systemd/devops-healthcheck.{service,timer}
│   └── logrotate/devops-webapp
├── scripts/
│   ├── setup.sh              reproducible, idempotent server setup (--dry-run)
│   ├── health_check.sh       disk / memory / CPU / /health monitor
│   ├── harden_ssh.sh         guarded SSH password disabling (--check/--apply/--rollback)
│   ├── troubleshoot_lab.sh   controlled break-and-fix exercises
│   └── collect_evidence.sh   captures real verification output
├── docs/                     architecture, networking, troubleshooting, report, viva…
│   └── evidence/             captured command output (no secrets)
├── submission/               rendered report (DOCX/PDF)
├── requirements.txt          runtime deps · requirements-dev.txt adds pytest
└── .gitignore                venvs, caches, logs, *.env, keys are never committed
```

## 5. Installation on a fresh Ubuntu 24.04 VM

Requirements: Ubuntu Server 24.04, a user with `sudo`, Internet access for `apt`/`pip`.

```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/<your-user>/devops-endterm.git
cd devops-endterm
./scripts/setup.sh --dry-run      # preview every action, changes nothing
sudo ./scripts/setup.sh           # install / update (safe to re-run)
```

`setup.sh` performs, in order:

1. **Preflight**: Ubuntu 24.04 check (`--force` to override), root check, source files present.
2. **Packages**: installs only missing ones: `python3-venv nginx ufw curl dnsutils rsync …`.
3. **Service account**: `devopsapp`, a system user with shell `/usr/sbin/nologin` and no home directory.
4. **Directories**: `/opt/devops-webapp` (`root:devopsapp 0750`), `/etc/devops-webapp`,
   `/var/log/devops-webapp` (`devopsapp:adm 2750`).
5. **Code + virtualenv**: rsync of `app/`, venv in `/opt/devops-webapp/venv`, pip install
   only when `requirements.txt` changed (hash-tracked).
6. **Configuration**: creates `/etc/devops-webapp/app.env` with a random `SECRET_KEY`
   **only if it does not exist**; always enforces `root:root 0600`.
7. **systemd**: installs and validates (`systemd-analyze verify`) the unit, enables it,
   restarts only when code, dependencies or the unit changed.
8. **Nginx**: installs the site, disables the stock default site (symlink only), runs
   `nginx -t` (restores the previous config on failure), then reloads.
9. **Monitoring**: installs `health_check.sh`, `monitor.env` and the 5-minute timer.
10. **UFW**: adds allow rules for the *detected guest* SSH port, 80 and 443 **before**
    enabling; never runs `ufw reset`.
11. **Verification**: services active, upstream and `/health` via Nginx return 200, Gunicorn
    not on a public interface, one health check run as `devopsapp`.

Options: `--dry-run`, `--skip-ufw`, `--force`, `--help`. Output is logged to
`/var/log/devops-webapp/setup.log`.

### VirtualBox NAT port forwarding (host → guest)

With NAT networking the guest (`10.0.2.15`) is not reachable from the Mac directly. Add rules
(VM → Settings → Network → Adapter 1 → Port Forwarding), or with the VM running:

```bash
# on the Mac
VBoxManage controlvm "<vm-name>" natpf1 "ssh,tcp,127.0.0.1,2222,,22"
VBoxManage controlvm "<vm-name>" natpf1 "http,tcp,127.0.0.1,8080,,80"
```

Then `ssh -p 2222 <user>@127.0.0.1` and open **http://127.0.0.1:8080/**. Inside the guest,
SSH is still port 22 and Nginx port 80: UFW rules use the guest ports, never 2222/8080.

## 6. Configuration

All runtime settings live in `/etc/devops-webapp/app.env` (template:
[config/app.env.example](config/app.env.example)), loaded by systemd's `EnvironmentFile=`.

| Variable | Default | Purpose |
|---|---|---|
| `APP_NAME`, `APP_ENV`, `APP_VERSION`, `APP_MESSAGE` | see template | shown on `/` and `/health` |
| `LOG_LEVEL` | `INFO` | app and Gunicorn log level |
| `SECRET_KEY` | random | generated by setup.sh, never committed |
| `TRUSTED_PROXIES` | `1` | proxies trusted for `X-Forwarded-*` (ProxyFix) |
| `MAINTENANCE_FILE` | `/etc/devops-webapp/maintenance` | if present, `/health` → 503 |
| `GUNICORN_BIND` | `127.0.0.1:8000` | non-loopback values are refused |
| `GUNICORN_WORKERS`, `GUNICORN_TIMEOUT` | `2`, `30` | Gunicorn tuning |

After editing: `sudo systemctl restart devops-webapp`.
Monitoring thresholds: `/etc/devops-webapp/monitor.env` (see §10).

## 7. Deployment and service management

```bash
sudo systemctl status devops-webapp         # state, PID, recent log lines
sudo systemctl restart devops-webapp        # after config/code changes
sudo systemctl reload devops-webapp         # graceful Gunicorn worker reload (HUP)
journalctl -u devops-webapp -f              # follow app + Gunicorn logs
systemctl show devops-webapp -p NRestarts   # automatic restarts so far
```

Updating the app = `git pull && sudo ./scripts/setup.sh` (only changed parts are reapplied).
The unit has `Restart=on-failure` (3 s back-off, max 5 starts/60 s), starts at boot
(`WantedBy=multi-user.target`) and is sandboxed (`ProtectSystem=strict`, `NoNewPrivileges`,
`PrivateTmp`, empty capability set…).

## 8. Nginx reverse proxy

[deploy/nginx/devops-webapp.conf](deploy/nginx/devops-webapp.conf) listens on port 80 and
forwards to the `devops_webapp` upstream (`127.0.0.1:8000`) with `Host`, `X-Real-IP`,
`X-Forwarded-For`, `X-Forwarded-Proto` and `X-Forwarded-Host`, HTTP/1.1 keep-alive to
the upstream, timeouts, `server_tokens off` and security headers. `/health` has shorter
timeouts and `Cache-Control: no-store`.

```bash
sudo nginx -t && sudo systemctl reload nginx     # always test before reload
tail -f /var/log/nginx/devops-webapp.{access,error}.log
```

## 9. Security

* **Least privilege**: code and venv are owned by `root:devopsapp` (group read-only), so the
  service can run its code but not modify it; `app.env` is `root:root 0600`; the service
  account has no login shell, no password and no sudo rights.
* **Network exposure**: Gunicorn binds to loopback only; only Nginx is public.
* **Firewall**: UFW default deny incoming / allow outgoing; allows `22/tcp` (SSH), `80/tcp`,
  `443/tcp`.
* **SSH**: key authentication, password login disabled by `scripts/harden_ssh.sh`, which
  refuses to act until a key login has been observed in the journal:
  ```bash
  # on the Mac (once):        ssh-copy-id -p 2222 <user>@127.0.0.1
  # test in a NEW terminal:   ssh -p 2222 <user>@127.0.0.1
  sudo ./scripts/harden_ssh.sh --check
  sudo ./scripts/harden_ssh.sh --apply      # keep the current session open
  sudo ./scripts/harden_ssh.sh --rollback   # if anything goes wrong
  ```
* **HTTPS status**: port 443 is open in the firewall, but **no TLS certificate is
  configured**. A trusted certificate (e.g. Let's Encrypt) needs a public domain name pointing
  at a reachable server, which a NAT-ed VirtualBox VM does not have. See
  [docs/networking.md](docs/networking.md#https).

## 10. Monitoring

`scripts/health_check.sh` checks:

| Check | Method | Default thresholds |
|---|---|---|
| Disk | `df -P` per path in `DISK_PATHS` | warn 80 %, crit 90 % |
| Memory | `free -b`: (total − available) / total | warn 80 %, crit 90 % |
| CPU | two `/proc/stat` samples `CPU_SAMPLE_SECONDS` apart (real utilisation, not load average) | warn 80 %, crit 90 % |
| App via Nginx | `curl http://127.0.0.1/health` must return 200 and `"status":"ok"` | — |
| App upstream | `curl http://127.0.0.1:8000/health` (diagnoses which layer fails) | — |

Output lines look like `2026-12-21T01:00:01+0530 [OK      ] memory  usage 32.0% …`.
Exit codes: **0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN**. Thresholds come from
`/etc/devops-webapp/monitor.env` and can be overridden per run:

```bash
/opt/devops-webapp/scripts/health_check.sh -h
sudo -u devopsapp /opt/devops-webapp/scripts/health_check.sh       # normal run
sudo -u devopsapp env DISK_WARN=10 /opt/devops-webapp/scripts/health_check.sh   # force WARNING
systemctl list-timers devops-healthcheck.timer                      # every 5 minutes
tail -f /var/log/devops-webapp/health_check.log
```

## 11. Troubleshooting

Controlled exercises (all self-restoring) are scripted in `scripts/troubleshoot_lab.sh`;
the write-up with real output is in [docs/troubleshooting.md](docs/troubleshooting.md).

| Symptom | First checks |
|---|---|
| `502 Bad Gateway` | `systemctl status devops-webapp`, `ss -tlnp \| grep 8000`, `journalctl -u devops-webapp` |
| Nginx won't reload | `sudo nginx -t` (shows file:line), `journalctl -u nginx` |
| Page unreachable from Mac | VirtualBox port-forward, `sudo ufw status`, `ss -tlnp \| grep :80` |
| `/health` 503 | maintenance flag `/etc/devops-webapp/maintenance` present? |
| SSH refused after hardening | use the still-open session: `sudo ./scripts/harden_ssh.sh --rollback` |

## 12. Verification commands

```bash
curl -i http://127.0.0.1/                 # home page through Nginx
curl -i http://127.0.0.1/health           # JSON, HTTP 200
curl -s http://127.0.0.1:8000/health      # upstream directly (loopback only)
sudo ss -tlnp | grep -E ':(22|80|8000)\b' # 8000 must be on 127.0.0.1
sudo ufw status verbose
systemctl status devops-webapp nginx
sudo sshd -T | grep -Ei 'passwordauthentication|pubkeyauthentication'
dig example.com +short ; ping -c 3 10.0.2.2
sudo ./scripts/collect_evidence.sh        # saves all of the above to docs/evidence/
```

### From the Mac (through VirtualBox NAT)

```bash
curl -i http://127.0.0.1:8080/health      # host port 8080 → guest port 80
ssh -p 2222 <user>@127.0.0.1              # host port 2222 → guest port 22
ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password \
    -p 2222 <user>@127.0.0.1              # must fail: Permission denied (publickey)
```

### Monitoring and logs

```bash
sudo -u devopsapp /opt/devops-webapp/scripts/health_check.sh   # exit 0 = OK
systemctl list-timers devops-healthcheck.timer                  # next scheduled run
tail -n 20 /var/log/devops-webapp/health_check.log
journalctl -u devops-webapp --since "1 hour ago"
```

## 13. Development and tests

```bash
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
pytest -v
```

## 14. Git workflow

`main` is the release branch. Features were developed on `feature/health-endpoint` and
`feature/system-monitor` and merged through GitHub pull requests; a documented merge conflict
between two documentation branches is described in
[docs/git-workflow.md](docs/git-workflow.md). Release tag: `v1.0`.

## 15. Documentation index

* [docs/requirements-matrix.md](docs/requirements-matrix.md): every requirement → file → test → evidence
* [docs/architecture.md](docs/architecture.md): components, request flow, permissions
* [docs/networking.md](docs/networking.md): IP, NAT, DNS, ports, ICMP, HTTP/HTTPS
* [docs/troubleshooting.md](docs/troubleshooting.md): break-and-fix write-up
* [docs/git-workflow.md](docs/git-workflow.md): branches, PRs, conflict resolution, tag
* [docs/evidence-checklist.md](docs/evidence-checklist.md): evidence and screenshots
* [docs/report.md](docs/report.md): the 4–6 page project report
* [docs/viva-preparation.md](docs/viva-preparation.md): viva questions and answers
