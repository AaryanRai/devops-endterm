# Viva Preparation

Legend: **[IMPL]** = implemented in this project (be ready to demo) · **[CONCEPT]** = studied
concept, *not* implemented here. Never claim a [CONCEPT] item is part of the deployment.

| Implemented [IMPL] | Concept only [CONCEPT] |
|---|---|
| Flask app, Gunicorn, systemd unit + timer, Nginx reverse proxy, UFW, SSH key-only auth, dedicated service user, env-file config, Bash monitoring, idempotent setup.sh, Git branches/PRs/conflict/tag, pytest | CI/CD pipelines, Docker/containers, Kubernetes, Terraform/IaC tools, Ansible, TLS certificate (no domain), load balancing across servers, Prometheus/Grafana, cloud hosting |

---

## 1. Two-minute project pitch (memorise)

"I deployed a Flask app on Ubuntu Server 24.04 in VirtualBox. The app runs under Gunicorn as a
systemd service using a dedicated non-login user, `devopsapp`. Gunicorn only listens on
127.0.0.1:8000, and Nginx on port 80 is the reverse proxy, so Nginx is the only public entry
point. Configuration is in `/etc/devops-webapp/app.env`, which is root-only and loaded by systemd.
UFW allows only SSH, HTTP and HTTPS, and SSH is key-only after I verified key login. A Bash
script checks disk, memory, real CPU utilisation from /proc/stat and the /health endpoint on
a 5-minute systemd timer, with thresholds and exit codes. `setup.sh` rebuilds the whole
server idempotently, and the work is in GitHub with feature branches, pull requests, a
resolved merge conflict and a v1.0 tag. I also broke the service and the Nginx config
on purpose, and documented how I diagnosed and fixed each one."

## 2. Live demo script (5 minutes)

```bash
systemctl status devops-webapp nginx --no-pager     # running, enabled, PID, user
curl -i http://127.0.0.1/health                     # 200 + JSON via Nginx
sudo ss -tlnp | grep -E ':(22|80|8000)\b'           # 8000 only on loopback
sudo ufw status verbose                              # deny incoming, 22/80/443
sudo sshd -T | grep -i passwordauthentication       # no
ls -l /etc/devops-webapp/ ; id devopsapp            # 0600 root, nologin user
sudo -u devopsapp /opt/devops-webapp/scripts/health_check.sh
sudo systemctl stop devops-webapp; curl -i http://127.0.0.1/health   # 502
sudo tail -n2 /var/log/nginx/devops-webapp.error.log                  # connection refused
sudo systemctl start devops-webapp; curl -s http://127.0.0.1/health   # back
git log --oneline --graph --all | head -25 ; git tag -n
```
On the Mac: `http://127.0.0.1:8080/` in the browser.

---

## 3. DevOps fundamentals

**Q: What is DevOps?**
A culture and set of practices that bring development and operations together to deliver
software quickly and reliably, using automation, version control, monitoring, short feedback
loops and shared responsibility. It is not a single tool.

**Q: Which DevOps practices does your project show?** [IMPL]
Infrastructure setup as code (`setup.sh`, versioned configs), version control with branches
and PRs, automated testing (pytest), configuration separated from code, monitoring with
alerts (thresholds/exit codes), documented incident handling (troubleshooting), least
privilege security.

**Q: What is the SDLC and where does DevOps fit?**
Plan → analyse → design → implement → test → deploy → operate/maintain. DevOps automates and
connects the later stages (build, test, release, deploy, operate, monitor) and feeds
monitoring results back into planning, in a loop.

**Q: What is CI/CD?** [CONCEPT]
*Continuous Integration*: every change is merged frequently and automatically built and tested
(e.g. GitHub Actions running pytest on each PR). *Continuous Delivery*: every change that
passes is releasable; *Continuous Deployment*: it is deployed automatically. **Not
implemented here.** Tests are run manually before merging. Next step: a GitHub Actions
workflow running `pytest` and `bash -n` on every PR.

**Q: What is idempotency and why does setup.sh need it?** [IMPL]
Running the same operation many times gives the same end state as running it once.
`setup.sh` checks before acting: packages installed only if missing, `useradd` only if the
user does not exist, files installed only if content differs (`cmp`), pip only when the
requirements hash changes, `app.env` never overwritten, service restarted only on change, UFW
rules skip if they exist. The second run reports "unchanged" and changes nothing.

**Q: What is Infrastructure as Code?** [CONCEPT, partly IMPL]
Defining infrastructure in version-controlled, reproducible files. My Bash `setup.sh` plus
versioned unit/Nginx files is a simple form; tools like Terraform (provisioning) or Ansible
(configuration) are declarative alternatives that I did not use.

## 4. Linux, shell, users and permissions

**Q: Why a dedicated service user?** [IMPL]
Least privilege: if the app is compromised, the attacker gets only `devopsapp`'s
rights: no shell (`/usr/sbin/nologin`), no password, no sudo, no write access to the code.
A `--system` user also gets a UID below 1000 and no home directory.

**Q: Explain `0750 root:devopsapp` on /opt/devops-webapp.** [IMPL]
Owner root: rwx; group devopsapp: r-x (read/enter); others: nothing. The service can read and
execute its code but cannot change it; other local users cannot even list it.

**Q: Read the permission string `-rw-r-----`.**
Regular file; owner read/write; group read; others none = octal 640. r=4, w=2, x=1.

**Q: What is the setgid bit on /var/log/devops-webapp (2750)?** [IMPL]
On a directory, new files inherit the directory's group (`adm`), so administrators in `adm`
can read the logs while only `devopsapp` writes them.

**Q: What does `umask 0027` do?**
Removes write for group and all permissions for others from newly created files: files become
640, directories 750.

**Q: Why is app.env `root:root 0600` if the app needs the variables?** [IMPL]
systemd (PID 1, root) reads `EnvironmentFile=` *before* starting the process as
`devopsapp` and passes the values as environment variables. The app never reads the file.

**Q: sudo vs su?**
`sudo` runs one command as another user (default root) according to `/etc/sudoers`, logs it
and asks for *your* password; `su` switches user and asks for *the target's* password.

**Q: Useful commands you used.**
`id`, `getent passwd`, `ls -la`, `namei -l`, `stat`, `chmod`, `chown`, `install -d -o -g -m`,
`systemctl`, `journalctl`, `ss`, `ip`, `curl`, `dig`, `ping`, `ufw`, `df`, `free`, `rsync`, `sha256sum`.

## 5. Bash scripting

**Q: What does `set -Eeuo pipefail` do?** [IMPL, setup.sh]
`-e` exit on an unhandled error; `-u` error on unset variables; `-o pipefail` a pipeline fails if
any command in it fails; `-E` makes the ERR trap work inside functions. `trap 'on_error $LINENO' ERR`
prints the failing line and command.

**Q: Why does health_check.sh *not* use `set -e`?** [IMPL]
A failing check (e.g. curl cannot connect) is a result to report, not a reason to stop; all
checks must run and be logged, then the worst status decides the exit code.

**Q: How do you measure CPU utilisation?** [IMPL]
Read the aggregate `cpu` line of `/proc/stat` (jiffies in user, nice, system, idle, iowait,
irq, softirq, steal) twice, N seconds apart. `usage = (Δtotal − Δidle) / Δtotal × 100`, where
idle = idle + iowait. Load average is different: it is the run-queue length (including
I/O-blocked tasks), not a percentage of CPU time.

**Q: How is memory usage calculated?** [IMPL]
`(total − available) / total` from `free -b`. "available" includes reclaimable page cache;
using "free" would wrongly show Linux as almost full because it uses spare RAM for cache.

**Q: Exit codes of your monitor?** [IMPL]
0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN (Nagios convention), so other tools can act on it.
The systemd service treats 1 as success (`SuccessExitStatus=1`) so warnings do not mark the
unit failed, but CRITICAL does (visible in `systemctl --failed`).

**Q: Why parse monitor.env instead of `source`-ing it?** [IMPL]
`source` executes the file as code. Parsing `KEY=VALUE` lines with a whitelist of keys avoids
code injection and catches typos (unknown keys are warned about).

**Q: What is `flock` used for?** [IMPL]
Prevents two health checks from running at the same time (e.g. a manual run during a timer run).

## 6. systemd

**Q: What is systemd?**
The init system (PID 1) and service manager on Ubuntu. It starts services in dependency order,
supervises and restarts them, captures their output in journald, and provides timers, sockets
and sandboxing.

**Q: Walk through your unit file.** [IMPL]
`[Unit]` description, `After/Wants=network-online.target`, start-limit 5 in 60 s.
`[Service]` `Type=exec`, `User/Group=devopsapp`, `WorkingDirectory`, `EnvironmentFile`,
`ExecStart` Gunicorn with its config, `ExecReload` sends HUP, `Restart=on-failure`,
`RestartSec=3`, sandboxing options. `[Install] WantedBy=multi-user.target` lets `systemctl enable` start it at boot.

**Q: `enable` vs `start`?**
`start` runs it now; `enable` creates the symlink so it starts at boot. `enable --now` does both.

**Q: `Restart=on-failure` vs `always`?** [IMPL]
on-failure restarts after a non-zero exit, a crash signal or a watchdog timeout, but not after a
clean `systemctl stop`. I demonstrated it with `systemctl kill --signal=SIGKILL`: NRestarts
increased and the app came back.

**Q: How do you see logs?** `journalctl -u devops-webapp -n 50`, `-f` to follow, `--since "10 min ago"`.

**Q: Why a systemd timer instead of cron?** [IMPL]
Output goes to journald, `Persistent=true` catches up missed runs after downtime, the job can
be sandboxed and run as a specific user, and `systemctl list-timers` shows the last/next run.

**Q: What does `systemd-analyze verify` / `security` do?** [IMPL]
`verify` checks unit syntax and references; `security` scores sandboxing exposure.

## 7. Nginx, reverse proxy, Gunicorn, Flask

**Q: What is a reverse proxy and why use one?** [IMPL]
A server that receives client requests and forwards them to backend servers. Benefits: single
hardened public entry point; app server stays on loopback; buffering of slow clients; TLS
termination, caching, compression, rate limiting and load balancing in one place; static files.

**Q: Forward vs reverse proxy?**
A forward proxy acts for *clients* (e.g. a corporate proxy to the Internet); a reverse proxy
acts for *servers*.

**Q: Explain your proxy headers.** [IMPL]
`Host` passes the original host; `X-Real-IP` the client IP Nginx saw; `X-Forwarded-For` appends
it to the chain; `X-Forwarded-Proto` http/https. Without them the app would see every request
coming from 127.0.0.1. Flask's ProxyFix (trusting exactly 1 proxy) applies them.

**Q: Why not run Flask's built-in server in production?**
It is single-process and for development only. It lacks robustness, performance and security
hardening. Gunicorn is a production WSGI server with a pre-fork worker model.

**Q: What is WSGI?**
Python's standard interface between web servers and applications (`app(environ,
start_response)`). Gunicorn is the server side; Flask is the application side.

**Q: How many Gunicorn workers?** [IMPL]
2 (configurable). Rule of thumb: `2 × cores + 1` for CPU-bound sync workers; the VM has
2 vCPUs and little traffic, so 2 is enough.

**Q: What does 502 vs 504 mean?**
502 Bad Gateway: Nginx could not get a valid response from the upstream (e.g. connection
refused because Gunicorn is down; this is what I demonstrated). 504 Gateway Timeout: the
upstream accepted the connection but did not answer in time (`proxy_read_timeout`).

**Q: Why `nginx -t` before reload?** [IMPL]
It validates syntax and references. A reload with a broken config is refused and the old
config keeps serving, but a *restart* would fail and take the site down.

## 8. Networking

**Q: OSI vs TCP/IP model.**
OSI 7 layers: Physical, Data link, Network, Transport, Session, Presentation, Application.
TCP/IP 4 layers: Link (OSI 1–2), Internet (3), Transport (4), Application (5–7).

**Q: TCP vs UDP.**
TCP: connection-oriented (3-way handshake), reliable, ordered, flow/congestion control, used
by HTTP/1.1, SSH. UDP: connectionless, no delivery guarantees, low overhead, used by DNS
queries, video, games, QUIC/HTTP3.

**Q: What is a port?** A 16-bit number that identifies a process endpoint on a host; IP picks
the host, the port picks the service. Ports below 1024 need root to bind.

**Q: Private vs public IP; what is NAT?** [IMPL context]
Private (10/8, 172.16/12, 192.168/16) addresses are not routable on the Internet. NAT rewrites
addresses so private hosts can share a public one. My VM is `10.0.2.15` behind VirtualBox
NAT (gateway `10.0.2.2`), and the Mac reaches it through port forwards 2222→22 and 8080→80.

**Q: Why does UFW allow 22, not 2222?** [IMPL]
2222 exists only on the Mac (VirtualBox listener). The packet arriving in the guest is
addressed to port 22, and the guest firewall sees only that.

**Q: How does DNS resolution work?**
Stub resolver (127.0.0.53) → recursive resolver → root → TLD → authoritative server → A/AAAA
answer cached for its TTL. `dig` shows the question, answer, TTL, server and query time.

**Q: What can ping tell you, and what can it not?**
Layer-3 reachability and latency via ICMP echo. It cannot test TCP services, and ICMP is often
blocked; VirtualBox NAT emulates ICMP, so results are not like a real router's.

**Q: What does `ss -tlnp` show?** [IMPL]
Listening TCP sockets, numeric, with process. I use it to prove Gunicorn is on
`127.0.0.1:8000` and Nginx on `0.0.0.0:80`.

**Q: HTTP vs HTTPS? Does your project have HTTPS?**
HTTPS is HTTP over TLS (encryption, integrity, authentication by certificate). **Port 443 is
allowed in UFW but no certificate is configured.** A trusted certificate needs a public
domain and reachability for Let's Encrypt; a NAT-ed lab VM has neither. I chose not to create a
self-signed certificate and call it HTTPS.

**Q: Describe an HTTP request/response.**
Request line `GET /health HTTP/1.1`, headers (`Host`, `User-Agent`…), optional body.
Response: status line `HTTP/1.1 200 OK`, headers (`Content-Type: application/json`…), body.
Status classes: 2xx success, 3xx redirect, 4xx client error, 5xx server error.

## 9. SSH and firewall security

**Q: How does SSH key authentication work?**
The client holds a private key; the server has the public key in `~/.ssh/authorized_keys`.
The server sends a challenge tied to the session; the client signs it with the private key;
the server verifies it with the public key. The private key never leaves the client.

**Q: How did you disable password login safely?** [IMPL]
(1) `ssh-copy-id` from the Mac; (2) logged in with the key in a *new* session; (3)
`harden_ssh.sh --apply` refuses unless the journal contains `Accepted publickey for <user>`;
(4) backs up sshd_config, writes a `sshd_config.d/01-…` drop-in, validates with `sshd -t`,
and runs `systemctl reload ssh` (existing sessions survive); (5) verified a new key login
and that a password-only attempt gets `Permission denied (publickey)`. Rollback is available.

**Q: Why the `01-` prefix?** sshd uses the *first* value it reads for most options; the drop-ins
are included at the top of `sshd_config` in lexical order, so `01-` wins over e.g. `50-cloud-init.conf`.

**Q: What does `ufw default deny incoming` mean?** All new inbound connections are dropped
unless a rule allows them; outbound and established/related traffic is allowed.

**Q: How do you avoid locking yourself out?** Allow SSH before enabling UFW, never `ufw reset`
remotely, keep a session open while changing SSH, test with a second session, have console
access (VirtualBox window) as a fallback.

## 10. Monitoring and logging

**Q: What do you monitor and why those four?** [IMPL]
Disk (a full disk breaks logs, databases and updates), memory (OOM killer), CPU (saturation =
latency), and `/health` (user-visible availability, through Nginx *and* directly on the
upstream to locate the failing layer).

**Q: Where are the logs?**
App + Gunicorn: journald (`journalctl -u devops-webapp`). Nginx:
`/var/log/nginx/devops-webapp.{access,error}.log`. Monitor: `/var/log/devops-webapp/health_check.log`
(rotated weekly by logrotate) and the journal of `devops-healthcheck.service`. Setup: `/var/log/devops-webapp/setup.log`.

**Q: How would you extend monitoring?** [CONCEPT]
Send alerts (email/Slack) on CRITICAL, export metrics to Prometheus with Grafana dashboards,
uptime checks from outside the network, centralised logs.

## 11. Git and GitHub

**Q: Why Git?** Distributed version control: history, collaboration, branching, review,
rollback, reproducibility.

**Q: Your branching strategy?** [IMPL]
`main` is always deployable. Each feature on its own branch (`feature/health-endpoint`,
`feature/system-monitor`), tested, pushed, merged via a pull request. Release tagged `v1.0`.

**Q: What is a pull request?** A request to merge a branch, with a diff, description and
discussion/review on GitHub before the merge.

**Q: Merge vs rebase?** Merge preserves history and adds a merge commit; rebase rewrites the
branch's commits on top of the target for a linear history. Never rebase shared/pushed branches.

**Q: How does a merge conflict happen and how did you resolve it?** [IMPL]
Two branches changed the same lines of the same file. Git inserts `<<<<<<<`, `=======`,
`>>>>>>>` markers. I opened the file, combined both versions into the correct text, removed
the markers, `git add`, and `git commit` completed the merge. Details in `docs/git-workflow.md`.

**Q: What is a tag?** A named pointer to a commit; an *annotated* tag (`git tag -a v1.0 -m`)
also stores author, date and message, and is used for releases.

**Q: What's in your .gitignore and why?** venvs, `__pycache__`, logs, `*.env`/`app.env`, keys,
editor files, so no secrets or generated files are committed.

**Q: `git fetch` vs `git pull`?** fetch downloads remote changes without changing your branch;
pull = fetch + merge (or rebase).

## 12. Scenario questions

**S1. The site shows 502 Bad Gateway. What do you do?** [IMPL, exercise 1]
Nginx works, the upstream doesn't. `systemctl status devops-webapp` → inactive/failed;
`ss -tlnp | grep 8000` → nothing; Nginx error log → `connect() failed (111: Connection
refused) while connecting to upstream`; `journalctl -u devops-webapp` for the reason (bad
config, import error, port in use). Fix the cause, `systemctl start`, verify with curl and
health_check.sh.

**S2. You edited the Nginx config and the reload failed.** [IMPL, exercise 2]
`sudo nginx -t` shows file, line and directive; the running Nginx still serves the old config.
Fix or restore the backup, `nginx -t` again, then reload. Never restart before the test passes.

**S3. The site works on the VM but not from the Mac.**
Check the layers from the outside in: VirtualBox port forward (8080→80)? `sudo ufw status`
allows 80? Nginx listening on `0.0.0.0:80` (not only 127.0.0.1)? Try `curl` from the guest
first, then from the Mac.

**S4. Disk usage alert at 92 %.**
`df -h`, `du -xh / --max-depth=1 | sort -h`, `journalctl --disk-usage`, clean apt cache
(`apt clean`), vacuum the journal (`journalctl --vacuum-size=200M`), rotate logs, then grow the disk.

**S5. The service keeps restarting.**
`systemctl status` shows `activating (auto-restart)`; `journalctl -u devops-webapp -n 100`
shows the Python traceback/Gunicorn error; after 5 failures in 60 s the start limit stops
the loop. Fix, then `systemctl reset-failed devops-webapp && systemctl start devops-webapp`.

**S6. After disabling passwords you can't log in.**
Use the session you kept open (or the VirtualBox console): `sudo ./scripts/harden_ssh.sh
--rollback`, check `~/.ssh` is 700 and `authorized_keys` is 600 and owned by you,
`journalctl -u ssh` for the reason.

**S7. Someone committed app.env with a secret.**
Rotate the secret immediately (it is compromised), remove the file (`git rm --cached`), add
to `.gitignore`, and rewrite history (`git filter-repo`) if needed. Rotation is what matters.

**S8. A teammate needs to rebuild the server.**
Fresh Ubuntu 24.04 → `git clone` → `sudo ./scripts/setup.sh` → set port forwards → install
their key and run `harden_ssh.sh`. Running setup again is safe.

**S9. How would you deploy a new version with minimal downtime?**
`git pull && sudo ./scripts/setup.sh`: it rsyncs code and restarts only on change. For zero
downtime: `systemctl reload devops-webapp` (Gunicorn HUP replaces workers gracefully), or
in production blue/green behind the load balancer [CONCEPT].

**S10. `/health` returns 503 but the service is running.**
Maintenance mode: `/etc/devops-webapp/maintenance` exists (check `"maintenance_mode": "on"` in
the JSON). Remove the file when maintenance is over.

## 13. Quick-fire definitions

| Term | One-liner |
|---|---|
| Daemon | background process, often managed by systemd |
| PID 1 | first process (systemd); parent of orphaned processes |
| Environment variable | key/value passed to a process at start |
| Virtualenv | isolated Python package directory per project |
| Upstream | the backend server Nginx forwards to |
| Health check | endpoint/probe that reports if a service is usable |
| Idempotent | repeating gives the same result |
| Least privilege | grant only the rights required |
| Port forwarding | NAT rule mapping host:port to guest:port |
| TTL (DNS) | seconds a record may be cached |
| Ephemeral port | random high client-side port of a TCP connection |
| Fast-forward merge | moving the branch pointer, no merge commit |
| Annotated tag | tag object with message, author, date |
