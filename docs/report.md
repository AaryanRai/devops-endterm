# DevOps 1 End-Term Project Report: Deploying, Securing and Monitoring a Web Application

**Course:** DevOps 1 (STDE202) · **School:** Vijaybhoomi School of Science and Technology ·
**Term:** End-Term, December 2026 · **Student:** Aaryan Rai ·
**Repository:** `devops-endterm` (GitHub, URL: _[to be added after publishing]_)

## 1. Objective

Take a simple web application "live" as its DevOps engineer: prepare an Ubuntu server, run the
app as a managed service behind a reverse proxy, secure and verify the network, monitor it,
automate the setup and keep all work in Git so that a teammate can review and reproduce it.

**Environment (inspected, not assumed).** Ubuntu Server 24.04.5 LTS, kernel
7.0.0-43-generic, `aarch64`, 2 vCPU, 3.8 GiB RAM, 24 GB disk, running in VirtualBox (NAT) on a
Mac M3 and administered through VS Code Remote-SSH. Guest address `10.0.2.15/24`, gateway
`10.0.2.2`. No public IP, domain or TLS certificate exists, which is acceptable for this local
demonstration.

**Stack.** Python 3.12, Flask 3, Gunicorn, systemd, Nginx 1.24, UFW, OpenSSH, Bash, Git/GitHub.

## 2. Architecture

![Architecture: browser → VirtualBox NAT → UFW → Nginx :80 → Gunicorn 127.0.0.1:8000 (systemd, user devopsapp) → Flask](diagrams/architecture.png)

Only Nginx is exposed. Gunicorn listens on loopback and is supervised by systemd under the
non-login account `devopsapp`. Runtime settings come from `/etc/devops-webapp/app.env`
(root-only), and a systemd timer runs the monitoring script every five minutes.

| Component | Listens on | Runs as | Managed by |
|---|---|---|---|
| Nginx (reverse proxy) | `0.0.0.0:80`, `[::]:80` | root master / www-data workers | `nginx.service` |
| Gunicorn + Flask | `127.0.0.1:8000` only | `devopsapp` | `devops-webapp.service` |
| health_check.sh | n/a | `devopsapp` | `devops-healthcheck.timer` |
| sshd | `:22` | root | `ssh.service` |

## 3. Server preparation

`scripts/setup.sh` performs every step and was written so that it can be run repeatedly
(idempotent). Key decisions:

* **Service account:** `useradd --system --no-create-home --home-dir /opt/devops-webapp
  --shell /usr/sbin/nologin devopsapp`, so it has no password, shell or sudo.
* **Directories and permissions:** code and virtualenv `root:devopsapp`, dirs `0750`/files `0640`.
  The service can execute its code but not modify it. `app.env` is `root:root 0600`; systemd
  reads it as PID 1 before dropping privileges. The log directory `/var/log/devops-webapp` is
  `devopsapp:adm 2750` (setgid so admins in `adm` can read).
* **Packages:** only missing ones are installed (`python3-venv nginx ufw curl dnsutils rsync …`).

```
$ id devopsapp ; ls -l /etc/devops-webapp
[EVIDENCE PENDING: docs/evidence/02-users-permissions.txt after the server run]
```

## 4. Deployment

* **systemd unit** `devops-webapp.service`: `User=devopsapp`, `EnvironmentFile=/etc/devops-webapp/app.env`,
  `ExecStart=…/venv/bin/gunicorn --config …/gunicorn.conf.py app.wsgi:app`,
  `Restart=on-failure`, `RestartSec=3`, start limit 5 per 60 s, `WantedBy=multi-user.target`,
  and sandboxing (`ProtectSystem=strict`, `NoNewPrivileges`, `PrivateTmp`, empty capability set).
* **Gunicorn** binds `127.0.0.1:8000`. Its config refuses any non-loopback bind.
* **Nginx** proxies `:80` to the upstream with `Host`, `X-Real-IP`, `X-Forwarded-For`,
  `X-Forwarded-Proto`, keep-alive, timeouts and security headers. The stock default site is
  disabled (symlink removed only). `nginx -t` is run before every reload.
* **Configuration**: app name, environment, log level, secret key, proxy count, maintenance
  flag and Gunicorn settings are all environment variables. `setup.sh` generates a random
  `SECRET_KEY` on first install and never overwrites an existing `app.env`.

```
$ curl -i http://127.0.0.1/health
[EVIDENCE PENDING: docs/evidence/04-nginx.txt]
$ sudo ss -tlnp | grep -E ':(80|8000)\b'
[EVIDENCE PENDING: docs/evidence/05-network.txt]
```

## 5. Security and networking

**Firewall.** UFW: default deny incoming, allow outgoing; allow `22/tcp`, `80/tcp`, `443/tcp`.
The SSH port is detected from the guest (`sshd -T`), never the VirtualBox host port 2222, and
allow rules are added *before* `ufw enable`; `ufw reset` is never used.

**SSH.** Before the change the server accepted passwords (journal:
`Accepted password for aaryan-rai from 10.0.2.2 port 58909 ssh2`) and `authorized_keys` was
empty. `scripts/harden_ssh.sh --apply` disables password and keyboard-interactive login and
root login through a `sshd_config.d/01-…` drop-in, but only after it finds a valid key **and**
an `Accepted publickey` login in the journal. It backs up the config, validates it with `sshd -t`
and reloads, so existing sessions stay open. _[EVIDENCE PENDING: 07-ssh.txt]_

**HTTPS (honest status).** Port 443 is allowed, but no certificate is configured. A trusted
certificate needs a public domain and Internet reachability, which a NAT-ed VM does not have.

**Verification tools.** `curl` (HTTP status and headers), `ss` (listeners), `ping` (ICMP
reachability), `dig` (DNS). _[EVIDENCE PENDING: 05-network.txt]_

### 5.1 How an HTTP request reaches the app

1. **DNS (application layer):** for a name like `app.example.com` the client asks its resolver
   for the A record. Here the client uses an IP (`127.0.0.1:8080` on the Mac), so no lookup is
   needed; `dig` is used to show resolution for outbound names.
2. **TCP (transport):** the Mac opens a TCP connection (SYN, SYN-ACK, ACK) to `127.0.0.1:8080`.
3. **NAT:** VirtualBox owns host port 8080 and opens a connection to the guest `10.0.2.15:80`.
   The source becomes `10.0.2.2` (a private RFC 1918 address; nothing is publicly routable).
4. **IP / link:** packets `10.0.2.2 → 10.0.2.15` cross the virtual Ethernet adapter (ARP resolves MACs).
5. **Firewall:** netfilter/UFW accepts the new connection because `80/tcp` is allowed.
6. **Nginx:** parses `GET /health HTTP/1.1`, matches `location = /health`, forwards it to
   `127.0.0.1:8000` adding `X-Forwarded-For: 10.0.2.2`.
7. **Gunicorn → Flask:** a worker calls the WSGI app; ProxyFix restores the client IP; Flask returns
   `200` with JSON. The response returns along the same path.

`ping` only proves layer-3 reachability (ICMP) and is emulated by VirtualBox NAT, so `curl` is
used to test the service itself.

## 6. Monitoring and automation

**health_check.sh** checks disk (`df -P`), memory (`free -b`, used = total − available),
**CPU utilisation from two `/proc/stat` samples** (not load average) and `/health` both through
Nginx and directly on the upstream, so it can tell which layer failed. Thresholds (default warn
80 %, crit 90 %) come from `/etc/devops-webapp/monitor.env` (parsed, not `source`d) and can be
overridden by environment variables. Every line is timestamped. Exit codes: 0 OK, 1 WARNING,
2 CRITICAL, 3 UNKNOWN. It runs every 5 minutes from `devops-healthcheck.timer` as `devopsapp`.

Real output during development, before deployment, so the HTTP checks correctly fail
(full file: `docs/evidence/health-check-dev-runs.txt`):

```
$ ./scripts/health_check.sh
2026-12-21T00:58:06+0530 [OK      ] disk:/         usage 51% (warn 80%, crit 90%)
2026-12-21T00:58:06+0530 [OK      ] memory         usage 32.8% (1277 MiB of 3891 MiB, warn 80%, crit 90%)
2026-12-21T00:58:08+0530 [OK      ] cpu            utilisation 0.5% over 2s, 2 CPU(s) (warn 80%, crit 90%)
2026-12-21T00:58:08+0530 [CRITICAL] http:nginx     http://127.0.0.1/health unreachable (curl exit 7: ...)
2026-12-21T00:58:08+0530 [CRITICAL] http:upstream  http://127.0.0.1:8000/health unreachable (curl exit 7: ...)
2026-12-21T00:58:08+0530 [INFO    ] diagnosis      app/Gunicorn is down or unhealthy: systemctl status ...
2026-12-21T00:58:08+0530 [CRITICAL] summary        overall status CRITICAL (exit 2)
$ DISK_WARN=40 MEM_WARN=10 ./scripts/health_check.sh
2026-12-21T00:58:08+0530 [WARNING ] disk:/         usage 51% (warn 40%, crit 90%)
2026-12-21T00:58:08+0530 [WARNING ] memory         usage 32.8% (1277 MiB of 3891 MiB, warn 10%, crit 90%)
$ DISK_WARN=95 DISK_CRIT=90 ./scripts/health_check.sh
UNKNOWN: DISK_WARN (95) must not exceed DISK_CRIT (90)          [exit 3]
```

On the server: _[EVIDENCE PENDING: 08-monitoring.txt: OK, forced WARNING and CRITICAL runs]_

**setup.sh** validates the OS and privileges, installs packages, creates the user and
directories, deploys code into a virtualenv, preserves configuration, installs and validates
the unit (`systemd-analyze verify`) and Nginx site (`nginx -t`, automatic restore on failure),
installs monitoring, configures UFW safely and verifies everything end-to-end. It supports
`--dry-run` and `--skip-ufw`, logs to `/var/log/devops-webapp/setup.log` and reports the failing
line on error. A second run changes nothing. _[EVIDENCE PENDING: 09-setup.txt]_

## 7. Git workflow

13+ meaningful commits in Conventional-Commit style; `.gitignore` excludes virtualenvs, caches,
logs, `*.env` and keys. Two features were developed on separate branches from the same base:
`feature/health-endpoint` and `feature/system-monitor`, merged through GitHub pull requests
_[PR links pending]_. A planned conflict between `docs/verify-from-mac` and
`docs/verify-monitoring` (both rewrote the same README line) was resolved by keeping both
subsections:

```
$ git merge --no-ff docs/verify-monitoring
Auto-merging README.md
CONFLICT (content): Merge conflict in README.md
Automatic merge failed; fix conflicts and then commit the result.
$ git status --short
UU README.md
```

The release is tagged `v1.0` _[pending]_.

## 8. Troubleshooting

_[EVIDENCE PENDING: summary of docs/troubleshooting.md with real output from
troubleshooting-lab.txt: (1) stopped service → 502 → diagnosis → restart;
(2) Nginx syntax error → nginx -t → restore.]_

## 9. Conclusion

The application runs as a supervised, sandboxed, least-privilege service behind Nginx, with a
firewall, key-only SSH, monitoring with thresholds and a reproducible setup script, all
version-controlled with a branch/PR workflow. Next steps on a real server: a domain and Let's
Encrypt certificate, CI (pytest on every PR), alerting on CRITICAL results and off-host log
collection.
