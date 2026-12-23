# Troubleshooting Write-up

Method used for every incident: **observe the symptom → test layer by layer (client → Nginx →
upstream → process → logs) → identify the root cause → apply the smallest fix → verify every
layer → document.**

All exercises ran on the disposable lab VM on **2026-12-21 at 01:20 IST** via
`sudo ./scripts/troubleshoot_lab.sh`. That script records every command with its real output in
[`evidence/troubleshooting-lab.txt`](evidence/troubleshooting-lab.txt), and a trap restores the
service and Nginx config even if it is interrupted. SSH and the firewall were never touched.
The excerpts below are copied from that file (long lines shortened with `…`).

---

## Exercise 1: Application service stopped (upstream failure)

### Break
```
$ systemctl stop devops-webapp
[exit 0]
```

### Symptom
Nginx is still running, but every request fails with **502 Bad Gateway**:
```
$ curl -sS -i http://127.0.0.1/health
HTTP/1.1 502 Bad Gateway
Server: nginx
Content-Type: text/html
…
<center><h1>502 Bad Gateway</h1></center>
```

### Diagnosis (layer by layer)

1. **Is the upstream answering?** No. Nothing accepts connections on port 8000:
   ```
   $ curl -sS http://127.0.0.1:8000/health
   curl: (7) Failed to connect to 127.0.0.1 port 8000 after 0 ms: Couldn't connect to server
   ```
2. **What is listening?** Nginx on :80 only; no Gunicorn socket on 127.0.0.1:8000:
   ```
   $ ss -tlnp | grep -E ':(80|8000)\b'
   LISTEN 0  511  0.0.0.0:80  0.0.0.0:*  users:(("nginx",pid=14438,fd=5),…)
   LISTEN 0  511     [::]:80     [::]:*  users:(("nginx",pid=14438,fd=6),…)
   ```
3. **What does systemd say?** The service is `inactive (dead)` and exited cleanly (status 0),
   so this was a deliberate stop, not a crash:
   ```
   $ systemctl status devops-webapp --no-pager -n 5
   ○ devops-webapp.service - DevOps demo web app (Flask served by Gunicorn)
        Active: inactive (dead) since Mon 2026-12-21 01:20:25 IST; 65ms ago
      Main PID: 14013 (code=exited, status=0/SUCCESS)
   … gunicorn[14013]: [INFO] Shutting down: Master
   … systemd[1]: Stopped devops-webapp.service - DevOps demo web app (Flask served by Gunicorn).
   ```
4. **What does Nginx log?** The exact reason for the 502:
   ```
   $ tail -n 3 /var/log/nginx/devops-webapp.error.log
   2026/12/21 01:20:25 [error] 14437#14437: *15 connect() failed (111: Connection refused) while
   connecting to upstream, client: 127.0.0.1, server: _, request: "GET /health HTTP/1.1",
   upstream: "http://127.0.0.1:8000/health", host: "127.0.0.1"
   ```
5. **What does the application journal show?** Healthy requests, then a clean shutdown on SIGTERM:
   ```
   $ journalctl -u devops-webapp --since '2026-12-21 01:20:25' --no-pager
   … gunicorn[14013]: [INFO] Handling signal: term
   … gunicorn[14013]: [INFO] Shutting down: Master
   … systemd[1]: devops-webapp.service: Deactivated successfully.
   ```
6. **The monitoring script independently finds the same thing** and names the failing layer:
   ```
   [CRITICAL] http:nginx     http://127.0.0.1/health returned HTTP 502 in 0.000471s: <html>…
   [CRITICAL] http:upstream  http://127.0.0.1:8000/health unreachable (curl exit 7: …)
   [INFO    ] diagnosis      app/Gunicorn is down or unhealthy: systemctl status devops-webapp; …
   [CRITICAL] summary        overall status CRITICAL (exit 2)
   ```

### Root cause
No process was listening on `127.0.0.1:8000`, so Nginx's TCP `connect()` to the upstream was
refused (errno 111, `ECONNREFUSED`), and Nginx turned that into **502 Bad Gateway**. A 502
means "the proxy works, its upstream does not". A 504 would instead mean the upstream accepted
the connection but answered too slowly.

### Fix and verification
```
$ systemctl start devops-webapp
$ systemctl is-active devops-webapp
active
$ ss -tlnp | grep -E ':(80|8000)\b'
LISTEN 0  2048  127.0.0.1:8000  0.0.0.0:*  users:(("gunicorn",pid=15776,fd=5),…)
$ curl -sS -i http://127.0.0.1/health
HTTP/1.1 200 OK
… {"checks":{"application":"ok",…},"status":"ok","uptime_seconds":0.4,"version":"1.0.0"}
$ runuser -u devopsapp -- /opt/devops-webapp/scripts/health_check.sh -c /etc/devops-webapp/monitor.env
… [OK      ] summary        overall status OK (exit 0)
```

### Extension: automatic recovery after a crash
`Restart=on-failure` does not restart after a deliberate `systemctl stop` (correct behaviour),
but it does after a crash. Simulated with SIGKILL:
```
$ systemctl show devops-webapp -p MainPID -p NRestarts
MainPID=15771
NRestarts=0
$ systemctl kill --signal=SIGKILL devops-webapp
$ systemctl show devops-webapp -p MainPID -p NRestarts
MainPID=15846
NRestarts=1
… systemd[1]: devops-webapp.service: Main process exited, code=killed, status=9/KILL
… systemd[1]: devops-webapp.service: Scheduled restart job, restart counter is at 1.
… systemd[1]: Started devops-webapp.service - DevOps demo web app (Flask served by Gunicorn).
$ curl -sS -o /dev/null -w 'HTTP %{http_code}\n' http://127.0.0.1/health
HTTP 200
```
systemd restarted the service after `RestartSec=3` (01:20:30 kill → 01:20:33 started) without
any human action.

---

## Exercise 2: Invalid Nginx configuration

### Safety first
A known-good copy was saved and checksummed before anything was changed:
```
$ cp -p /etc/nginx/sites-available/devops-webapp /var/backups/devops-webapp/nginx-site.20261221-012035.conf
5622556ab22e08bc…c17c  /etc/nginx/sites-available/devops-webapp
5622556ab22e08bc…c17c  /var/backups/devops-webapp/nginx-site.20261221-012035.conf
```

### Break
A classic typo: the semicolon after `proxy_pass` was deleted.
```
$ diff -u /var/backups/devops-webapp/nginx-site.20261221-012035.conf /etc/nginx/sites-available/devops-webapp
@@ -23,7 +23,7 @@
     location / {
-        proxy_pass http://devops_webapp;
+        proxy_pass http://devops_webapp
         proxy_http_version 1.1;
```

### Symptom and diagnosis
`nginx -t` pinpoints the file, line number and directive:
```
$ nginx -t
2026/12/21 01:20:35 [emerg] 15865#15865: invalid number of arguments in "proxy_pass" directive
in /etc/nginx/sites-enabled/devops-webapp:27
nginx: configuration file /etc/nginx/nginx.conf test failed
[exit 1]
```
Without the semicolon, Nginx reads `proxy_pass http://devops_webapp proxy_http_version 1.1;`
as one directive with three arguments, which is why it says "invalid number of arguments".

A reload attempt is **refused**, and the running Nginx keeps serving the last good config:
```
$ systemctl reload nginx
Job for nginx.service failed.
$ systemctl is-active nginx
active
$ curl -sS -o /dev/null -w 'site still served: HTTP %{http_code}\n' http://127.0.0.1/health
site still served: HTTP 200
$ journalctl -u nginx --since '2026-12-21 01:20:35' --no-pager
… nginx[15868]: … [emerg] … invalid number of arguments in "proxy_pass" directive in /etc/nginx/sites-enabled/devops-webapp:27
… systemd[1]: nginx.service: Control process exited, code=exited, status=1/FAILURE
… systemd[1]: Reload failed for nginx.service - A high performance web server and a reverse proxy server.
```
A `systemctl restart nginx` was deliberately **not** run. Stopping Nginx and failing to start
with the broken config would have taken the site down. This is why `nginx -t` always comes first.

### Root cause
Syntax error (missing `;`) at line 27 of the site configuration.

### Fix and verification
```
$ cp -p /var/backups/devops-webapp/nginx-site.20261221-012035.conf /etc/nginx/sites-available/devops-webapp
5622556ab22e08bc…c17c  /etc/nginx/sites-available/devops-webapp      ← identical to the backup
$ nginx -t
nginx: configuration file /etc/nginx/nginx.conf test is successful
$ systemctl reload nginx
[exit 0]
$ curl -sS -i http://127.0.0.1/health
HTTP/1.1 200 OK
```

---

## Incident 3 (found during the work): setup.sh restarted the service on an unchanged re-run

Not a staged exercise; a real defect found by reading the evidence.

* **Symptom:** the second `setup.sh` run (`evidence/setup-run-2.txt`) reported
  `Application files updated: .d..t...... ./` and `(Re)starting devops-webapp.service`
  although no file had changed.
* **Diagnosis:** rsync's itemised output `.d..t......` means "directory, timestamp differs
  only". The first run compiled `.pyc` files into `/opt/devops-webapp/app/__pycache__`, which
  updates the directory's mtime, so on the next run rsync reset it and the script treated that
  as a code change.
* **Fix** (commit `100dbc5`): ignore pure directory-timestamp lines when deciding whether code
  changed (real rsync errors are still fatal), and only set UFW default policies when they differ.
* **Verification:** `evidence/setup-run-3.txt` deployed the fixed Nginx config (backup made,
  `nginx -t` passed). It also restarted the app once, correctly: a test had changed the
  timestamp of `app/wsgi.py` (`>f..t...... wsgi.py`, a real file change). The next run,
  `evidence/setup-run-4.txt`, shows the fixed behaviour: `Application files unchanged`,
  `devops-webapp.service already running with current code`, every file `unchanged`,
  `UFW defaults already deny incoming / allow outgoing`, and all checks still pass. The service
  kept its start time (`ActiveEnterTimestamp=01:29:19`) across that run.

The same review found Nginx adding a second `Cache-Control: no-store` header on `/health`
(the app already sends one). It was removed in the same commit.

---

## Lessons learned

1. **Read the status code as a layer indicator:** a 502 from Nginx means look *behind* the
   proxy (`ss`, `systemctl status`, journal), not at Nginx itself.
2. **Logs give the reason, not just the symptom:** `connect() failed (111: Connection refused)`
   and `invalid number of arguments … :27` each point straight at the cause.
3. **Validate before you apply:** `nginx -t` (and `sshd -t`, `systemd-analyze verify`) before
   reload. A failed reload is harmless; a failed restart is an outage.
4. **Back up before you change, and verify after:** the checksum proves the restore is exact.
5. **Supervision matters:** systemd's `Restart=on-failure` turned a crash into a ~3-second blip.
6. **Monitoring must locate the failure:** checking `/health` both through Nginx and on the
   upstream let the script say *which* component failed.
