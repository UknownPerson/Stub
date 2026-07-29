from __future__ import annotations

import math
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from .models import (
    ChangeLog,
    DeviceSession,
    FieldVersion,
    Receipt,
    Section,
    TodoItem,
    User,
)
from .schemas import (
    ChangeResponse,
    EntityType,
    OperationResult,
    ReceiptSnapshot,
    SectionKind,
    SectionSnapshot,
    SnapshotResponse,
    SyncOperation,
    SyncRequest,
    SyncResponse,
    TodoSnapshot,
)

DEFAULT_SECTIONS = {
    "mustDo": ("T1", "MUST DO", 0),
    "tryTodo": ("T2", "TRY TODO", 1),
    "routine": ("Routine", "Habits", 2),
}
SHANGHAI = ZoneInfo("Asia/Shanghai")
ALLOWED_FIELDS = {
    EntityType.receipt: {"brand", "subtitle", "slogan"},
    EntityType.section: {"title", "subtitle", "position"},
    EntityType.todo: {
        "section_kind", "text", "detail", "is_completed",
        "progress", "position", "deleted",
    },
}
MAX_FUTURE_CLOCK_SKEW = timedelta(minutes=5)
MAX_SYNC_CHANGES = 500
MAX_POSITION_MAGNITUDE = 1_000_000


def _normalise_timestamp(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _version_tuple(timestamp: datetime, sequence: int, device_id: str) -> tuple:
    return (_normalise_timestamp(timestamp), sequence, device_id)


def _validate_operation(operation: SyncOperation) -> Any:
    if operation.client_timestamp.astimezone(SHANGHAI).date() != operation.day:
        raise HTTPException(
            422,
            "Operation day must match its Asia/Shanghai edit date",
        )
    if _normalise_timestamp(operation.client_timestamp) > (
        datetime.now(timezone.utc) + MAX_FUTURE_CLOCK_SKEW
    ):
        raise HTTPException(422, "client_timestamp is too far in the future")
    if operation.field_name not in ALLOWED_FIELDS[operation.entity_type]:
        raise HTTPException(422, f"Unsupported field for {operation.entity_type}")

    value = operation.value
    if operation.entity_type is EntityType.receipt:
        if operation.entity_id != operation.day.isoformat():
            raise HTTPException(422, "Receipt entity_id must equal day")
        limit = 200 if operation.field_name == "brand" else 300
        if not isinstance(value, str) or len(value) > limit:
            raise HTTPException(422, "Receipt text field is invalid")
    elif operation.entity_type is EntityType.section:
        if operation.entity_id not in DEFAULT_SECTIONS:
            raise HTTPException(422, "Unknown section")
        if operation.field_name in {"title", "subtitle"}:
            limit = 120 if operation.field_name == "title" else 160
            if not isinstance(value, str) or len(value) > limit:
                raise HTTPException(422, "Section text field is invalid")
        elif not isinstance(value, int) or isinstance(value, bool):
            raise HTTPException(422, "Section position must be an integer")
        elif abs(value) > MAX_POSITION_MAGNITUDE:
            raise HTTPException(422, "Section position is out of range")
    else:
        try:
            uuid.UUID(operation.entity_id)
        except ValueError as error:
            raise HTTPException(422, "Todo entity_id must be a UUID") from error
        if operation.field_name == "section_kind" and value not in DEFAULT_SECTIONS:
            raise HTTPException(422, "Unknown section")
        if operation.field_name in {"text", "detail"}:
            limit = 500 if operation.field_name == "text" else 300
            if not isinstance(value, str) or len(value) > limit:
                raise HTTPException(422, "Todo text field is invalid")
        if operation.field_name in {"is_completed", "deleted"} and not isinstance(value, bool):
            raise HTTPException(422, "Todo boolean field is invalid")
        if operation.field_name in {"progress", "position"}:
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                raise HTTPException(422, "Todo numeric field is invalid")
            if not math.isfinite(float(value)):
                raise HTTPException(422, "Todo numeric field must be finite")
            if operation.field_name == "progress" and not 0 <= float(value) <= 1:
                raise HTTPException(422, "Progress must be between 0 and 1")
            if operation.field_name == "position" and abs(float(value)) > MAX_POSITION_MAGNITUDE:
                raise HTTPException(422, "Todo position is out of range")
    return value


def _ensure_receipt(db: Session, user_id: str, day) -> Receipt:
    receipt = db.scalar(select(Receipt).where(Receipt.user_id == user_id, Receipt.day == day))
    if receipt:
        return receipt
    receipt = Receipt(user_id=user_id, day=day)
    db.add(receipt)
    db.flush()
    for kind, (title, subtitle, position) in DEFAULT_SECTIONS.items():
        db.add(
            Section(
                receipt_id=receipt.id,
                kind=kind,
                title=title,
                subtitle=subtitle,
                position=position,
            )
        )
    db.flush()
    return receipt


def _section(db: Session, receipt_id: str, kind: str) -> Section:
    section = db.scalar(
        select(Section).where(Section.receipt_id == receipt_id, Section.kind == kind)
    )
    if section is None:
        raise RuntimeError("Receipt is missing a required section")
    return section


def _entity_key(operation: SyncOperation) -> str:
    if operation.entity_type is EntityType.receipt:
        return operation.day.isoformat()
    if operation.entity_type is EntityType.section:
        return f"{operation.day.isoformat()}:{operation.entity_id}"
    return operation.entity_id


def _apply_value(
    db: Session,
    user_id: str,
    operation: SyncOperation,
    value: Any,
) -> tuple[bool, str | None]:
    receipt = _ensure_receipt(db, user_id, operation.day)
    if operation.entity_type is EntityType.receipt:
        setattr(receipt, operation.field_name, value)
        return True, None
    if operation.entity_type is EntityType.section:
        setattr(_section(db, receipt.id, operation.entity_id), operation.field_name, value)
        return True, None

    todo = db.get(TodoItem, operation.entity_id)
    if todo and todo.user_id != user_id:
        raise HTTPException(409, "Todo ID belongs to another account")
    if not todo:
        default_section = _section(db, receipt.id, "mustDo")
        todo = TodoItem(
            id=operation.entity_id,
            user_id=user_id,
            receipt_id=receipt.id,
            section_id=default_section.id,
        )
        db.add(todo)
        db.flush()
    if todo.receipt_id != receipt.id:
        raise HTTPException(409, "Todo ID belongs to another receipt")
    if todo.deleted and operation.field_name != "deleted":
        return False, "deleted"
    if operation.field_name == "deleted":
        if value is not True:
            return False, "delete_is_terminal"
        todo.deleted = True
    elif operation.field_name == "section_kind":
        todo.section_id = _section(db, receipt.id, value).id
    else:
        setattr(todo, operation.field_name, value)
    return True, None


def apply_operation(
    db: Session,
    user: User,
    device: DeviceSession,
    operation: SyncOperation,
) -> OperationResult:
    duplicate = db.scalar(
        select(ChangeLog).where(
            ChangeLog.user_id == user.id,
            ChangeLog.operation_id == operation.operation_id,
        )
    )
    if duplicate:
        return OperationResult(
            operation_id=operation.operation_id,
            sequence=duplicate.sequence,
            applied=duplicate.applied,
            reason=duplicate.reason,
        )

    value = _validate_operation(operation)
    key = _entity_key(operation)
    version = db.scalar(
        select(FieldVersion).where(
            FieldVersion.user_id == user.id,
            FieldVersion.entity_type == operation.entity_type.value,
            FieldVersion.entity_key == key,
            FieldVersion.field_name == operation.field_name,
        )
    )
    incoming = _version_tuple(
        operation.client_timestamp, operation.client_sequence, device.id
    )
    current = (
        _version_tuple(version.client_timestamp, version.client_sequence, version.device_id)
        if version else None
    )

    delete_wins = (
        operation.entity_type is EntityType.todo
        and operation.field_name == "deleted"
        and value is True
    )
    applied = delete_wins or current is None or incoming > current
    reason = None if applied else "older_version"
    if applied:
        applied, reason = _apply_value(db, user.id, operation, value)
    if applied:
        if version is None:
            version = FieldVersion(
                user_id=user.id,
                entity_type=operation.entity_type.value,
                entity_key=key,
                field_name=operation.field_name,
                client_timestamp=_normalise_timestamp(operation.client_timestamp),
                client_sequence=operation.client_sequence,
                device_id=device.id,
            )
            db.add(version)
        else:
            version.client_timestamp = _normalise_timestamp(operation.client_timestamp)
            version.client_sequence = operation.client_sequence
            version.device_id = device.id

    change = ChangeLog(
        user_id=user.id,
        operation_id=operation.operation_id,
        device_id=device.id,
        entity_type=operation.entity_type.value,
        entity_key=key,
        day=operation.day,
        field_name=operation.field_name,
        value=value,
        client_timestamp=_normalise_timestamp(operation.client_timestamp),
        client_sequence=operation.client_sequence,
        applied=applied,
        reason=reason,
    )
    db.add(change)
    db.flush()
    return OperationResult(
        operation_id=operation.operation_id,
        sequence=change.sequence,
        applied=applied,
        reason=reason,
    )


def sync(db: Session, user: User, device: DeviceSession, request: SyncRequest) -> SyncResponse:
    # Serializing an account's batch prevents duplicate daily receipts and
    # field-version races when two devices sync at the same moment.
    locked_user = db.scalar(select(User).where(User.id == user.id).with_for_update())
    if locked_user is None:
        raise RuntimeError("Authenticated user disappeared during sync")
    user = locked_user
    results = [apply_operation(db, user, device, operation) for operation in request.operations]
    db.flush()
    max_sequence = db.scalar(
        select(func.coalesce(func.max(ChangeLog.sequence), 0)).where(ChangeLog.user_id == user.id)
    )
    reset_required = request.cursor < user.compacted_through_sequence
    changes: list[ChangeResponse] = []
    if not reset_required:
        rows = db.scalars(
            select(ChangeLog)
            .where(
                ChangeLog.user_id == user.id,
                ChangeLog.sequence > request.cursor,
                ChangeLog.applied.is_(True),
            )
            .order_by(ChangeLog.sequence)
            .limit(MAX_SYNC_CHANGES)
        )
        changes = [
            ChangeResponse(
                sequence=row.sequence,
                operation_id=row.operation_id,
                device_id=row.device_id,
                entity_type=EntityType(row.entity_type),
                entity_id=(
                    row.day.isoformat()
                    if row.entity_type == EntityType.receipt.value
                    else row.entity_key.rsplit(":", 1)[-1]
                    if row.entity_type == EntityType.section.value
                    else row.entity_key
                ),
                day=row.day,
                field_name=row.field_name,
                value=row.value,
                client_timestamp=row.client_timestamp,
                client_sequence=row.client_sequence,
            )
            for row in rows
        ]
    response_cursor = changes[-1].sequence if changes else max_sequence
    return SyncResponse(
        operation_results=results,
        changes=changes,
        cursor=response_cursor,
        reset_required=reset_required,
        server_day=datetime.now(SHANGHAI).date(),
    )


def snapshot(db: Session, user: User) -> SnapshotResponse:
    receipts = db.scalars(
        select(Receipt)
        .where(Receipt.user_id == user.id)
        .options(selectinload(Receipt.sections).selectinload(Section.items))
        .order_by(Receipt.day)
    ).unique()
    payload = []
    for receipt in receipts:
        sections = []
        for section in sorted(receipt.sections, key=lambda item: (item.position, item.kind)):
            items = [
                TodoSnapshot(
                    id=item.id,
                    text=item.text,
                    detail=item.detail,
                    is_completed=item.is_completed,
                    progress=item.progress,
                    position=item.position,
                )
                for item in sorted(
                    (item for item in section.items if not item.deleted),
                    key=lambda item: (item.position, item.id),
                )
            ]
            sections.append(
                SectionSnapshot(
                    kind=SectionKind(section.kind),
                    title=section.title,
                    subtitle=section.subtitle,
                    position=section.position,
                    items=items,
                )
            )
        payload.append(
            ReceiptSnapshot(
                day=receipt.day,
                brand=receipt.brand,
                subtitle=receipt.subtitle,
                slogan=receipt.slogan,
                sections=sections,
            )
        )
    cursor = db.scalar(
        select(func.coalesce(func.max(ChangeLog.sequence), 0)).where(ChangeLog.user_id == user.id)
    )
    return SnapshotResponse(
        cursor=cursor,
        server_day=datetime.now(SHANGHAI).date(),
        receipts=payload,
    )
