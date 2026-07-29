from __future__ import annotations

import argparse
import getpass
from datetime import timedelta

from sqlalchemy import delete, func, select, update

from .database import SessionLocal
from .models import ChangeLog, DeviceSession, User, utcnow
from .security import hash_password


def _password() -> str:
    first = getpass.getpass("Password: ")
    second = getpass.getpass("Confirm password: ")
    if len(first) < 8:
        raise SystemExit("Password must be at least 8 characters")
    if first != second:
        raise SystemExit("Passwords do not match")
    return first


def create_user(username: str) -> None:
    with SessionLocal() as db:
        if db.scalar(select(User).where(User.username == username)):
            raise SystemExit(f"User already exists: {username}")
        db.add(User(username=username, password_hash=hash_password(_password())))
        db.commit()


def reset_password(username: str, session_factory=SessionLocal) -> None:
    with session_factory() as db:
        user = db.scalar(select(User).where(User.username == username))
        if not user:
            raise SystemExit(f"Unknown user: {username}")
        user.password_hash = hash_password(_password())
        # Password reset is the account-recovery boundary; a previously stolen
        # device bearer token must not remain valid afterwards.
        db.execute(
            update(DeviceSession)
            .where(
                DeviceSession.user_id == user.id,
                DeviceSession.revoked_at.is_(None),
            )
            .values(revoked_at=utcnow())
        )
        db.commit()


def prune_changes(days: int, session_factory=SessionLocal) -> None:
    cutoff = utcnow() - timedelta(days=days)
    with session_factory() as db:
        users = db.scalars(select(User)).all()
        for user in users:
            highest = db.scalar(
                select(func.max(ChangeLog.sequence)).where(
                    ChangeLog.user_id == user.id,
                    ChangeLog.created_at < cutoff,
                )
            )
            if highest:
                user.compacted_through_sequence = max(
                    user.compacted_through_sequence, highest
                )
                db.execute(
                    delete(ChangeLog).where(
                        ChangeLog.user_id == user.id,
                        ChangeLog.sequence <= highest,
                    )
                )
        db.commit()


def main() -> None:
    parser = argparse.ArgumentParser(prog="stub-sync-admin")
    subparsers = parser.add_subparsers(dest="command", required=True)
    create = subparsers.add_parser("create-user")
    create.add_argument("username")
    reset = subparsers.add_parser("reset-password")
    reset.add_argument("username")
    prune = subparsers.add_parser("prune-changes")
    prune.add_argument("--days", type=int, default=90)
    args = parser.parse_args()
    if args.command == "create-user":
        create_user(args.username)
    elif args.command == "reset-password":
        reset_password(args.username)
    else:
        prune_changes(args.days)


if __name__ == "__main__":
    main()
