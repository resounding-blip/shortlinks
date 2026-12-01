# A pinned Python base image, never latest
FROM python:3.15-slim
# uv from its own image; the tag matches required-version in pyproject.toml
COPY --from=ghcr.io/astral-sh/uv:0.13.10 /uv /uvx /bin/

WORKDIR /app
# Dependencies first, so a code change doesn't redo the slow install
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-dev

# Then the code, and a non-root user to run it
COPY . .
RUN useradd --create-home app
USER app

# The environment's own uvicorn; 0.0.0.0 so the laptop can reach it
CMD ["/app/.venv/bin/uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
