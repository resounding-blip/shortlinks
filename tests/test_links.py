from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_create_link():
    response = client.post("/links", json={"url": "https://example.com"})
    assert response.status_code == 201
    assert "code" in response.json()


def test_code_redirects():
    code = client.post("/links", json={"url": "https://example.com"}).json()["code"]
    response = client.get(f"/{code}", follow_redirects=False)
    assert response.status_code == 307
    # HttpUrl stores the cleaned address, which adds the trailing slash
    assert response.headers["location"] == "https://example.com/"


def test_unknown_code():
    response = client.get("/nope00")
    assert response.status_code == 404


def test_url_without_scheme():
    response = client.post("/links", json={"url": "example.com"})
    assert response.status_code == 422
