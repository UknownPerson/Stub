ARG PYTHON_IMAGE=python:3.13-slim
FROM ${PYTHON_IMAGE}

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY pyproject.toml README.md alembic.ini ./
COPY alembic ./alembic
COPY src ./src
RUN pip install --no-cache-dir .

USER 65532:65532
EXPOSE 8000
CMD ["sh", "-c", "alembic upgrade head && exec uvicorn stub_sync.api:app --host 0.0.0.0 --port 8000 --proxy-headers"]
