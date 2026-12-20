"""Gunicorn settings. Values come from /etc/devops-webapp/app.env with safe defaults."""
import os

bind = os.environ.get("GUNICORN_BIND", "127.0.0.1:8000")
workers = int(os.environ.get("GUNICORN_WORKERS", "2"))
timeout = int(os.environ.get("GUNICORN_TIMEOUT", "30"))
graceful_timeout = 20
worker_tmp_dir = "/dev/shm"  # avoids heartbeat stalls on slow disks

# Log to stdout/stderr so journald captures everything (journalctl -u devops-webapp)
accesslog = "-"
errorlog = "-"
loglevel = os.environ.get("LOG_LEVEL", "info").lower()
access_log_format = '%(h)s "%(r)s" %(s)s %(b)s %(L)ss "%(a)s"'
proc_name = "devops-webapp"

# Refuse to start if someone points the bind at a public interface by mistake.
if not bind.startswith(("127.0.0.1:", "localhost:", "unix:")):
    raise SystemExit(f"Refusing non-loopback GUNICORN_BIND={bind!r}; Nginx must be the only public entry point")
