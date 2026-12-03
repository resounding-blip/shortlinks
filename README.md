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
| `.env.example` | The shape of `.env` and `.env.test`, with no real password. `.env` is a copy of it and `.env.test` is made by hand; neither is committed |
| `check-build-works.sh` | Checks the whole build in one go: runs the stack in its own Compose project on ports 8765 and 55433, runs the tests, makes a link and follows it, checks it survives `down` and `up` and that `down -v` loses it. Never touches your own stack or links. Needs Docker Desktop running, and no `.env` |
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

The tests use the `links_test` database inside the same `db` container. Make `.env.test` with two lines, using `DB_PORT` and the password from `.env`. The password stays out of the address, so a failing test never prints it:

```
DATABASE_URL=postgresql://links@localhost:5432/links_test
PGPASSWORD=<the same password>
```

Start the stack, then run pytest with that file:

```
docker compose up -d
uv run --env-file .env.test pytest
```

Claude runs plain `uv run pytest`, because the project's settings point `UV_ENV_FILE` at `.env.test`.

Test links pile up in `links_test`; that is expected, and `docker compose down -v` clears them along with everything else.

## Check the whole build

You need Docker Desktop running; no `.env` is needed. Then:

```
./check-build-works.sh
```

It runs the stack in its own Compose project, `link-shortener-check`, with its own random password, the app on port 8765 and the database on port 55433 (set `CHECK_PORT` or `CHECK_DB_PORT` to change them). It runs the tests, makes a link and follows it, checks that the link survives `down` and `up`, and that `down -v` loses it. Then it removes everything it made. It never touches your own stack or links, so it can run while your stack is up. Its last line says `PASS` or `FAIL`, and a `FAIL` says what to fix.
