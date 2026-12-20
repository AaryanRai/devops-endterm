import pytest

from app import create_app
from app.config import Config


@pytest.fixture()
def app():
    cfg = Config({"APP_ENV": "test", "APP_NAME": "Test App", "APP_VERSION": "9.9.9",
                  "SECRET_KEY": "test-only", "LOG_LEVEL": "WARNING"})
    application = create_app(cfg)
    application.config["TESTING"] = True
    return application


@pytest.fixture()
def client(app):
    return app.test_client()
