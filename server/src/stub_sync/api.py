from __future__ import annotations

import os
from datetime import timedelta, timezone

from fastapi import Depends, FastAPI, Header, HTTPException, Request, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from .database import get_db
from .middleware import RequestBodyLimitMiddleware, SecurityHeadersMiddleware
from .models import DeviceSession, User, utcnow
from .schemas import (
    DeviceResponse,
    HealthResponse,
    LoginRequest,
    LoginResponse,
    SnapshotResponse,
    SyncRequest,
    SyncResponse,
)
from .security import (
    DUMMY_PASSWORD_HASH,
    create_session_token,
    hash_password,
    hash_token,
    login_rate_limiter,
    password_hash_needs_rehash,
    verify_password,
)
from .sync_service import snapshot, sync

IS_PRODUCTION = os.getenv("STUB_ENVIRONMENT") == "production"
MAX_REQUEST_BODY_BYTES = 1_048_576
SESSION_IDLE_LIFETIME = timedelta(days=180)

app = FastAPI(
    title="Stub Sync API",
    version="1.0.0",
    docs_url=None if IS_PRODUCTION else "/docs",
    redoc_url=None if IS_PRODUCTION else "/redoc",
    openapi_url=None if IS_PRODUCTION else "/openapi.json",
)
app.add_middleware(RequestBodyLimitMiddleware, max_bytes=MAX_REQUEST_BODY_BYTES)
app.add_middleware(SecurityHeadersMiddleware, production=IS_PRODUCTION)


def current_device(
    authorization: str | None = Header(default=None),
    db: Session = Depends(get_db),
) -> DeviceSession:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Missing bearer token")
    token = authorization.removeprefix("Bearer ").strip()
    device = db.scalar(
        select(DeviceSession).where(DeviceSession.token_hash == hash_token(token))
    )
    now = utcnow()
    last_seen = None
    if device:
        last_seen = device.last_seen_at
        if last_seen.tzinfo is None:
            last_seen = last_seen.replace(tzinfo=timezone.utc)
    expired = bool(last_seen and last_seen < now - SESSION_IDLE_LIFETIME)
    if not device or device.revoked_at is not None or expired or not device.user.is_active:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid or revoked session")
    device.last_seen_at = now
    return device


@app.get("/health", response_model=HealthResponse)
def health(db: Session = Depends(get_db)) -> HealthResponse:
    db.execute(select(1))
    return HealthResponse(status="ok")


@app.post("/v1/auth/login", response_model=LoginResponse)
def login(
    request: LoginRequest,
    http_request: Request,
    db: Session = Depends(get_db),
) -> LoginResponse:
    client_key = http_request.client.host if http_request.client else "unknown"
    retry_after = login_rate_limiter.consume(client_key)
    if retry_after is not None:
        raise HTTPException(
            status.HTTP_429_TOO_MANY_REQUESTS,
            "Too many login attempts",
            headers={"Retry-After": str(retry_after)},
        )
    user = db.scalar(select(User).where(User.username == request.username))
    candidate_hash = user.password_hash if user and user.is_active else DUMMY_PASSWORD_HASH
    valid_password = verify_password(candidate_hash, request.password)
    if not user or not user.is_active or not valid_password:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid username or password")
    login_rate_limiter.clear(client_key)
    if password_hash_needs_rehash(user.password_hash):
        user.password_hash = hash_password(request.password)
    token = create_session_token()
    device = DeviceSession(
        user_id=user.id,
        device_name=request.device_name,
        platform=request.platform.value,
        token_hash=hash_token(token),
    )
    db.add(device)
    db.commit()
    return LoginResponse(token=token, device_id=device.id, user_id=user.id)


@app.post("/v1/auth/logout", status_code=status.HTTP_204_NO_CONTENT)
def logout(
    device: DeviceSession = Depends(current_device),
    db: Session = Depends(get_db),
) -> None:
    device.revoked_at = utcnow()
    db.commit()


@app.get("/v1/devices", response_model=list[DeviceResponse])
def devices(
    current: DeviceSession = Depends(current_device),
    db: Session = Depends(get_db),
) -> list[DeviceResponse]:
    rows = db.scalars(
        select(DeviceSession)
        .where(
            DeviceSession.user_id == current.user_id,
            DeviceSession.revoked_at.is_(None),
        )
        .order_by(DeviceSession.created_at)
    )
    result = [
        DeviceResponse(
            id=row.id,
            device_name=row.device_name,
            platform=row.platform,
            created_at=row.created_at,
            last_seen_at=row.last_seen_at,
            is_current=row.id == current.id,
        )
        for row in rows
    ]
    db.commit()
    return result


@app.delete("/v1/devices/{device_id}", status_code=status.HTTP_204_NO_CONTENT)
def revoke_device(
    device_id: str,
    current: DeviceSession = Depends(current_device),
    db: Session = Depends(get_db),
) -> None:
    if device_id == current.id:
        raise HTTPException(status.HTTP_409_CONFLICT, "Use logout for the current device")
    target = db.scalar(
        select(DeviceSession).where(
            DeviceSession.id == device_id,
            DeviceSession.user_id == current.user_id,
            DeviceSession.revoked_at.is_(None),
        )
    )
    if not target:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Device not found")
    target.revoked_at = utcnow()
    db.commit()


@app.post("/v1/sync", response_model=SyncResponse)
def synchronize(
    request: SyncRequest,
    current: DeviceSession = Depends(current_device),
    db: Session = Depends(get_db),
) -> SyncResponse:
    response = sync(db, current.user, current, request)
    db.commit()
    return response


@app.get("/v1/snapshot", response_model=SnapshotResponse)
def get_snapshot(
    current: DeviceSession = Depends(current_device),
    db: Session = Depends(get_db),
) -> SnapshotResponse:
    response = snapshot(db, current.user)
    db.commit()
    return response
