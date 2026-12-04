import pytest
from fastapi.testclient import TestClient

from app.main import app


# TestClient runs the app's lifespan, which makes the table, only inside a with
@pytest.fixture
def client():
    with TestClient(app) as client:
        yield client


def test_create_link(client):
    response = client.post("/links", json={"url": "https://example.com"})
    assert response.status_code == 201
    assert "code" in response.json()


def test_code_redirects(client):
    code = client.post("/links", json={"url": "https://example.com"}).json()["code"]
    response = client.get(f"/{code}", follow_redirects=False)
    assert response.status_code == 307
    # HttpUrl stores the cleaned address, which adds the trailing slash
    assert response.headers["location"] == "https://example.com/"


def test_unknown_code(client):
    # The app makes codes from letters and digits only, so this one never exists
    response = client.get("/no-code")
    assert response.status_code == 404


def test_url_without_scheme(client):
    response = client.post("/links", json={"url": "example.com"})
    assert response.status_code == 422


def test_health(client):
    response = client.get("/health")
    assert response.status_code == 200
