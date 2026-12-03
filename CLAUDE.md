# Saalwerk link shortener

A FastAPI link shortener for Saalwerk. `POST /links` takes a long address and answers a short code; `GET /{code}` redirects to that address. Links live in PostgreSQL, run beside the app with Docker Compose, so they survive `docker compose down`; only `docker compose down -v` loses them.

## Rules

- **Synchronous code.** Routes are plain `def`, never `async def`. The startup `lifespan` is the one `async def`, because FastAPI accepts no other kind.
- **Secrets stay out of sight.** The database password lives only in `.env` and `.env.test`. They are never committed, read or printed, and never run `docker compose config`, because it prints the password.
- **Use `uv`, never `pip`.** Add a package with `uv add`, run anything on the laptop with `uv run`.
- **Run the app only with Docker Compose**, never `uv run uvicorn` or `fastapi dev`: a second way to run it would need a second `DATABASE_URL`.
- **I write the test cases; you write the code that passes them.** Don't add, remove or weaken a test without asking me.
- **Tests:** pytest with plain `assert` and FastAPI's `TestClient`. No mocking, no `dependency_overrides`.
- **Show evidence.** Run `uv run pytest` and show me the command and its output before you say something is done. My project settings point it at `.env.test` through `UV_ENV_FILE`; never add `--env-file`, which the settings refuse.
- **Plan before code**, in plan mode, and keep each change small: one branch and one pull request per change.
- **The container starts the app with `/app/.venv/bin/uvicorn` and `--host 0.0.0.0`, never `uv run`.** As the non-root user, `uv run` tries to install the dev dependencies into the root-owned `.venv` and fails; without `0.0.0.0`, the laptop can't reach the app.

## Running it

- App and database: `docker compose up -d --build`; stop with `docker compose down` (keeps the links) or `docker compose down -v` (loses them)
- Tests: `docker compose up -d` first, then `uv run pytest`, which my settings point at `.env.test` through `UV_ENV_FILE`; never add `--env-file`, which the settings refuse
- Look inside the database: `docker compose exec db psql -U links -d links`
- Logs: `docker compose logs app` or `docker compose logs db`
