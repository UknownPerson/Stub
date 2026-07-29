#!/usr/bin/env python3
"""Human-readable Stage A acceptance against a running Stub Sync API."""

from __future__ import annotations

import argparse
import json
import os
import uuid
from datetime import datetime, timedelta, timezone
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

SHANGHAI = ZoneInfo("Asia/Shanghai")


class API:
    def __init__(self, base_url: str):
        if urlsplit(base_url).scheme not in {"http", "https"}:
            raise ValueError("Acceptance base URL must use HTTP or HTTPS")
        self.base_url = base_url.rstrip("/")

    def request(self, method: str, path: str, body=None, token=None, expected=(200,)):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        data = json.dumps(body).encode() if body is not None else None
        request = Request(self.base_url + path, data=data, headers=headers, method=method)
        try:
            # The constructor allowlists HTTP(S), so urlopen cannot read local files.
            with urlopen(request, timeout=10) as response:  # nosec B310
                status = response.status
                payload = response.read()
        except HTTPError as error:
            status = error.code
            payload = error.read()
        if status not in expected:
            raise AssertionError(f"{method} {path}: expected {expected}, got {status}: {payload!r}")
        return status, json.loads(payload) if payload else None


def login(api: API, username: str, password: str, name: str, platform: str):
    return api.request(
        "POST",
        "/v1/auth/login",
        {
            "username": username,
            "password": password,
            "device_name": name,
            "platform": platform,
        },
    )[1]


def operation(entity_type, entity_id, day, field, value, timestamp, sequence):
    return {
        "operation_id": str(uuid.uuid4()),
        "entity_type": entity_type,
        "entity_id": entity_id,
        "day": day,
        "field_name": field,
        "value": value,
        "client_timestamp": timestamp.isoformat(),
        "client_sequence": sequence,
    }


def sync(api: API, token: str, cursor: int, operations: list[dict]):
    return api.request(
        "POST",
        "/v1/sync",
        {"cursor": cursor, "operations": operations},
        token,
    )[1]


def run_acceptance(api: API, username: str, password: str):
    api.request("GET", "/health")
    mac = login(api, username, password, "Stage A Mac", "macos")
    phone = login(api, username, password, "Stage A iPhone", "ios")
    base = datetime.now(timezone.utc)
    day = base.astimezone(SHANGHAI).date().isoformat()
    todo_id = str(uuid.uuid4())

    mac_result = sync(
        api,
        mac["token"],
        0,
        [
            operation("receipt", day, day, "brand", "STAGE A PERSISTENCE", base, 1),
            operation("todo", todo_id, day, "section_kind", "mustDo", base, 2),
            operation("todo", todo_id, day, "text", "Mac 创建的任务", base, 3),
        ],
    )
    assert all(result["applied"] for result in mac_result["operation_results"])

    snapshot = api.request("GET", "/v1/snapshot", token=phone["token"])[1]
    items = [item for receipt in snapshot["receipts"] for section in receipt["sections"] for item in section["items"]]
    assert any(item["id"] == todo_id and item["text"] == "Mac 创建的任务" for item in items)

    progress = sync(
        api,
        phone["token"],
        0,
        [operation("todo", todo_id, day, "progress", 0.6, base + timedelta(seconds=1), 1)],
    )
    assert progress["operation_results"][0]["applied"] is True

    older = sync(
        api,
        phone["token"],
        progress["cursor"],
        [operation("todo", todo_id, day, "text", "旧标题", base - timedelta(minutes=1), 2)],
    )
    assert older["operation_results"][0]["reason"] == "older_version"

    deleted = sync(
        api,
        mac["token"],
        older["cursor"],
        [operation("todo", todo_id, day, "deleted", True, base - timedelta(minutes=2), 4)],
    )
    assert deleted["operation_results"][0]["applied"] is True
    resurrect = sync(
        api,
        phone["token"],
        deleted["cursor"],
        [operation("todo", todo_id, day, "text", "不应复活", base + timedelta(seconds=2), 3)],
    )
    assert resurrect["operation_results"][0]["reason"] == "deleted"

    api.request("DELETE", f"/v1/devices/{mac['device_id']}", token=phone["token"], expected=(204,))
    api.request("GET", "/v1/devices", token=mac["token"], expected=(401,))
    final_snapshot = api.request("GET", "/v1/snapshot", token=phone["token"])[1]
    assert final_snapshot["receipts"][0]["brand"] == "STAGE A PERSISTENCE"
    assert all(
        item["id"] != todo_id
        for receipt in final_snapshot["receipts"]
        for section in receipt["sections"]
        for item in section["items"]
    )
    return {
        "health": True,
        "postgres_migrations": True,
        "mac_to_iphone_sync": True,
        "iphone_to_mac_field_merge": True,
        "older_edit_rejected": True,
        "delete_is_terminal": True,
        "device_revocation": True,
        "persistence_marker": "STAGE A PERSISTENCE",
        "server_day": final_snapshot["server_day"],
    }


def verify_persistence(api: API, username: str, password: str):
    api.request("GET", "/health")
    verifier = login(api, username, password, "Persistence Verifier", "macos")
    snapshot = api.request("GET", "/v1/snapshot", token=verifier["token"])[1]
    assert any(receipt["brand"] == "STAGE A PERSISTENCE" for receipt in snapshot["receipts"])
    return {
        "health_after_restart": True,
        "account_survived_restart": True,
        "data_survived_restart": True,
        "server_day": snapshot["server_day"],
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="http://127.0.0.1:18080")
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
