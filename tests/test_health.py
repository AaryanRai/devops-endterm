from app import create_app
from app.config import Config


def test_health_returns_200_and_json(client):
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.is_json
    body = resp.get_json()
    assert body["status"] == "ok"
    assert body["service"] == "Test App"
    assert body["version"] == "9.9.9"
    assert body["environment"] == "test"
    assert body["checks"]["application"] == "ok"
    assert body["checks"]["maintenance_mode"] == "off"
    assert body["uptime_seconds"] >= 0
    assert "timestamp" in body


def test_health_is_not_cacheable(client):
    assert client.get("/health").headers["Cache-Control"] == "no-store"


def test_health_supports_head(client):
    assert client.head("/health").status_code == 200


def test_health_returns_503_in_maintenance_mode(tmp_path):
    flag = tmp_path / "maintenance"
    app = create_app(Config({"APP_NAME": "T", "MAINTENANCE_FILE": str(flag),
                             "LOG_LEVEL": "ERROR"}))
    client = app.test_client()
    assert client.get("/health").status_code == 200

    flag.write_text("planned maintenance\n")
    resp = client.get("/health")
    assert resp.status_code == 503
    assert resp.get_json()["status"] == "unavailable"
    assert resp.get_json()["checks"]["maintenance_mode"] == "on"

    flag.unlink()
    assert client.get("/health").status_code == 200
