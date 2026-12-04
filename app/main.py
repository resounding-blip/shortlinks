import os
import secrets
import string
from contextlib import asynccontextmanager
from pathlib import Path

import psycopg
from fastapi import FastAPI, HTTPException
from fastapi.responses import RedirectResponse
from pydantic import BaseModel, HttpUrl

# Fails at once, by name, if the address of the database is missing
DATABASE_URL = os.environ["DATABASE_URL"]

# schema.sql sits in the repo root, one folder above this file's app/ folder
SCHEMA = Path(__file__).parent.parent / "schema.sql"

ALPHABET = string.ascii_letters + string.digits


# The app's one async def: FastAPI's lifespan accepts no other kind
@asynccontextmanager
async def lifespan(app):
    # Make the table before the first request, if it isn't there yet
    with psycopg.connect(DATABASE_URL) as conn:
        # 4711 is used only here: copies take turns until this with block commits
        conn.execute("SELECT pg_advisory_xact_lock(4711)")
        conn.execute(SCHEMA.read_text())
    yield


app = FastAPI(lifespan=lifespan)


class Link(BaseModel):
    url: HttpUrl


def make_code():
    return "".join(secrets.choice(ALPHABET) for _ in range(6))


@app.post("/links", status_code=201)
def create_link(link: Link):
    with psycopg.connect(DATABASE_URL) as conn:
        # A code that is taken inserts nothing, so try a new one
        while True:
            row = conn.execute(
                "INSERT INTO links (code, url) VALUES (%s, %s)"
                " ON CONFLICT (code) DO NOTHING RETURNING code",
                (make_code(), str(link.url)),
            ).fetchone()
            if row:
                break
    return {"code": row[0]}


# Above /{code}, which would otherwise read "health" as a code. It checks
# nothing else: if it failed with the database, every copy would leave at once
@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/{code}")
def follow_link(code: str):
    with psycopg.connect(DATABASE_URL) as conn:
        row = conn.execute("SELECT url FROM links WHERE code = %s", (code,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="Link not found")
    return RedirectResponse(row[0])
