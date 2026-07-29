from __future__ import annotations

from collections.abc import Generator

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from stub_sync.api import app
from stub_sync.database import Base, get_db
from stub_sync.models import User
from stub_sync.security import hash_password, login_rate_limiter


@pytest.fixture()
def session_factory():
    engine = create_engine(
        "sqlite+pysqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    Base.metadata.create_all(engine)
    factory = sessionmaker(bind=engine, expire_on_commit=False)
    yield factory
    Base.metadata.drop_all(engine)
    engine.dispose()


@pytest.fixture()
def db(session_factory) -> Generator[Session, None, None]:
    with session_factory() as session:
        yield session


@pytest.fixture()
def owner(db: Session) -> User:
    user = User(username="owner", password_hash=hash_password("correct-horse"))
    db.add(user)
    db.commit()
    return user


@pytest.fixture()
def client(session_factory, owner) -> Generator[TestClient, None, None]:
    login_rate_limiter.reset()

    def override_db():
        with session_factory() as session:
            yield session

    app.dependency_overrides[get_db] = override_db
    with TestClient(app) as test_client:
        yield test_client
    app.dependency_overrides.clear()
    login_rate_limiter.reset()


def login(client: TestClient, name: str = "Mac", platform: str = "macos") -> dict:
    response = client.post(
        "/v1/auth/login",
        json={
            "username": "owner",
            "password": "correct-horse",
            "device_name": name,
            "platform": platform,
        },
    )
    assert response.status_code == 200
    return response.json()


def headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}
