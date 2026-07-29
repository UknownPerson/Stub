from __future__ import annotations

from datetime import timezone

from fastapi import Depends, FastAPI, Header, HTTPException, status
from sqlalchemy import select, text
from sqlalchemy.orm import Session

from .database import get_db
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
from .security import create_session_token, hash_token, verify_password
from .sync_service import snapshot, sync

app = FastAPI(title="Stub Sync API", version="1.0.0")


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
    if not device or device.revoked_at is not None or not device.user.is_active:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid or revoked session")
    device.last_seen_at = utcnow()
    return device


@app.get("/health", response_model=HealthResponse)
def health(db: Session = Depends(get_db)) -> HealthResponse:
    db.execute(text("SELECT 1"))
    return HealthResponse(status="ok")


@app.post("/v1/auth/login", response_model=LoginResponse)
def login(request: LoginRequest, db: Session = Depends(get_db)) -> LoginResponse:
    user = db.scalar(select(User).where(User.username == request.username))
    if not user or not user.is_active or not verify_password(user.password_hash, request.password):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid username or password")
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
