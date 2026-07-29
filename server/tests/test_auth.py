from __future__ import annotations

from .conftest import headers, login


def test_health_checks_database(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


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
