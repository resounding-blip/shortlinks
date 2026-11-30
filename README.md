# link-shortener

A FastAPI link shortener for Saalwerk, a live-events company. By the end of week 1, staff will be able to send a long address to the app and get back a short code to print on a poster QR code or put in a ticket SMS; anyone who opens the short link is redirected to the long address. Links are kept in memory, so they are lost when the app stops. This first version is only the project scaffold: the dependencies, settings and rules the code will be built on.

## What each file is for

| File | What it is for |
| --- | --- |
| `pyproject.toml` | The project's name, description, Python version, dependencies, the pinned uv version and pytest settings |
| `uv.lock` | The exact version of every package, so every machine installs the same set |
| `.python-version` | Tells uv which Python to use (3.15) |
| `.gitignore` | Keeps the virtual environment, caches and personal settings out of git |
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
