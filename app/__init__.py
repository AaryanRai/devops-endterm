"""DevOps deployment demonstration web application (Flask application factory)."""
from __future__ import annotations

import logging
import os
import socket
import sys
import time
from datetime import datetime, timezone

from flask import Flask, jsonify, render_template, request
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

from .config import Config

LOG_FORMAT = "%(asctime)s %(levelname)s [%(name)s] %(message)s"


def _configure_logging(level: str) -> logging.Logger:
    """Log to stderr so systemd/journald captures and timestamps every line."""
    logger = logging.getLogger("devops_webapp")
    if not logger.handlers:
        handler = logging.StreamHandler(sys.stderr)
        handler.setFormatter(logging.Formatter(LOG_FORMAT))
        logger.addHandler(handler)
    logger.setLevel(level)
    logger.propagate = False
    return logger


def create_app(config: Config | None = None) -> Flask:
    config = config or Config()
    app = Flask(__name__)
    app.config.from_mapping(config.as_flask_mapping())
    app.config["STARTED_AT"] = time.time()
    app.config["HOSTNAME"] = socket.gethostname()

    if config.TRUSTED_PROXIES:
        # Trust X-Forwarded-* headers set by exactly N proxies (Nginx).
        app.wsgi_app = ProxyFix(
            app.wsgi_app,
            x_for=config.TRUSTED_PROXIES,
            x_proto=config.TRUSTED_PROXIES,
            x_host=config.TRUSTED_PROXIES,
        )

    logger = _configure_logging(config.LOG_LEVEL)
    app.logger.handlers = logger.handlers
    app.logger.setLevel(config.LOG_LEVEL)

    @app.after_request
    def log_request(response):
        logger.info(
            '%s "%s %s" %s', request.remote_addr, request.method,
            request.full_path.rstrip("?"), response.status_code,
        )
        return response

    @app.get("/")
    def index():
        return render_template(
            "index.html",
            app_name=app.config["APP_NAME"],
            app_env=app.config["APP_ENV"],
            version=app.config["APP_VERSION"],
            message=app.config["APP_MESSAGE"],
            hostname=app.config["HOSTNAME"],
            client_ip=request.remote_addr,
            forwarded_for=request.headers.get("X-Forwarded-For", "-"),
            scheme=request.scheme,
            host=request.host,
        )

    @app.get("/health")
    def health():
        """Liveness/readiness probe used by Nginx checks and health_check.sh."""
        maintenance = app.config["MAINTENANCE_FILE"]
        checks = {
            "application": "ok",
            "configuration": "ok" if app.config.get("APP_NAME") else "missing",
            "maintenance_mode": "on" if maintenance and os.path.exists(maintenance) else "off",
        }
        healthy = (checks["application"] == "ok" and checks["configuration"] == "ok"
                   and checks["maintenance_mode"] == "off")
        payload = {
            "status": "ok" if healthy else "unavailable",
            "service": app.config["APP_NAME"],
            "version": app.config["APP_VERSION"],
            "environment": app.config["APP_ENV"],
            "hostname": app.config["HOSTNAME"],
            "uptime_seconds": round(time.time() - app.config["STARTED_AT"], 1),
            "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "checks": checks,
        }
        response = jsonify(payload)
        response.status_code = 200 if healthy else 503
        response.headers["Cache-Control"] = "no-store"
        if not healthy:
            logger.warning("Health check failing: %s", checks)
        return response

    @app.errorhandler(HTTPException)
    def handle_http_error(exc: HTTPException):
        return jsonify(error=exc.name, status=exc.code,
                       description=exc.description), exc.code

    @app.errorhandler(Exception)
    def handle_unexpected_error(exc: Exception):
        # Log the traceback server-side, never leak it to the client.
        logger.exception("Unhandled error while serving %s", request.path)
        return jsonify(error="Internal Server Error", status=500), 500

    logger.info("Application created (env=%s, version=%s)",
                config.APP_ENV, config.APP_VERSION)
    return app
