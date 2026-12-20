"""DevOps deployment demonstration web application (Flask application factory)."""
from __future__ import annotations

import logging
import socket
import sys
import time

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
