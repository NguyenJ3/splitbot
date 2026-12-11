"""SplitBot: snap a receipt, split it 50/50, push the "Zelle me" amount via ntfy.

Two people sign in with Google. Whoever paid uploads the receipt (or types
the total), confirms the amount, and hits Send. The other person gets an
ntfy push saying how much to Zelle. A running balance is kept in SQLite.
"""

import asyncio
import base64
import io
import os
import re
import sqlite3
from contextlib import closing
from dataclasses import dataclass
from datetime import datetime
from decimal import ROUND_HALF_UP, Decimal, InvalidOperation

import httpx
from authlib.integrations.starlette_client import OAuth, OAuthError
from dotenv import load_dotenv
from fastapi import FastAPI, File, Form, HTTPException, Request, UploadFile
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse, StreamingResponse
from jinja2 import Environment, FileSystemLoader, select_autoescape
from PIL import Image, ImageOps
from pydantic import BaseModel
from starlette.middleware.sessions import SessionMiddleware

load_dotenv()

# ---------------------------------------------------------------- config ---

BASE_URL = os.environ["BASE_URL"].rstrip("/")  # e.g. https://splitbot.tail1234.ts.net
DB_PATH = os.environ.get("DB_PATH", "splitbot.db")
NTFY_URL = os.environ.get("NTFY_URL", "https://ntfy.sh").rstrip("/")
NTFY_TOKEN = os.environ.get("NTFY_TOKEN", "")
MAX_UPLOAD_BYTES = 15 * 1024 * 1024


@dataclass(frozen=True)
class Person:
    email: str
    name: str
    topic: str  # ntfy topic this person is subscribed to on their phone


def _load_people() -> dict[str, Person]:
    # PERSON_1="you@gmail.com|Jade|splitbot-jade-x8k2"   (email|display name|ntfy topic)
    people = {}
    for key in ("PERSON_1", "PERSON_2"):
        email, name, topic = (part.strip() for part in os.environ[key].split("|"))
        people[email.lower()] = Person(email.lower(), name, topic)
    if len(people) != 2:
        raise RuntimeError("PERSON_1 and PERSON_2 must be two different emails")
    return people


PEOPLE = _load_people()


def other(person: Person) -> Person:
    return next(p for p in PEOPLE.values() if p.email != person.email)


# -------------------------------------------------------------- database ---

def db() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn


with closing(db()) as _c, _c:
    _c.execute(
        """CREATE TABLE IF NOT EXISTS entries (
            id INTEGER PRIMARY KEY,
            created_at TEXT NOT NULL,
            kind TEXT NOT NULL CHECK (kind IN ('expense', 'settlement')),
            payer TEXT NOT NULL,          -- email of who paid
            total_cents INTEGER NOT NULL, -- receipt total, or Zelle amount for settlements
            owed_cents INTEGER NOT NULL,  -- how much this entry moves the balance toward payer
            note TEXT
        )"""
    )


def to_cents(value: str) -> int:
    try:
        d = Decimal(value.replace("$", "").replace(",", "").strip())
    except InvalidOperation:
        raise HTTPException(400, "That amount doesn't look like a number.")
    if d <= 0 or d > 100_000:
        raise HTTPException(400, "Amount must be between $0 and $100,000.")
    return int((d * 100).quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def fmt(cents: int) -> str:
    return f"${abs(cents) / 100:,.2f}"


def balance_for(person: Person) -> int:
    """Positive: the other person owes `person`. Negative: `person` owes them."""
    with closing(db()) as conn:
        rows = conn.execute("SELECT payer, owed_cents FROM entries").fetchall()
    return sum(r["owed_cents"] if r["payer"] == person.email else -r["owed_cents"] for r in rows)


def balance_sentence(viewer: Person) -> str:
    bal = balance_for(viewer)
    if bal == 0:
        return "You two are all square."
    if bal > 0:
        return f"{other(viewer).name} owes you {fmt(bal)}."
    return f"You owe {other(viewer).name} {fmt(bal)}."


# ---------------------------------------------------------- live updates ---

class Changes:
    """Counts changes to the ledger so open pages can refresh themselves.

    One process, one replica (SQLite), so an in-memory counter is enough.
    """

    def __init__(self) -> None:
        self.version = 0
        self._cond = asyncio.Condition()

    async def bump(self) -> None:
        async with self._cond:
            self.version += 1
            self._cond.notify_all()

    async def wait(self, seen: int, timeout: float) -> int:
        """Wait until the version differs from `seen`, or the timeout passes."""
        async with self._cond:
            try:
                await asyncio.wait_for(self._cond.wait_for(lambda: self.version != seen), timeout)
            except TimeoutError:
                pass
            return self.version


changes = Changes()
SSE_HEARTBEAT_SECONDS = 15


# ------------------------------------------------------------------ ntfy ---

async def notify(to: Person, title: str, message: str, tags: str = "moneybag") -> None:
    headers = {"Title": title, "Tags": tags, "Click": BASE_URL}  # default priority: high maps to iOS Time Sensitive, which was silenced
    if NTFY_TOKEN:
        headers["Authorization"] = f"Bearer {NTFY_TOKEN}"
    async with httpx.AsyncClient(timeout=10) as client:
        r = await client.post(f"{NTFY_URL}/{to.topic}", content=message.encode(), headers=headers)
        r.raise_for_status()


# ------------------------------------------------------------ receipt OCR ---

class Receipt(BaseModel):
    total: float | None  # final amount paid, incl. tax and tip; None if unreadable
    merchant: str | None


def prepare_image(raw: bytes) -> bytes:
    """Normalize phone photos: fix rotation, convert HEIC/PNG to JPEG, cap size."""
    try:
        import pillow_heif  # optional: lets iPhone HEIC uploads work

        pillow_heif.register_heif_opener()
    except ImportError:
        pass
    img = ImageOps.exif_transpose(Image.open(io.BytesIO(raw))).convert("RGB")
    img.thumbnail((1568, 1568))
    out = io.BytesIO()
    img.save(out, "JPEG", quality=90)
    return out.getvalue()


def read_with_claude(jpeg: bytes) -> Receipt:
    import anthropic

    client = anthropic.Anthropic()
    response = client.beta.messages.parse(
        model="claude-opus-5-5",
        max_tokens=16000,
        output_config={"effort": "low"},
        betas=["server-side-fallback-2026-07-01"],
        fallbacks="default",
        messages=[{
            "role": "user",
            "content": [
                {"type": "image", "source": {
                    "type": "base64", "media_type": "image/jpeg",
                    "data": base64.standard_b64encode(jpeg).decode(),
                }},
                {"type": "text", "text": (
                    "This is a photo of a receipt. Return the final total that was "
                    "actually charged (after tax and tip, not the subtotal) and the "
                    "store name. Use null for anything you can't read."
                )},
            ],
        }],
        output_format=Receipt,
    )
    if response.stop_reason == "refusal" or response.parsed_output is None:
        return Receipt(total=None, merchant=None)
    return response.parsed_output


MONEY = re.compile(r"\$?\s*(\d{1,3}(?:,\d{3})*\.\d{2})")


def read_with_tesseract(jpeg: bytes) -> Receipt:
    import pytesseract

    # --psm 4 = single column of text, which keeps "TOTAL ... 14.38" on one line
    text = pytesseract.image_to_string(ImageOps.grayscale(Image.open(io.BytesIO(jpeg))), config="--psm 4")
    lines = text.splitlines()
    totals = []
    for line in lines:
        low = line.lower()
        if "total" in low and not re.search(r"sub\s*-?\s*total", low):
            totals += [float(m.replace(",", "")) for m in MONEY.findall(line)]
    if not totals:  # no "TOTAL" line found: the biggest number is usually it
        totals = [float(m.replace(",", "")) for m in MONEY.findall(text)]
    merchant = next((l.strip() for l in lines if l.strip()), None)
    return Receipt(total=max(totals) if totals else None, merchant=merchant)


def read_receipt(jpeg: bytes) -> Receipt:
    if os.environ.get("ANTHROPIC_API_KEY"):
        return read_with_claude(jpeg)
    return read_with_tesseract(jpeg)


# ------------------------------------------------------------------- web ---

app = FastAPI(title="SplitBot")
app.add_middleware(
    SessionMiddleware,
    secret_key=os.environ["SESSION_SECRET"],
    https_only=BASE_URL.startswith("https://"),
    same_site="lax",
    max_age=60 * 60 * 24 * 30,
)

oauth = OAuth()
oauth.register(
    name="google",
    client_id=os.environ["GOOGLE_CLIENT_ID"],
    client_secret=os.environ["GOOGLE_CLIENT_SECRET"],
    server_metadata_url="https://accounts.google.com/.well-known/openid-configuration",
    client_kwargs={"scope": "openid email profile"},
)

templates = Environment(
    loader=FileSystemLoader(os.path.join(os.path.dirname(__file__), "templates")),
    autoescape=select_autoescape(),
)


def render(name: str, **ctx) -> HTMLResponse:
    return HTMLResponse(templates.get_template(name).render(**ctx))


def current_user(request: Request) -> Person | None:
    return PEOPLE.get(request.session.get("email", ""))


def require_user(request: Request) -> Person:
    user = current_user(request)
    if not user:
        raise HTTPException(303, headers={"Location": "/login"})
    return user


def check_csrf(request: Request, token: str) -> None:
    if not token or token != request.session.get("csrf"):
        raise HTTPException(400, "Form expired, go back and try again.")


@app.get("/login")
async def login(request: Request):
    return render("login.html")


@app.get("/auth/start")
async def auth_start(request: Request):
    return await oauth.google.authorize_redirect(
        request, f"{BASE_URL}/auth/callback", prompt="select_account"
    )


@app.get("/auth/callback")
async def auth_callback(request: Request):
    try:
        token = await oauth.google.authorize_access_token(request)
    except OAuthError as e:
        return render("login.html", error=f"Google sign-in failed: {e.error}")
    info = token.get("userinfo") or {}
    email = (info.get("email") or "").lower()
    if not info.get("email_verified") or email not in PEOPLE:
        return render("login.html", error=f"{email or 'That account'} isn't allowed here.")
    request.session.clear()
    request.session["email"] = email
    request.session["csrf"] = base64.urlsafe_b64encode(os.urandom(24)).decode()
    return RedirectResponse("/", 303)


@app.post("/logout")
async def logout(request: Request):
    request.session.clear()
    return RedirectResponse("/login", 303)


def ledger_context(request: Request, user: Person) -> dict:
    """What the balance and history cards need, as seen by `user`."""
    with closing(db()) as conn:
        rows = conn.execute("SELECT * FROM entries ORDER BY id DESC LIMIT 25").fetchall()
    history = [{
        "when": datetime.fromisoformat(r["created_at"]).strftime("%b %d"),
        "who": PEOPLE[r["payer"]].name if r["payer"] in PEOPLE else r["payer"],
        "kind": r["kind"],
        "total": fmt(r["total_cents"]),
        "note": r["note"] or "",
    } for r in rows]
    bal = balance_for(user)
    return dict(
        user=user, partner=other(user), csrf=request.session["csrf"],
        balance=balance_sentence(user), owes_partner=bal < 0, owed_amount=f"{abs(bal) / 100:.2f}",
        history=history,
    )


@app.get("/")
async def home(request: Request):
    user = require_user(request)
    return render("home.html", flash=request.query_params.get("flash"), **ledger_context(request, user))


@app.get("/api/ledger")
async def ledger_fragments(request: Request):
    """Freshly rendered balance and history cards, for live updates."""
    user = current_user(request)
    if not user:
        return JSONResponse({"error": "signed out"}, status_code=401)
    ctx = ledger_context(request, user)
    return JSONResponse({
        "balance": templates.get_template("_balance.html").render(**ctx),
        "history": templates.get_template("_history.html").render(**ctx),
    })


@app.get("/events")
async def events(request: Request):
    """Server-Sent Events: tells open pages when the ledger changed."""
    if not current_user(request):
        return JSONResponse({"error": "signed out"}, status_code=401)

    async def stream():
        seen = changes.version
        yield f"data: {seen}\n\n"  # on (re)connect, the page refreshes once to catch up
        while not await request.is_disconnected():
            version = await changes.wait(seen, SSE_HEARTBEAT_SECONDS)
            if version != seen:
                seen = version
                yield f"data: {seen}\n\n"
            else:
                yield ": keep-alive\n\n"  # stops proxies from closing an idle connection

    return StreamingResponse(stream(), media_type="text/event-stream", headers={
        "Cache-Control": "no-cache", "X-Accel-Buffering": "no",
    })


@app.post("/scan")
async def scan(request: Request, csrf: str = Form(...), photo: UploadFile = File(...)):
    user = require_user(request)
    check_csrf(request, csrf)
    raw = await photo.read(MAX_UPLOAD_BYTES + 1)
    if len(raw) > MAX_UPLOAD_BYTES:
        raise HTTPException(413, "Photo is too large (15 MB max).")
    try:
        jpeg = prepare_image(raw)
    except Exception:
        raise HTTPException(400, "Couldn't open that image. Try a JPEG or PNG.")
    try:
        receipt = read_receipt(jpeg)
    except Exception as e:  # OCR failing shouldn't block a manual entry
        receipt, note = Receipt(total=None, merchant=None), f"Couldn't read it automatically ({type(e).__name__})."
    else:
        note = None if receipt.total else "Couldn't find a total, type it in below."
    return render(
        "confirm.html", user=user, partner=other(user), csrf=request.session["csrf"],
        total=f"{receipt.total:.2f}" if receipt.total else "", merchant=receipt.merchant or "",
        warning=note, photo=base64.standard_b64encode(jpeg).decode(),
    )


@app.post("/send")
async def send(request: Request, csrf: str = Form(...), total: str = Form(...), note: str = Form("")):
    user = require_user(request)
    check_csrf(request, csrf)
    total_cents = to_cents(total)
    half = (total_cents + 1) // 2  # the partner covers the odd cent
    note = note.strip()[:100]
    with closing(db()) as conn, conn:
        conn.execute(
            "INSERT INTO entries (created_at, kind, payer, total_cents, owed_cents, note) VALUES (?,?,?,?,?,?)",
            (datetime.now().isoformat(timespec="seconds"), "expense", user.email, total_cents, half, note),
        )
    await changes.bump()
    partner = other(user)
    where = f" at {note}" if note else ""
    await notify(
        partner,
        f"{user.name} paid {fmt(total_cents)}, your half is {fmt(half)}",
        f"{user.name} paid {fmt(total_cents)}{where}.\n{balance_sentence(partner)}",
    )
    return RedirectResponse(f"/?flash=Sent! {partner.name} was asked for {fmt(half)}.", 303)


@app.post("/settle")
async def settle(request: Request, csrf: str = Form(...), amount: str = Form(...)):
    """Record that the signed-in user Zelled their partner."""
    user = require_user(request)
    check_csrf(request, csrf)
    cents = to_cents(amount)
    with closing(db()) as conn, conn:
        conn.execute(
            "INSERT INTO entries (created_at, kind, payer, total_cents, owed_cents, note) VALUES (?,?,?,?,?,?)",
            (datetime.now().isoformat(timespec="seconds"), "settlement", user.email, cents, cents, "Zelle"),
        )
    await changes.bump()
    partner = other(user)
    await notify(
        partner, f"{user.name} Zelled you {fmt(cents)}",
        f"{user.name} says they sent you {fmt(cents)} on Zelle.\n{balance_sentence(partner)}",
        tags="white_check_mark",
    )
    return RedirectResponse(f"/?flash=Logged your {fmt(cents)} Zelle.", 303)


@app.post("/undo")
async def undo(request: Request, csrf: str = Form(...)):
    """Delete the signed-in user's most recent entry (fat-finger fix)."""
    user = require_user(request)
    check_csrf(request, csrf)
    with closing(db()) as conn, conn:
        row = conn.execute(
            "SELECT id, total_cents FROM entries WHERE payer=? ORDER BY id DESC LIMIT 1", (user.email,)
        ).fetchone()
        if not row:
            return RedirectResponse("/?flash=Nothing to undo.", 303)
        conn.execute("DELETE FROM entries WHERE id=?", (row["id"],))
    await changes.bump()
    await notify(other(user), "Entry removed", f"{user.name} removed their {fmt(row['total_cents'])} entry.\n"
                 f"{balance_sentence(other(user))}", tags="leftwards_arrow_with_hook")
    return RedirectResponse(f"/?flash=Removed your {fmt(row['total_cents'])} entry.", 303)
