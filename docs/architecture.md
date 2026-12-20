# Architecture

## 1. Deployment diagram

```mermaid
flowchart TB
    subgraph MAC["Mac M3 (host, macOS)"]
        B["Browser / curl / ssh"]
        VB["VirtualBox NAT engine<br/>127.0.0.1:2222 → guest:22<br/>127.0.0.1:8080 → guest:80"]
        B --> VB
    end
    subgraph VM["Ubuntu Server 24.04 arm64 guest (enp0s8 10.0.2.15/24, gw 10.0.2.2)"]
        UFW["UFW / netfilter<br/>default deny incoming<br/>allow 22,80,443/tcp"]
        SSHD["sshd :22<br/>key-only auth"]
        NGX["Nginx :80<br/>sites-enabled/devops-webapp"]
        subgraph SVC["systemd: devops-webapp.service (User=devopsapp)"]
            GM["Gunicorn master"] --> W1["worker 1"] & W2["worker 2"]
        end
        FL["Flask app<br/>/opt/devops-webapp/app"]
        ENV[("/etc/devops-webapp/app.env<br/>root:root 0600")]
        TMR["devops-healthcheck.timer (5 min)"] --> HC["health_check.sh<br/>(User=devopsapp)"]
        LOGS[("/var/log/devops-webapp<br/>/var/log/nginx<br/>journald")]
        UFW --> SSHD
        UFW --> NGX
        NGX -- "HTTP/1.1 127.0.0.1:8000" --> GM
        W1 --> FL
        W2 --> FL
        ENV -. EnvironmentFile .-> SVC
        HC -. "curl :80/health and :8000/health" .-> NGX
        HC --> LOGS
    end
    VB -- "TCP via 10.0.2.2" --> UFW
```

## 2. Components and responsibilities

| Component | File(s) | Responsibility |
|---|---|---|
| Flask app | `app/__init__.py`, `app/config.py`, `app/templates/index.html` | `/` explains the deployment and shows proxy headers; `/health` returns JSON (200 healthy / 503 maintenance); JSON 404/405/500 handlers; request logging |
| WSGI entry | `app/wsgi.py` | `app = create_app()` for Gunicorn |
| Gunicorn | `config/gunicorn.conf.py` | pre-fork WSGI server, 2 workers, logs to stdout/journald, refuses non-loopback bind |
| systemd unit | `deploy/systemd/devops-webapp.service` | runs Gunicorn as `devopsapp`, loads `app.env`, restarts on failure, starts at boot, sandboxing |
| Nginx | `deploy/nginx/devops-webapp.conf` | only public HTTP entry point; reverse proxy with forwarding headers, timeouts, security headers |
| UFW | configured by `scripts/setup.sh` | host firewall: only SSH, HTTP, HTTPS inbound |
| SSH hardening | `scripts/harden_ssh.sh` | key-only authentication after verified key login |
| Monitoring | `scripts/health_check.sh`, `deploy/systemd/devops-healthcheck.{service,timer}`, `config/monitor.env.example` | resource + health checks every 5 minutes, timestamped log |
| Log rotation | `deploy/logrotate/devops-webapp` | weekly rotation of monitoring logs |
| Automation | `scripts/setup.sh` | reproducible, idempotent provisioning |

## 3. Request flow (summary)

1. The browser on the Mac requests `http://127.0.0.1:8080/health`.
2. VirtualBox's NAT engine owns host port 8080 and opens a TCP connection to the guest
   `10.0.2.15:80`, arriving from `10.0.2.2`.
3. UFW (netfilter INPUT chain) matches `80/tcp ALLOW` and the packet reaches the socket.
4. Nginx accepts the connection, parses the HTTP request, matches `location = /health`, and
   forwards it to `127.0.0.1:8000` with `X-Forwarded-For`/`X-Real-IP`/`X-Forwarded-Proto`.
5. The Gunicorn master has the listening socket; a worker process accepts it and calls the
   Flask WSGI app. ProxyFix rewrites `remote_addr` from `X-Forwarded-For`.
6. Flask returns JSON; the response travels back Gunicorn → Nginx → NAT → browser.

The full layer-by-layer explanation is in [networking.md](networking.md).

## 4. File system layout and permissions on the server

| Path | Owner:group | Mode | Why |
|---|---|---|---|
| `/opt/devops-webapp/` | `root:devopsapp` | `0750` | service can read/traverse, cannot write; others no access |
| `/opt/devops-webapp/app/*` | `root:devopsapp` | `0640` (dirs `0750`) | code is read-only for the service |
| `/opt/devops-webapp/venv/` | `root:devopsapp` | `u=rwX,g=rX,o=` | dependencies cannot be tampered with by the app |
| `/opt/devops-webapp/scripts/health_check.sh` | `root:devopsapp` | `0750` | executable by the service group |
| `/etc/devops-webapp/app.env` | `root:root` | `0600` | secrets readable only by root; systemd (PID 1) reads it before dropping privileges |
| `/etc/devops-webapp/monitor.env` | `root:root` | `0644` | thresholds, no secrets |
| `/var/log/devops-webapp/` | `devopsapp:adm` | `2750` | service writes logs; setgid keeps group `adm` so admins can read |
| `/etc/systemd/system/devops-*.{service,timer}` | `root:root` | `0644` | standard unit permissions |
| `/etc/nginx/sites-available/devops-webapp` | `root:root` | `0644` | standard Nginx config |

Service account: `useradd --system --no-create-home --home-dir /opt/devops-webapp
--shell /usr/sbin/nologin devopsapp`, so it has no password, no interactive login and no sudo.

## 5. systemd hardening in the unit

`NoNewPrivileges`, `PrivateTmp`, `PrivateDevices`, `ProtectSystem=strict` (whole file system
read-only for the service), `ProtectHome`, `ProtectKernel*`, `ProtectControlGroups`,
`RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX`, `RestrictNamespaces`, an empty
`CapabilityBoundingSet`, `UMask=0027`. Because the code directory is read-only, `setup.sh`
pre-compiles the `.pyc` files as root.

## 6. Design decisions

| Decision | Alternative | Reason |
|---|---|---|
| Gunicorn on `127.0.0.1:8000` (TCP) | Unix socket | easy to verify with `ss` and `curl` for the assignment; still not reachable externally |
| `app.env` `root:root 0600` | `root:devopsapp 0640` | the app never needs to re-read it; systemd reads it as root |
| Health check through Nginx **and** upstream | only one URL | distinguishes "app down" from "proxy broken" |
| `Restart=on-failure` | `always` | a deliberate `systemctl stop` must stay stopped (used in the troubleshooting lab) |
| systemd timer | cron | journald logging, `Persistent=`, sandboxing, `systemctl list-timers` visibility |
| No TLS certificate | self-signed certificate | a self-signed cert would not be trusted and could be mistaken for "HTTPS works"; port 443 is prepared in UFW |
