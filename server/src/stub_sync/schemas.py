from __future__ import annotations

from datetime import date, datetime
from enum import StrEnum
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator


class Platform(StrEnum):
    ios = "ios"
    macos = "macos"


class EntityType(StrEnum):
    receipt = "receipt"
    section = "section"
    todo = "todo"


class SectionKind(StrEnum):
    must_do = "mustDo"
    try_todo = "tryTodo"
    routine = "routine"


class LoginRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    username: str = Field(min_length=1, max_length=80)
    password: str = Field(min_length=8, max_length=256)
    device_name: str = Field(min_length=1, max_length=120)
    platform: Platform


class LoginResponse(BaseModel):
    token: str
    device_id: str
    user_id: str


class DeviceResponse(BaseModel):
    id: str
    device_name: str
    platform: Platform
    created_at: datetime
    last_seen_at: datetime
    is_current: bool


class SyncOperation(BaseModel):
    model_config = ConfigDict(extra="forbid")

    operation_id: str = Field(min_length=36, max_length=36)
    entity_type: EntityType
    entity_id: str = Field(min_length=1, max_length=80)
    day: date
    field_name: str = Field(min_length=1, max_length=40)
    value: Any
    client_timestamp: datetime
    client_sequence: int = Field(ge=0, le=2_147_483_647)

    @field_validator("client_timestamp")
    @classmethod
    def require_timezone(cls, value: datetime) -> datetime:
        if value.tzinfo is None:
            raise ValueError("client_timestamp must include a timezone")
        return value

    @field_validator("operation_id")
    @classmethod
    def require_operation_uuid(cls, value: str) -> str:
        from uuid import UUID

        try:
            UUID(value)
        except ValueError as error:
            raise ValueError("operation_id must be a UUID") from error
        return value


class SyncRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    cursor: int = Field(ge=0, le=2_147_483_647)
    operations: list[SyncOperation] = Field(default_factory=list, max_length=500)


class OperationResult(BaseModel):
    operation_id: str
    sequence: int
    applied: bool
    reason: str | None = None


class ChangeResponse(BaseModel):
    sequence: int
    operation_id: str
    device_id: str
    entity_type: EntityType
    entity_id: str
    day: date
    field_name: str
    value: Any
    client_timestamp: datetime
    client_sequence: int


class SyncResponse(BaseModel):
    operation_results: list[OperationResult]
    changes: list[ChangeResponse]
    cursor: int
    reset_required: bool
    server_day: date


class TodoSnapshot(BaseModel):
    id: str
    text: str
    detail: str
    is_completed: bool
    progress: float
    position: float


class SectionSnapshot(BaseModel):
    kind: SectionKind
    title: str
    subtitle: str
    position: int
    items: list[TodoSnapshot]


class ReceiptSnapshot(BaseModel):
    day: date
    brand: str
    subtitle: str
    slogan: str
    sections: list[SectionSnapshot]


class SnapshotResponse(BaseModel):
    cursor: int
    server_day: date
    receipts: list[ReceiptSnapshot]


class HealthResponse(BaseModel):
    status: Literal["ok"]


class ErrorResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")
    detail: str
