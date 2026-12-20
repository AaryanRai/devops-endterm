from app.config import Config


def test_home_page_renders(client):
    resp = client.get("/")
    assert resp.status_code == 200
    assert b"Test App" in resp.data
    assert b"Nginx reverse proxy" in resp.data


def test_home_page_uses_forwarded_client_ip(client):
    resp = client.get("/", headers={"X-Forwarded-For": "203.0.113.7"})
    assert resp.status_code == 200
    assert b"203.0.113.7" in resp.data


def test_unknown_route_returns_json_404(client):
    resp = client.get("/does-not-exist")
    assert resp.status_code == 404
    assert resp.is_json
    assert resp.get_json()["status"] == 404


def test_method_not_allowed_is_json(client):
    resp = client.post("/")
    assert resp.status_code == 405
    assert resp.get_json()["error"] == "Method Not Allowed"


def test_unhandled_exception_returns_generic_500(app):
    @app.get("/boom")
    def boom():
        raise RuntimeError("secret internal detail")

    resp = app.test_client().get("/boom")
    assert resp.status_code == 500
    assert resp.get_json() == {"error": "Internal Server Error", "status": 500}
    assert b"secret internal detail" not in resp.data


def test_config_reads_environment_values():
    cfg = Config({"APP_NAME": "X", "APP_ENV": "production", "LOG_LEVEL": "debug",
                  "TRUSTED_PROXIES": "2", "FLASK_DEBUG": "false"})
    assert cfg.APP_NAME == "X"
    assert cfg.APP_ENV == "production"
    assert cfg.LOG_LEVEL == "DEBUG"
    assert cfg.TRUSTED_PROXIES == 2
    assert cfg.DEBUG is False


def test_config_defaults_are_safe():
    cfg = Config({"LOG_LEVEL": "nonsense", "TRUSTED_PROXIES": "abc"})
    assert cfg.LOG_LEVEL == "INFO"
    assert cfg.TRUSTED_PROXIES == 1
    assert cfg.DEBUG is False
    assert len(cfg.SECRET_KEY) >= 32  # random key when none configured
