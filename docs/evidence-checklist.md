# Evidence Checklist

Text evidence is generated from real commands. Screenshots must be taken manually.
Nothing in `docs/evidence/` is fabricated or edited by hand; secrets are never printed.

## A. Automatically captured text evidence

| # | File | Produced by | Proves |
|---|---|---|---|
| 1 | `docs/evidence/01-system.txt` | `sudo ./scripts/collect_evidence.sh` | OS, kernel, arch, resources |
| 2 | `docs/evidence/02-users-permissions.txt` | same | `devopsapp` nologin system user, no sudo, file modes, app.env not readable by the service, code not writable |
| 3 | `docs/evidence/03-services.txt` | same | service active/enabled, runs as devopsapp, Restart policy, unit verified, security score |
| 4 | `docs/evidence/04-nginx.txt` | same | `nginx -t`, `/` and `/health` via Nginx (200), JSON 404, upstream on loopback, HTTPS status |
| 5 | `docs/evidence/05-network.txt` | same | `ip`, `ss -tlnp`, `dig`, `ping`, resolver |
| 6 | `docs/evidence/06-firewall.txt` | same | UFW default deny, 22/80/443 allowed |
| 7 | `docs/evidence/07-ssh.txt` | same | sshd effective settings, key fingerprint, `Accepted publickey`, password attempt refused |
| 8 | `docs/evidence/08-monitoring.txt` | same | OK run, forced WARNING run, CRITICAL (app failure) run, timer schedule, log file |
| 9 | `docs/evidence/09-setup.txt` | same | two setup.sh runs; second run shows "unchanged"/"Preserving" (idempotent) |
| 10 | `docs/evidence/10-git.txt` | same | commit graph, branches, tag, remote |
| 11 | `docs/evidence/troubleshooting-lab.txt` | `sudo ./scripts/troubleshoot_lab.sh` | 502 diagnosis and recovery, auto-restart after SIGKILL, `nginx -t` failure and restore |
| 12 | `docs/evidence/pytest.txt` | `pytest -v` | test suite passes |
| 13 | `docs/evidence/setup-run-*.txt` | `sudo ./scripts/setup.sh \| tee` | full setup output |
| 14 | `docs/evidence/mac-checks.txt` | server logs of the Mac-side tests | port-forward access (curl/8.7.1 from 10.0.2.2), key login, password refused |
| 15 | `docs/evidence/timer-run.txt` | journal of the first timer run | scheduled monitoring works as devopsapp |
| 16 | `docs/evidence/setup-run-3.txt`, `setup-run-4.txt` | re-runs after the idempotency fix | second run changes nothing and does not restart |

## B. Screenshots to take manually (save to `docs/evidence/screenshots/`)

| # | Screenshot | How |
|---|---|---|
| S1 | Home page in the Mac browser | open `http://127.0.0.1:8080/`; show the URL bar and the "Request details" table |
| S2 | `/health` JSON in the browser | `http://127.0.0.1:8080/health` |
| S3 | VirtualBox port-forwarding rules | VM → Settings → Network → Adapter 1 → Advanced → Port Forwarding |
| S4 | `systemctl status devops-webapp nginx` | terminal in VS Code |
| S5 | `sudo ufw status verbose` and `sudo ss -tlnp` | terminal |
| S6 | Key login from the Mac + password refused | Mac Terminal: `ssh -p 2222 …` and the `-o PubkeyAuthentication=no` attempt |
| S7 | 502 Bad Gateway during the lab | browser at `http://127.0.0.1:8080/` while exercise 1 is paused (or terminal output) |
| S8 | `nginx -t` error | terminal output from exercise 2 |
| S9 | health_check.sh OK / WARNING / CRITICAL | terminal |
| S10 | GitHub: the two merged PRs | repository → Pull requests → Closed |
| S11 | GitHub: commit graph / network | Insights → Network, or `git log --graph` |
| S12 | GitHub: release/tag v1.0 | repository → Tags |
| S13 | Merge conflict markers and resolution | terminal/VS Code during the conflict (documented in git-workflow.md) |

## C. Status

See the acceptance audit in [requirements-matrix.md](requirements-matrix.md).
