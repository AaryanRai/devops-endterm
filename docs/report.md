# DevOps 1 End-Term Project Report: Deploying, Securing and Monitoring a Web Application

**Course:** DevOps 1 (STDE202) · **School:** Vijaybhoomi School of Science and Technology ·
**Term:** End-Term, December 2026 · **Student:** Aaryan Rai ·
**Repository:** https://github.com/AaryanRai/devops-endterm (private; release tag `v1.0`)

## 1. Objective and environment

The brief: take a simple web app live as its DevOps engineer. That means preparing the server,
deploying the app behind a reverse proxy, securing and verifying the network, monitoring it,
automating the setup, and keeping everything in Git so a teammate can review and reproduce it.

**Environment (inspected, not assumed):** Ubuntu Server 24.04.5 LTS, kernel 7.0.0-43, `aarch64`,
2 vCPU, 3.8 GiB RAM, 24 GB disk. VirtualBox VM (NAT) on a Mac M3, administered through VS Code
Remote-SSH. Guest `10.0.2.15/24`, gateway `10.0.2.2`. There is no public IP, domain or TLS
certificate. **Stack:** Python 3.12, Flask 3, Gunicorn 23, systemd, Nginx 1.24, UFW, OpenSSH,
Bash, Git/GitHub. All outputs below are real and were captured with
`scripts/collect_evidence.sh` and `scripts/troubleshoot_lab.sh` on 2026-12-21 (full files in
`docs/evidence/`). Long lines are shortened with `…`.

## 2. Architecture

![Request path: Mac browser → VirtualBox NAT (8080→80, 2222→22) → UFW → Nginx :80 → Gunicorn 127.0.0.1:8000 under systemd as devopsapp → Flask](diagrams/architecture.png)

Only Nginx (port 80) and sshd (22) are reachable. Gunicorn listens on loopback and is supervised
by systemd as the non-login account `devopsapp`. Settings come from the root-only file
`/etc/devops-webapp/app.env`, and a systemd timer runs the monitor every 5 minutes.

## 3. Server preparation

`scripts/setup.sh` creates everything. Design: code and virtualenv are owned by
`root:devopsapp` (dirs 0750, files 0640), so the service can run its code but cannot change it,
and other users cannot read it. `app.env` is `root:root 0600`: systemd (PID 1) reads it
before dropping privileges.

```
$ getent passwd devopsapp ; sudo -l -U devopsapp
devopsapp:x:997:984:devops-webapp service account:/opt/devops-webapp:/usr/sbin/nologin
User devopsapp is not allowed to run sudo on Mac.
$ namei -l /opt/devops-webapp/app/__init__.py
drwxr-x--- root devopsapp devops-webapp
drwxr-x--- root devopsapp app
-rw-r----- root devopsapp __init__.py
$ stat -c '%A %U:%G %n' /etc/devops-webapp/*
-rw------- root:root /etc/devops-webapp/app.env
-rw-r--r-- root:root /etc/devops-webapp/monitor.env
$ runuser -u devopsapp -- touch /opt/devops-webapp/app/probe
touch: cannot touch '/opt/devops-webapp/app/probe': Permission denied
$ runuser -u devopsapp -- test -r /etc/devops-webapp/app.env || echo …
app.env not readable by devopsapp (expected: systemd reads it as root)
```

## 4. Deployment

**systemd** (`devops-webapp.service`): `User=devopsapp`, `EnvironmentFile=`, Gunicorn
`ExecStart`, `Restart=on-failure`, `RestartSec=3`, start limit 5/60 s,
`WantedBy=multi-user.target` (starts at boot), and sandboxing (`ProtectSystem=strict`,
`NoNewPrivileges`, empty capability set…); `systemd-analyze security` rates it
*"3.2 OK"*. **Gunicorn** binds `127.0.0.1:8000` and its config refuses any other address.
**Nginx** proxies `:80` to the upstream with `Host`, `X-Real-IP`, `X-Forwarded-For` and
`X-Forwarded-Proto`, timeouts and security headers. The stock default site is disabled and
`nginx -t` runs before every reload.

```
$ systemctl show devops-webapp -p User -p Restart -p EnvironmentFiles
Restart=on-failure
EnvironmentFiles=/etc/devops-webapp/app.env (ignore_errors=no)
User=devopsapp
$ ps -o user,pid,ppid,cmd -C gunicorn
devopsa+ 15846     1 /opt/devops-webapp/venv/bin/python3 …/gunicorn --config …/gunicorn.conf.py app.wsgi:app
devopsa+ 15847 15846 …    (worker)          devopsa+ 15848 15846 …    (worker)
$ curl -sS -i http://127.0.0.1/health
HTTP/1.1 200 OK
Server: nginx
Content-Type: application/json
X-Content-Type-Options: nosniff
{"checks":{"application":"ok","configuration":"ok","maintenance_mode":"off"},
 "environment":"production","service":"DevOps Web App","status":"ok",…,"version":"1.0.0"}
$ ss -tlnp | grep -E ':(22|80|8000) '
LISTEN 0 511     0.0.0.0:80    users:(("nginx",…))
LISTEN 0 4096    0.0.0.0:22    users:(("sshd",pid=1015,…),("systemd",pid=1,…))
LISTEN 0 2048  127.0.0.1:8000  users:(("gunicorn",pid=15848,…),…)
```

From the Mac, `curl http://127.0.0.1:8080/health` reached Nginx through the port forward.
Nginx logged `10.0.2.2 "GET /health HTTP/1.1" 200 … "curl/8.7.1"` (the Mac's curl).

## 5. Security and networking

**Firewall:** UFW default deny incoming and allow outgoing, with only SSH, HTTP and HTTPS allowed.
`setup.sh` detects the *guest* SSH port with `sshd -T` (22, not the VirtualBox host port 2222),
adds the allow rules **before** `ufw enable`, and never runs `ufw reset`.

```
$ sudo ufw status verbose
Status: active
Default: deny (incoming), allow (outgoing), disabled (routed)
22/tcp   ALLOW IN  Anywhere   # SSH
80/tcp   ALLOW IN  Anywhere   # HTTP (nginx)
443/tcp  ALLOW IN  Anywhere   # HTTPS (nginx)        (+ the same three rules for v6)
```

**SSH hardening.** Initially the server accepted passwords and `authorized_keys` was empty. The
Mac's ED25519 key was installed with `ssh-copy-id` and a key login was confirmed
(`Accepted publickey for aaryan-rai from 10.0.2.2 … ED25519 SHA256:yTnv…`). Only then did
`harden_ssh.sh --apply` run. It refuses to act without that journal entry. It backs up
`sshd_config`, writes the drop-in `sshd_config.d/01-devops-hardening.conf`, validates with
`sshd -t` and *reloads* sshd, so the open session survives.

```
$ sudo sshd -T | grep -Ei '^(port|passwordauth|kbdinteractive|pubkeyauth|permitrootlogin)'
port 22
permitrootlogin no
pubkeyauthentication yes
passwordauthentication no
kbdinteractiveauthentication no
$ ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password aaryan-rai@127.0.0.1 true
aaryan-rai@127.0.0.1: Permission denied (publickey).
journal: 01:21:24 Accepted publickey for aaryan-rai from 10.0.2.2   ← new key login from the Mac
         01:21:25 Connection closed by authenticating user aaryan-rai 10.0.2.2 [preauth]  ← password try
```

**HTTPS (honest status):** 443/tcp is allowed, but Nginx has no TLS listener or certificate.
`curl https://127.0.0.1/` gives `curl: (7) Failed to connect … port 443`. A trusted Let's
Encrypt certificate needs a public domain and Internet reachability, and a NAT-ed lab VM has
neither. A self-signed certificate was deliberately not presented as "working HTTPS".

**DNS, IP and ICMP verification:**

```
$ dig example.com A +noall +answer +stats
example.com.   216  IN  A  172.66.147.243
example.com.   216  IN  A  104.20.23.154
;; Query time: 26 msec   ;; SERVER: 127.0.0.53#53(127.0.0.53) (UDP)
$ dig -x 1.1.1.1 +short          →  one.one.one.one.
$ ping -c 3 10.0.2.2             →  3 received, 0% loss, rtt avg 0.474 ms
$ ping -c 3 1.1.1.1              →  3 received, 0% loss, rtt avg 10.0 ms, ttl=64
```

`10.0.2.15` and `10.0.2.2` are private RFC 1918 addresses, not routable on the Internet.
Outbound traffic is NAT-ed by VirtualBox and then by the home router to its public IP. Inbound
traffic needs port forwards (2222→22, 8080→80), so UFW must allow the guest ports. Note
`ttl=64` even for 1.1.1.1. VirtualBox NAT emulates ICMP from the host instead of routing it,
so ping proves only basic reachability. `curl` tests the actual service.

### 5.1 How an HTTP request travels to the app

1. **Application layer, DNS:** with a name like `app.example.com` the client would first ask its
   resolver (stub `127.0.0.53` → recursive resolver → root → `.com` → authoritative server) for
   the A record, cached for its TTL. Here the Mac uses an IP (`127.0.0.1:8080`), so no lookup is needed.
2. **Transport, TCP:** the Mac opens a TCP connection (SYN, SYN-ACK, ACK) from an ephemeral
   port to `127.0.0.1:8080`. HTTP/1.1 runs over TCP for reliable, ordered delivery.
3. **NAT:** VirtualBox owns host port 8080 and opens a new connection to `10.0.2.15:80`. The source
   becomes `10.0.2.2`.
4. **Network / link layers:** IP packets `10.0.2.2 → 10.0.2.15` are carried in Ethernet frames
   on the virtual NIC (ARP maps IP to MAC).
5. **Firewall:** netfilter/UFW sees a NEW TCP connection to port 80 and the `80/tcp ALLOW` rule matches.
6. **Nginx** accepts on `0.0.0.0:80`, parses `GET /health HTTP/1.1`, matches
   `location = /health`, and proxies to `127.0.0.1:8000`, adding `X-Forwarded-For: 10.0.2.2`.
7. **Gunicorn → Flask:** a worker calls the WSGI app, and ProxyFix restores the client IP from
   the header. Flask returns `200 OK` + JSON, which goes back through Nginx and NAT to the browser.

## 6. Monitoring and automation

**`health_check.sh`** checks disk (`df -P`), memory (`free -b`, used = total − available), CPU
**utilisation from two `/proc/stat` samples** (Δbusy/Δtotal over 2 s, not load average), and
`/health` both through Nginx **and** directly on the upstream, so it can say which layer failed.
Thresholds (default warn 80 %, crit 90 %) come from `monitor.env`, which is parsed and never
`source`d. Environment variables override them. Output is timestamped with exit codes
0 OK / 1 WARNING / 2 CRITICAL / 3 UNKNOWN. `devops-healthcheck.timer` runs it every 5 minutes
as `devopsapp`, and logrotate rotates the log weekly.

```
$ sudo -u devopsapp /opt/devops-webapp/scripts/health_check.sh            # normal
2026-12-21T01:21:04+0530 [OK      ] disk:/         usage 55% (warn 80%, crit 90%)
2026-12-21T01:21:04+0530 [OK      ] memory         usage 48.8% (1897 MiB of 3891 MiB, warn 80%, crit 90%)
2026-12-21T01:21:06+0530 [OK      ] cpu            utilisation 6.9% over 2s, 2 CPU(s) (warn 80%, crit 90%)
2026-12-21T01:21:06+0530 [OK      ] http:nginx     http://127.0.0.1/health HTTP 200 in 0.007257s
2026-12-21T01:21:06+0530 [OK      ] http:upstream  http://127.0.0.1:8000/health HTTP 200 in 0.001003s
2026-12-21T01:21:06+0530 [OK      ] summary        overall status OK (exit 0)
$ sudo -u devopsapp env DISK_WARN=10 MEM_WARN=5 …/health_check.sh        # forced thresholds
2026-12-21T01:21:06+0530 [WARNING ] disk:/   usage 55% (warn 10%, crit 90%)
2026-12-21T01:21:08+0530 [WARNING ] summary  overall status WARNING (exit 1)
(app stopped, troubleshooting lab)
2026-12-21T01:20:27+0530 [CRITICAL] http:nginx  http://127.0.0.1/health returned HTTP 502 …
2026-12-21T01:20:27+0530 [INFO    ] diagnosis   app/Gunicorn is down or unhealthy: systemctl status …
(timer, first scheduled run)
Dec 21 01:25:06 health_check.sh[16779]: … [OK      ] summary  overall status OK (exit 0)
Dec 21 01:25:06 systemd[1]: Finished devops-healthcheck.service - devops-webapp resource and /health check.
```

**`setup.sh`** validates the OS and privileges, installs only missing packages, creates the user
and directories, deploys the code into a virtualenv (pip only runs when `requirements.txt`
changes), preserves an existing `app.env`, installs and validates the systemd units
(`systemd-analyze verify`) and the Nginx site (`nginx -t`, automatic restore on failure),
configures UFW, and verifies the result end-to-end. It supports `--dry-run`, logs every
run, and reports the failing line on error. On the first real run it finished with
`Through Nginx http://127.0.0.1/health -> HTTP 200`. The second run printed
`All required packages already installed`, `Preserving existing /etc/devops-webapp/app.env`,
`unchanged:` for every file and `Skipping adding existing rule` for UFW. Reviewing that output
showed one unnecessary service restart, caused by a directory-timestamp change from `.pyc`
compilation. That was fixed (commit `a75b254`). The fourth run then reported `Application files unchanged`
and `devops-webapp.service already running with current code`, so the service was not restarted.

## 7. Git workflow

The repository has 20+ commits in Conventional-Commit style, and `.gitignore` excludes
virtualenvs, caches, logs, `*.env` and keys. Commits use the GitHub no-reply e-mail.
`feature/health-endpoint` and `feature/system-monitor` were branched from the same commit, tested
together in a temporary worktree (pytest: **11 passed**), and merged on GitHub through
**PR #1** (`c390e69`) and **PR #2** (`bb4fff3`). For a planned conflict, two branches
rewrote the same README line:

```
$ git merge --no-ff docs/verify-monitoring
Auto-merging README.md
CONFLICT (content): Merge conflict in README.md
Automatic merge failed; fix conflicts and then commit the result.
$ git status --short
UU README.md
```

Both changes were wanted, so both subsections were kept, the markers removed and a missing code
fence restored. Then `git add` and `git commit` finished the merge (`345227f`). The release is
tagged with the annotated tag `v1.0`.

## 8. Troubleshooting

**Exercise 1: service stopped.** After `systemctl stop devops-webapp`, `curl` returned
`HTTP/1.1 502 Bad Gateway` from Nginx. Diagnosis went layer by layer: `curl :8000` →
`Couldn't connect`, `ss` showed nothing on 8000, `systemctl status` showed `inactive (dead)`
with exit status 0 (a deliberate stop, not a crash), and the Nginx error log showed
`connect() failed (111: Connection refused) while connecting to upstream`. **Root cause:** no
process was listening on the upstream port. **Fix:** `systemctl start`, then verify `ss`,
`curl` (200) and the monitor (OK). A follow-up `systemctl kill --signal=SIGKILL` showed
`Restart=on-failure` at work: `NRestarts=0 → 1`, back in 3 s with no human action.

**Exercise 2: broken Nginx config.** After a backup with checksum, the `;` after `proxy_pass` was
deleted. `nginx -t` reported
`invalid number of arguments in "proxy_pass" directive in /etc/nginx/sites-enabled/devops-webapp:27`.
`systemctl reload nginx` failed, **but the site kept serving HTTP 200 with the old config**.
A restart was deliberately avoided because it would have caused an outage. **Fix:** restore the
backup (identical checksum), `nginx -t` OK, reload, HTTP 200. The full write-up is in
`docs/troubleshooting.md`.

**Lessons:** a 502 points behind the proxy. Logs give the reason (`errno 111`, `file:line`).
Always validate (`nginx -t`, `sshd -t`) before reloading. Back up before changing and verify
after.

## 9. Conclusion

The app runs as a supervised, sandboxed, least-privilege service behind Nginx. The host has a
firewall and key-only SSH. Monitoring has thresholds and timestamps, and a re-runnable setup
script can rebuild the server. Everything is version-controlled with feature branches, PRs, a
resolved conflict and a `v1.0` tag. Next steps on a real server: a domain with Let's Encrypt
TLS, CI running the tests on every PR, alerting on CRITICAL results, and centralised logging.
