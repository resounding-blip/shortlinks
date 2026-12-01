# link-shortener

A FastAPI link shortener for Saalwerk, a live-events company. Staff send a long address to the app and get back a short code to print on a poster QR code or put in a ticket SMS; anyone who opens the short link is redirected to the long address. Links are kept in memory, so they are lost when the app stops.

## What each file is for

| File | What it is for |
| --- | --- |
| `app/main.py` | The app: `POST /links` makes a short code for an address, `GET /{code}` redirects to it |
| `tests/` | The pytest tests for the two routes |
| `check-build-works.sh` | Checks the whole build in one go: runs the tests, builds the image, starts a container that makes a short link and redirects it, then checks that a new container has lost the link. Needs Docker Desktop running |
| `pyproject.toml` | The project's name, description, Python version, dependencies, the pinned uv version and pytest settings |
| `uv.lock` | The exact version of every package, so every machine installs the same set |
| `.python-version` | Tells uv which Python to use (3.15) |
| `.gitignore` | Keeps the virtual environment, caches and personal settings out of git |
| `Dockerfile` | The steps that build the app's container image |
| `.dockerignore` | Keeps the laptop's virtual environment, caches, git history and personal Claude Code settings out of the image |
| `.claude/settings.json` | Shared Claude Code settings for this project |
| `CLAUDE.md` | My rules for Claude Code when it works on this project |
| `README.md` | This file |

## Run it from nothing

You need uv 0.13.10. Check with:

```
uv --version
```

Then install Python and every dependency into `.venv`:

```
uv sync
```

Start the app; `--reload` restarts it when you change the code:

```
uv run uvicorn app.main:app --reload
```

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

Run the tests:

```
uv run pytest
```

## Run it in a container

You need Docker Desktop running. Build the image:

```
docker build -t link-shortener .
```

Start a container from it, with the laptop's port 8000 sent to the app's port 8000 inside:

```
docker run --rm -p 8000:8000 link-shortener
```

Open <http://127.0.0.1:8000/docs>, as before. Each new container starts with no links, because they are kept in memory inside the container that made them.

## Check the whole build

You need Docker Desktop running. Then:

```
./check-build-works.sh
```

It runs the tests, builds the image, starts a container on port 8765, makes a link and follows it, then checks that a new container has lost the link. Its last line says `PASS` or `FAIL`, and a `FAIL` says what to fix.
