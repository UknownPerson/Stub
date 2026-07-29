from __future__ import annotations

from datetime import timedelta

from stub_sync import cli
from stub_sync.models import DeviceSession, utcnow
from stub_sync.security import LoginRateLimiter

from .conftest import headers, login


def test_health_checks_database(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}
    assert response.headers["X-Content-Type-Options"] == "nosniff"
    assert response.headers["Referrer-Policy"] == "no-referrer"


def test_login_rejects_wrong_password(client):
    response = client.post(
        "/v1/auth/login",
        json={
            "username": "owner",
            "password": "wrong-password",
            "device_name": "Mac",
            "platform": "macos",
        },
    )
    assert response.status_code == 401


def test_login_is_rate_limited_per_client(client):
    payload = {
        "username": "owner",
        "password": "wrong-password",
        "device_name": "Mac",
        "platform": "macos",
    }
    for _ in range(5):
        assert client.post("/v1/auth/login", json=payload).status_code == 401

    limited = client.post("/v1/auth/login", json=payload)
    assert limited.status_code == 429
    assert int(limited.headers["Retry-After"]) > 0


def test_login_limiter_bounds_tracked_client_memory():
    limiter = LoginRateLimiter(max_attempts=1, window_seconds=300, max_clients=2)
    assert limiter.consume("first", now=0) is None
    assert limiter.consume("second", now=0) is None
    assert limiter.consume("third", now=0) is None
    # The oldest source was evicted rather than allowing unbounded growth.
    assert limiter.consume("first", now=1) is None


def test_sql_metacharacters_do_not_change_login_query(client):
    response = client.post(
        "/v1/auth/login",
        json={
            "username": "owner' OR '1'='1",
            "password": "correct-horse",
            "device_name": "Mac",
            "platform": "macos",
        },
    )
    assert response.status_code == 401
    assert response.json() == {"detail": "Invalid username or password"}


def test_oversized_request_body_is_rejected_before_json_parsing(client):
    response = client.post(
        "/v1/auth/login",
        content=b"x" * 1_048_577,
        headers={"Content-Type": "application/json"},
    )
    assert response.status_code == 413
    assert response.headers["Cache-Control"] == "no-store"
    assert response.headers["X-Content-Type-Options"] == "nosniff"


def test_unexpected_login_fields_are_rejected(client):
    response = client.post(
        "/v1/auth/login",
        json={
            "username": "owner",
            "password": "correct-horse",
            "device_name": "Mac",
            "platform": "macos",
            "is_admin": True,
        },
    )
    assert response.status_code == 422


def test_devices_can_be_listed_and_individually_revoked(client):
    mac = login(client, "Work Mac", "macos")
    phone = login(client, "iPhone", "ios")

    response = client.get("/v1/devices", headers=headers(phone["token"]))
    assert response.status_code == 200
    assert {device["device_name"] for device in response.json()} == {"Work Mac", "iPhone"}

    cannot_revoke_self = client.delete(
        f"/v1/devices/{phone['device_id']}", headers=headers(phone["token"])
    )
    assert cannot_revoke_self.status_code == 409

    revoked = client.delete(
        f"/v1/devices/{mac['device_id']}", headers=headers(phone["token"])
    )
    assert revoked.status_code == 204
    assert client.get("/v1/devices", headers=headers(mac["token"])).status_code == 401
    assert client.get("/v1/devices", headers=headers(phone["token"])).status_code == 200


def test_logout_revokes_current_session(client):
    device = login(client)
    response = client.post("/v1/auth/logout", headers=headers(device["token"]))
    assert response.status_code == 204
    assert client.get("/v1/devices", headers=headers(device["token"])).status_code == 401


def test_idle_session_expires(client, db):
    device = login(client)
    row = db.get(DeviceSession, device["device_id"])
    row.last_seen_at = utcnow() - timedelta(days=181)
    db.commit()

    assert client.get("/v1/devices", headers=headers(device["token"])).status_code == 401


def test_password_reset_revokes_existing_device_sessions(
    client, session_factory, monkeypatch
):
    device = login(client)
    passwords = iter(["new-secure-password", "new-secure-password"])
    monkeypatch.setattr(cli.getpass, "getpass", lambda _: next(passwords))

    cli.reset_password("owner", session_factory)

    assert client.get("/v1/devices", headers=headers(device["token"])).status_code == 401
