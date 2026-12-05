import importlib

import pytest
from fastapi.testclient import TestClient


@pytest.fixture()
def client(tmp_path, monkeypatch):
    key_file = tmp_path / "api-key"
    key_file.write_text("test-key\n")
    monkeypatch.setenv("API_KEY_FILE", str(key_file))
    from src import main

    importlib.reload(main)
    return TestClient(main.app)


HEADERS = {"X-API-Key": "test-key"}
REPORT = {"vessel_id": "CGS-001", "lat": 47.56, "lon": -52.71, "speed_knots": 12.5, "heading_deg": 90}


def test_health_and_ready(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    assert client.get("/readyz").status_code == 200


def test_not_ready_without_secret(tmp_path, monkeypatch):
    monkeypatch.setenv("API_KEY_FILE", str(tmp_path / "missing"))
    monkeypatch.delenv("API_KEY", raising=False)
    from src import main

    importlib.reload(main)
    assert TestClient(main.app).get("/readyz").status_code == 503


def test_rejects_bad_key(client):
    assert client.get("/positions", headers={"X-API-Key": "wrong"}).status_code == 401
    assert client.get("/positions").status_code == 401


def test_rejects_non_ascii_key_without_error(client):
    # A non-ASCII header must be a clean 401, not a 500 from the key comparison.
    assert client.get("/positions", headers={"X-API-Key": "wröng".encode()}).status_code == 401


def test_protected_endpoint_unavailable_without_secret(tmp_path, monkeypatch):
    monkeypatch.setenv("API_KEY_FILE", str(tmp_path / "missing"))
    monkeypatch.delenv("API_KEY", raising=False)
    from src import main

    importlib.reload(main)
    assert TestClient(main.app).get("/positions", headers=HEADERS).status_code == 503


def test_report_and_read_position(client):
    created = client.post("/positions", json=REPORT, headers=HEADERS)
    assert created.status_code == 201
    assert client.get("/positions/CGS-001", headers=HEADERS).json()["lat"] == 47.56
    assert len(client.get("/positions", headers=HEADERS).json()) == 1


def test_validates_coordinates(client):
    bad = REPORT | {"lat": 123}
    assert client.post("/positions", json=bad, headers=HEADERS).status_code == 422


def test_unknown_vessel(client):
    assert client.get("/positions/NOPE", headers=HEADERS).status_code == 404
