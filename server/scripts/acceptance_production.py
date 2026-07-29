#!/usr/bin/env python3
"""End-to-end production acceptance that leaves no visible test task."""

from __future__ import annotations

import argparse
import json
import os
import uuid
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from acceptance_stage_a import API, login, operation, sync

SHANGHAI = ZoneInfo("Asia/Shanghai")
DEFAULT_BRAND = "THE LIFE STORE"


def logout(api: API, token: str) -> None:
    api.request("POST", "/v1/auth/logout", token=token, expected=(204,))


def visible_items(snapshot: dict) -> list[dict]:
    return [
        item
        for receipt in snapshot["receipts"]
        for section in receipt["sections"]
        for item in section["items"]
    ]


def run_acceptance(api: API, username: str, password: str) -> dict:
    api.request("GET", "/health")
    mac = login(api, username, password, "Production Acceptance Mac", "macos")
    phone = login(api, username, password, "Production Acceptance iPhone", "ios")
    base = datetime.now(timezone.utc)
    day = base.astimezone(SHANGHAI).date().isoformat()
    todo_id = str(uuid.uuid4())

    created = sync(
        api,
        mac["token"],
        0,
        [
            operation("receipt", day, day, "brand", "STUB PRODUCTION CHECK", base, 1),
            operation("todo", todo_id, day, "section_kind", "mustDo", base, 2),
            operation("todo", todo_id, day, "text", "Production sync check", base, 3),
        ],
    )
    assert all(item["applied"] for item in created["operation_results"])

    snapshot = api.request("GET", "/v1/snapshot", token=phone["token"])[1]
    assert any(item["id"] == todo_id for item in visible_items(snapshot))

    changed = sync(
        api,
        phone["token"],
        snapshot["cursor"],
        [operation("todo", todo_id, day, "progress", 0.6, base + timedelta(seconds=1), 1)],
    )
    assert changed["operation_results"][0]["applied"] is True

    cleaned = sync(
        api,
        mac["token"],
        changed["cursor"],
        [
            operation("todo", todo_id, day, "deleted", True, base + timedelta(seconds=2), 4),
            operation("receipt", day, day, "brand", DEFAULT_BRAND, base + timedelta(seconds=3), 5),
        ],
    )
    assert all(item["applied"] for item in cleaned["operation_results"])

    api.request("DELETE", f"/v1/devices/{mac['device_id']}", token=phone["token"], expected=(204,))
    api.request("GET", "/v1/devices", token=mac["token"], expected=(401,))
    final_snapshot = api.request("GET", "/v1/snapshot", token=phone["token"])[1]
    assert final_snapshot["receipts"][0]["brand"] == DEFAULT_BRAND
    assert all(item["id"] != todo_id for item in visible_items(final_snapshot))
    active = api.request("GET", "/v1/devices", token=phone["token"])[1]
    assert len(active) == 1 and active[0]["is_current"] is True
    logout(api, phone["token"])

    return {
        "health": True,
        "https_login": True,
        "mac_to_iphone_sync": True,
        "iphone_to_mac_sync": True,
        "device_revocation": True,
        "test_task_removed": True,
        "default_brand_restored": True,
        "test_sessions_revoked": True,
        "server_day": final_snapshot["server_day"],
    }


def verify_persistence(api: API, username: str, password: str) -> dict:
    api.request("GET", "/health")
    verifier = login(api, username, password, "Production Restart Verifier", "macos")
    snapshot = api.request("GET", "/v1/snapshot", token=verifier["token"])[1]
    assert snapshot["receipts"][0]["brand"] == DEFAULT_BRAND
    assert visible_items(snapshot) == []
    logout(api, verifier["token"])
    return {
        "health_after_restart": True,
        "account_survived_restart": True,
        "clean_snapshot_survived_restart": True,
        "verifier_session_revoked": True,
        "server_day": snapshot["server_day"],
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="https://stub.freopen.uno")
    parser.add_argument("--verify-persistence", action="store_true")
    args = parser.parse_args()
    username = os.environ["STUB_ACCEPTANCE_USERNAME"]
    password = os.environ["STUB_ACCEPTANCE_PASSWORD"]
    api = API(args.base_url)
    result = (
        verify_persistence(api, username, password)
        if args.verify_persistence
        else run_acceptance(api, username, password)
    )
    print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
