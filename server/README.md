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

Resetting a password revokes every active device session. Device sessions also
expire after 180 days without use.

## Security controls

- SQLAlchemy expressions bind all external values; no endpoint constructs SQL
  from request strings.
- Login attempts are limited per trusted client address to five attempts per
  five minutes. Production therefore runs behind the loopback-only Caddy proxy
  with `FORWARDED_ALLOW_IPS=*`; do not expose the container port directly.
- Request bodies are limited to 1 MiB, sync uploads to 500 operations, and sync
  downloads to 500 changes per page.
- Production disables OpenAPI documentation and runs the API with a read-only
  root filesystem, no Linux capabilities, `no-new-privileges`, and a PID limit.
- The production Caddy site block is recorded in `Caddyfile.stub`.

`Dockerfile.source-overlay` is only for a package-registry outage. It replaces
the audited source over an already accepted dependency image and must be given
that exact accepted image as `BASE_IMAGE`; it is not a general dependency
upgrade path.

Run the repeatable audit checks from the repository root:

```sh
server/.venv/bin/pytest server -q
server/.venv/bin/python -m compileall -q server/src server/scripts
```

The complete threat boundaries, findings, and production verification are in
`../docs/security.md`.
