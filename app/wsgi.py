"""WSGI entry point used by Gunicorn: ``gunicorn app.wsgi:app``."""
from app import create_app

app = create_app()

if __name__ == "__main__":  # pragma: no cover - local development only
    # The development server is for local testing only; production uses Gunicorn.
    app.run(host="127.0.0.1", port=8000)
