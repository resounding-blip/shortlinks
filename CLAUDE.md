# Saalwerk link shortener

A FastAPI link shortener for Saalwerk. `POST /links` takes a long address and answers a short code; `GET /{code}` redirects to that address. Links live in memory, so they are lost when the app stops.

## Rules

- **Synchronous code.** Routes are plain `def`, never `async def`.
- **Use `uv`, never `pip`.** Add a package with `uv add`, run anything with `uv run`.
- **Run the app with `uv run uvicorn app.main:app --reload`**, never `fastapi dev`: that command only exists with `fastapi[standard]`, which this project doesn't install.
- **I write the test cases; you write the code that passes them.** Don't add, remove or weaken a test without asking me.
- **Tests:** pytest with plain `assert` and FastAPI's `TestClient`. No mocking, no `dependency_overrides`.
- **Show evidence.** Run `uv run pytest` and show me the command and its output before you say something is done.
- **Plan before code**, in plan mode, and keep each change small: one branch and one pull request per change.

## Running it

- App: `uv run uvicorn app.main:app --reload`
- Tests: `uv run pytest`
