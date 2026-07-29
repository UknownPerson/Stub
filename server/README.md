# Stub Sync

Phase A implementation of the self-hosted Stub sync API. It provides owner
account login, revocable per-device sessions, field-level offline operations,
snapshots, and a 90-day incremental change log.

## Local development

```sh
python3 -m venv .venv
.venv/bin/pip install -e '.[test]'
.venv/bin/alembic upgrade head
.venv/bin/pytest
```

Tests use an isolated SQLite database. Production uses PostgreSQL through
`compose.yml`; copy `.env.example` to `.env` and replace every placeholder
before starting it.

## Administration

```sh
.venv/bin/stub-sync-admin create-user OWNER
.venv/bin/stub-sync-admin reset-password OWNER
.venv/bin/stub-sync-admin prune-changes
```

Passwords are prompted without echo. The service never stores plaintext
passwords or device tokens.
