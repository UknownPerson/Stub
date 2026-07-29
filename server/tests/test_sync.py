from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone

from sqlalchemy import func, select

from stub_sync.cli import prune_changes
from stub_sync.models import ChangeLog, User, utcnow
from stub_sync.security import hash_password

from .conftest import headers, login

DAY = "2026-07-29"
BASE_TIME = datetime(2026, 7, 29, 8, 0, tzinfo=timezone.utc)


def operation(
    *,
    entity_type: str,
    entity_id: str,
    field: str,
    value,
    at: datetime = BASE_TIME,
    sequence: int = 1,
    operation_id: str | None = None,
) -> dict:
    return {
        "operation_id": operation_id or str(uuid.uuid4()),
        "entity_type": entity_type,
        "entity_id": entity_id,
        "day": DAY,
        "field_name": field,
        "value": value,
        "client_timestamp": at.isoformat(),
        "client_sequence": sequence,
    }


def send(client, token: str, cursor: int, operations: list[dict]):
    response = client.post(
        "/v1/sync",
        headers=headers(token),
        json={"cursor": cursor, "operations": operations},
    )
    assert response.status_code == 200, response.text
    return response.json()


def test_operations_are_idempotent_and_snapshot_contains_current_state(client, db):
    device = login(client)
    todo_id = str(uuid.uuid4())
    text_op = operation(
        entity_type="todo", entity_id=todo_id, field="text", value="完成周报"
    )
    first = send(client, device["token"], 0, [text_op])
    second = send(client, device["token"], first["cursor"], [text_op])

    assert first["operation_results"][0]["applied"] is True
    assert second["operation_results"][0]["sequence"] == first["operation_results"][0]["sequence"]
    assert db.scalar(select(func.count(ChangeLog.sequence))) == 1

    snapshot = client.get("/v1/snapshot", headers=headers(device["token"])).json()
    assert snapshot["server_day"]
    receipt = snapshot["receipts"][0]
    assert receipt["day"] == DAY
    must_do = next(section for section in receipt["sections"] if section["kind"] == "mustDo")
    assert must_do["items"][0]["text"] == "完成周报"


def test_different_fields_merge_and_same_field_uses_edit_time(client):
    mac = login(client, "Mac", "macos")
    phone = login(client, "Phone", "ios")
    todo_id = str(uuid.uuid4())

    newer_text = operation(
        entity_type="todo",
        entity_id=todo_id,
        field="text",
        value="提交周报",
        at=BASE_TIME + timedelta(minutes=2),
    )
    progress = operation(
        entity_type="todo",
        entity_id=todo_id,
        field="progress",
        value=0.6,
        at=BASE_TIME + timedelta(minutes=1),
    )
    send(client, mac["token"], 0, [newer_text])
    send(client, phone["token"], 0, [progress])

    older_text = operation(
        entity_type="todo",
        entity_id=todo_id,
        field="text",
        value="旧标题",
        at=BASE_TIME,
    )
    result = send(client, phone["token"], 0, [older_text])
    assert result["operation_results"][0] == {
        "operation_id": older_text["operation_id"],
        "sequence": result["operation_results"][0]["sequence"],
        "applied": False,
        "reason": "older_version",
    }

    item = client.get("/v1/snapshot", headers=headers(mac["token"])).json()[
        "receipts"
    ][0]["sections"][0]["items"][0]
    assert item["text"] == "提交周报"
    assert item["progress"] == 0.6


def test_delete_is_terminal_and_wins_over_later_edit(client):
    mac = login(client, "Mac", "macos")
    phone = login(client, "Phone", "ios")
    todo_id = str(uuid.uuid4())
    send(
        client,
        phone["token"],
        0,
        [operation(entity_type="todo", entity_id=todo_id, field="text", value="任务")],
    )
    deletion = operation(
        entity_type="todo",
        entity_id=todo_id,
        field="deleted",
        value=True,
        at=BASE_TIME - timedelta(minutes=1),
    )
    assert send(client, mac["token"], 0, [deletion])["operation_results"][0]["applied"]
    later_edit = operation(
        entity_type="todo",
        entity_id=todo_id,
        field="text",
        value="不应复活",
        at=BASE_TIME + timedelta(minutes=10),
    )
    result = send(client, phone["token"], 0, [later_edit])
    assert result["operation_results"][0]["reason"] == "deleted"
    snapshot = client.get("/v1/snapshot", headers=headers(mac["token"])).json()
    assert all(
        not section["items"]
        for receipt in snapshot["receipts"]
        for section in receipt["sections"]
    )


def test_cursor_returns_incremental_changes_and_requests_reset_after_compaction(
    client, session_factory
):
    device = login(client)
    first = operation(
        entity_type="receipt", entity_id=DAY, field="brand", value="STUB"
    )
    initial = send(client, device["token"], 0, [first])
    cursor = initial["cursor"]
    second = operation(
        entity_type="receipt",
        entity_id=DAY,
        field="slogan",
        value="Today only.",
        at=BASE_TIME + timedelta(seconds=1),
    )
    incremental = send(client, device["token"], cursor, [second])
    assert [change["field_name"] for change in incremental["changes"]] == ["slogan"]

    with session_factory() as db:
        user = db.scalar(select(User).where(User.username == "owner"))
        user.compacted_through_sequence = incremental["cursor"]
        db.commit()
    reset = send(client, device["token"], 0, [])
    assert reset["reset_required"] is True
    assert reset["changes"] == []


def test_invalid_progress_is_rejected_without_partial_commit(client):
    device = login(client)
    todo_id = str(uuid.uuid4())
    invalid = operation(
        entity_type="todo", entity_id=todo_id, field="progress", value=1.5
    )
    response = client.post(
        "/v1/sync",
        headers=headers(device["token"]),
        json={"cursor": 0, "operations": [invalid]},
    )
    assert response.status_code == 422
    snapshot = client.get("/v1/snapshot", headers=headers(device["token"])).json()
    assert snapshot["receipts"] == []


def test_sql_metacharacters_round_trip_as_todo_text(client):
    device = login(client)
    todo_id = str(uuid.uuid4())
    payload = "'); DROP TABLE users; --"
    send(
        client,
        device["token"],
        0,
        [operation(entity_type="todo", entity_id=todo_id, field="text", value=payload)],
    )

    snapshot = client.get("/v1/snapshot", headers=headers(device["token"])).json()
    item = next(
        item
        for receipt in snapshot["receipts"]
        for section in receipt["sections"]
        for item in section["items"]
    )
    assert item["text"] == payload


def test_text_limits_match_database_columns(client):
    device = login(client)
    for candidate in [
        operation(
            entity_type="receipt",
            entity_id=DAY,
            field="brand",
            value="x" * 201,
        ),
        operation(
            entity_type="section",
            entity_id="mustDo",
            field="title",
            value="x" * 121,
        ),
    ]:
        response = client.post(
            "/v1/sync",
            headers=headers(device["token"]),
            json={"cursor": 0, "operations": [candidate]},
        )
        assert response.status_code == 422


def test_operation_cannot_edit_a_different_shanghai_day(client):
    device = login(client)
    invalid = operation(
        entity_type="receipt",
        entity_id=DAY,
        field="brand",
        value="FUTURE",
        at=datetime(2026, 7, 30, 0, 0, tzinfo=timezone.utc),
    )
    response = client.post(
        "/v1/sync",
        headers=headers(device["token"]),
        json={"cursor": 0, "operations": [invalid]},
    )
    assert response.status_code == 422
    assert "Asia/Shanghai" in response.json()["detail"]


def test_operation_rejects_timestamp_far_in_the_future(client):
    device = login(client)
    future = datetime.now(timezone.utc) + timedelta(days=2)
    future_day = future.astimezone(timezone(timedelta(hours=8))).date().isoformat()
    candidate = operation(
        entity_type="receipt",
        entity_id=future_day,
        field="brand",
        value="POISONED VERSION",
        at=future,
    )
    candidate["day"] = future_day
    response = client.post(
        "/v1/sync",
        headers=headers(device["token"]),
        json={"cursor": 0, "operations": [candidate]},
    )
    assert response.status_code == 422
    assert response.json()["detail"] == "client_timestamp is too far in the future"


def test_numeric_values_are_bounded_before_database_write(client):
    device = login(client)
    candidate = operation(
        entity_type="section",
        entity_id="mustDo",
        field="position",
        value=2_147_483_648,
        sequence=2_147_483_648,
    )
    response = client.post(
        "/v1/sync",
        headers=headers(device["token"]),
        json={"cursor": 0, "operations": [candidate]},
    )
    assert response.status_code == 422


def test_incremental_changes_are_paginated_without_skipping(client):
    writer = login(client, "Writer")
    first_batch = [
        operation(
            entity_type="todo",
            entity_id=str(uuid.uuid4()),
            field="text",
            value=f"Task {index}",
            sequence=index + 1,
        )
        for index in range(500)
    ]
    first = send(client, writer["token"], 0, first_batch)
    final_operation = operation(
        entity_type="todo",
        entity_id=str(uuid.uuid4()),
        field="text",
        value="Task 500",
        sequence=501,
    )
    send(client, writer["token"], first["cursor"], [final_operation])

    observer = login(client, "Observer")
    page_one = send(client, observer["token"], 0, [])
    assert len(page_one["changes"]) == 500
    page_two = send(client, observer["token"], page_one["cursor"], [])
    assert len(page_two["changes"]) == 1
    assert page_two["changes"][0]["operation_id"] == final_operation["operation_id"]


def test_accounts_cannot_see_or_reuse_each_others_todo_ids(client, session_factory):
    owner_device = login(client)
    todo_id = str(uuid.uuid4())
    send(
        client,
        owner_device["token"],
        0,
        [operation(entity_type="todo", entity_id=todo_id, field="text", value="私有任务")],
    )
    with session_factory() as db:
        db.add(User(username="other", password_hash=hash_password("other-password")))
        db.commit()
    response = client.post(
        "/v1/auth/login",
        json={
            "username": "other",
            "password": "other-password",
            "device_name": "Other Mac",
            "platform": "macos",
        },
    )
    other = response.json()
    assert client.get("/v1/snapshot", headers=headers(other["token"])).json()["receipts"] == []
    conflict = client.post(
        "/v1/sync",
        headers=headers(other["token"]),
        json={
            "cursor": 0,
            "operations": [
                operation(
                    entity_type="todo",
                    entity_id=todo_id,
                    field="text",
                    value="越权修改",
                )
            ],
        },
    )
    assert conflict.status_code == 409


def test_equal_edit_times_use_device_id_as_stable_tie_breaker(client):
    first = login(client, "First", "macos")
    second = login(client, "Second", "ios")
    devices = sorted([first, second], key=lambda item: item["device_id"], reverse=True)
    winner, loser = devices
    todo_id = str(uuid.uuid4())
    common = {
        "entity_type": "todo",
        "entity_id": todo_id,
        "field": "text",
        "at": BASE_TIME,
        "sequence": 7,
    }
    send(client, winner["token"], 0, [operation(**common, value="稳定结果")])
    result = send(client, loser["token"], 0, [operation(**common, value="不应覆盖")])
    assert result["operation_results"][0]["reason"] == "older_version"
    item = client.get("/v1/snapshot", headers=headers(first["token"])).json()[
        "receipts"
    ][0]["sections"][0]["items"][0]
    assert item["text"] == "稳定结果"


def test_pruning_advances_reset_boundary(session_factory, client):
    device = login(client)
    created = send(
        client,
        device["token"],
        0,
        [operation(entity_type="receipt", entity_id=DAY, field="brand", value="STUB")],
    )
    with session_factory() as db:
        change = db.scalar(select(ChangeLog))
        change.created_at = utcnow() - timedelta(days=91)
        db.commit()
    prune_changes(90, session_factory)
    with session_factory() as db:
        user = db.scalar(select(User).where(User.username == "owner"))
        assert user.compacted_through_sequence == created["cursor"]
        assert db.scalar(select(func.count(ChangeLog.sequence))) == 0
    response = send(client, device["token"], 0, [])
    assert response["reset_required"] is True
