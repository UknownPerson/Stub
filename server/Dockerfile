ARG PYTHON_IMAGE=python:3.13.9-slim
FROM ${PYTHON_IMAGE}

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY pyproject.toml README.md alembic.ini ./
COPY alembic ./alembic
COPY src ./src
RUN python -m pip install --no-cache-dir --upgrade "pip==26.1.2" \
    && python -m pip install --no-cache-dir --no-compile .

USER 65532:65532
EXPOSE 8000
CMD ["sh", "-c", "alembic upgrade head && exec uvicorn stub_sync.api:app --host 0.0.0.0 --port 8000 --proxy-headers --no-server-header"]
