import os

os.environ["DATABASE_URL"] = "sqlite+pysqlite:///./test.db"

import pytest
from fastapi.testclient import TestClient

from app.db import Base, get_engine
from app.main import app


@pytest.fixture()
def client():
    engine = get_engine()
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    return TestClient(app)


def test_health(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    assert client.get("/readyz").status_code == 200


def test_create_list_update(client):
    created = client.post("/api/incidents", json={"title": "API latency", "severity": "sev2"})
    assert created.status_code == 201
    incident_id = created.json()["id"]
    assert created.json()["status"] == "open"

    listed = client.get("/api/incidents").json()
    assert [item["id"] for item in listed] == [incident_id]

    patched = client.patch(f"/api/incidents/{incident_id}", json={"status": "resolved"})
    assert patched.json()["status"] == "resolved"


def test_validation_and_missing(client):
    assert client.post("/api/incidents", json={"title": "x", "severity": "sev9"}).status_code == 422
    assert client.patch("/api/incidents/999", json={"status": "resolved"}).status_code == 404
