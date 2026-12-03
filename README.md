# link-shortener

A FastAPI link shortener for Saalwerk, a live-events company. Staff send a long address to the app and get back a short code to print on a poster QR code or put in a ticket SMS; anyone who opens the short link is redirected to the long address. Links are kept in PostgreSQL, run beside the app with Docker Compose, so they survive a restart.

## What each file is for

| File | What it is for |
| --- | --- |
| `app/main.py` | The app: `POST /links` makes a short code for an address, `GET /{code}` redirects to it |
| `tests/` | The pytest tests for the two routes, run against the `links_test` database |
| `schema.sql` | The `links` table; the app runs it at startup, and it changes nothing if the table is there |
| `compose.yaml` | Runs the app and PostgreSQL 18 together: `app`, built from the `Dockerfile`, and `db`, with its data in a named volume |
| `create-test-database.sql` | Makes the `links_test` database for the tests; PostgreSQL runs it only when its volume is empty |
| `.env.example` | The shape of `.env` and `.env.test`, with no real password. Copy it; the copies are never committed |
| `check-build-works.sh` | Checks the whole build in one go: runs the tests, builds the image, starts a container that makes a short link and redirects it, then checks that a new container has lost the link. Needs Docker Desktop running |
| `pyproject.toml` | The project's name, description, Python version, dependencies, the pinned uv version and pytest settings |
| `uv.lock` | The exact version of every package, so every machine installs the same set |
| `.python-version` | Tells uv which Python to use (3.15) |
| `.gitignore` | Keeps the virtual environment, caches, personal settings and the `.env` files out of git |
| `Dockerfile` | The steps that build the app's container image |
| `.dockerignore` | Keeps the laptop's virtual environment, caches, git history, personal Claude Code settings and the `.env` files out of the image |
| `.claude/settings.json` | Shared Claude Code settings for this project |
| `CLAUDE.md` | My rules for Claude Code when it works on this project |
| `README.md` | This file |

## Run it from nothing

You need Docker Desktop running and uv 0.13.10. Check with:

```
uv --version
```

Make `.env` from `.env.example`, and set `POSTGRES_PASSWORD` to a password of letters and digits only, at least 16 of them. If the laptop already uses port 5432 or 8000, set `DB_PORT` or `APP_PORT` there too:

```
cp .env.example .env
```

Build the app's image and start the app and the database. Compose waits for the database's healthcheck before it starts the app:

```
docker compose up --build
```

Add `-d` to get the terminal back; `docker compose ps` shows what runs and `docker compose logs app` shows the app's output.

Open <http://127.0.0.1:8000/docs> to see both routes and try them in the browser.

In a second terminal, create a link. The answer is its code:

```
curl -X POST http://127.0.0.1:8000/links -H "Content-Type: application/json" -d '{"url": "https://www.python.org/downloads/"}'
```

```
{"code":"aB3x9Z"}
```

Open the short link, using your own code, in the browser at `http://127.0.0.1:8000/aB3x9Z`, or see the redirect with curl:

```
curl -i http://127.0.0.1:8000/aB3x9Z
```

The answer is `307 Temporary Redirect` with `location: https://www.python.org/downloads/`. An unknown code answers `404`.

Stop everything with:

```
docker compose down
```

The links are kept in the `db-data` volume, so after `docker compose up` the same code still redirects. Only `docker compose down -v`, which removes the volume too, loses them.

Look inside the database:

```
docker compose exec db psql -U links -d links -c 'SELECT count(*) FROM links;'
```

## Run the tests

The tests use the `links_test` database inside the same `db` container. Make `.env.test` with one line, using the password and `DB_PORT` from `.env`:

```
DATABASE_URL=postgresql://links:<the same password>@localhost:5432/links_test
```

Start the stack, then run pytest with that file:

```
docker compose up -d
uv run --env-file .env.test pytest
```

Test links pile up in `links_test`; that is expected, and `docker compose down -v` clears them along with everything else.

## Check the whole build

You need Docker Desktop running. Then:

```
./check-build-works.sh
```

It runs the tests, builds the image, starts a container on port 8765, makes a link and follows it, then checks that a new container has lost the link. Its last line says `PASS` or `FAIL`, and a `FAIL` says what to fix.
