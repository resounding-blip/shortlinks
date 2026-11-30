import secrets
import string

from fastapi import FastAPI, HTTPException
from fastapi.responses import RedirectResponse
from pydantic import BaseModel, HttpUrl

ALPHABET = string.ascii_letters + string.digits

app = FastAPI()

links: dict[str, str] = {}


class Link(BaseModel):
    url: HttpUrl


def make_code():
    return "".join(secrets.choice(ALPHABET) for _ in range(6))


@app.post("/links", status_code=201)
def create_link(link: Link):
    code = make_code()
    while code in links:
        code = make_code()
    links[code] = str(link.url)
    return {"code": code}


@app.get("/{code}")
def follow_link(code: str):
    if code not in links:
        raise HTTPException(status_code=404, detail="Link not found")
    return RedirectResponse(links[code])
