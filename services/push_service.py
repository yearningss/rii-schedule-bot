"""Подписки на объявления, отдельно от профилей и напоминаний о парах."""
import hashlib
import json
import os
import re
import secrets
import time
from pathlib import Path

import aiosqlite
from aiohttp import web
from config import DB_PATH


def configuration():
    path = os.getenv("FIREBASE_PUBLIC_CONFIG_FILE", str(Path(__file__).resolve().parents[1] / "config/firebase-public.json"))
    if not path or not Path(path).is_file():
        return {}
    raw = json.loads(Path(path).read_text())
    allowed = {"apiKey", "appId", "messagingSenderId", "projectId", "authDomain", "storageBucket", "iosBundleId"}
    return {platform: {key: value for key, value in raw.get(platform, {}).items() if key in allowed}
            for platform in ("android", "ios", "web")}


async def connect():
    path = DB_PATH.parent / "push.sqlite3"
    db = await aiosqlite.connect(path)
    await db.execute("""CREATE TABLE IF NOT EXISTS subscriptions (
        installation TEXT PRIMARY KEY, secret_hash TEXT NOT NULL,
        token TEXT UNIQUE, platform TEXT NOT NULL, updated REAL NOT NULL)""")
    await db.execute("""CREATE TABLE IF NOT EXISTS subscription_audience (
        installation TEXT PRIMARY KEY, group_id INTEGER, user_id INTEGER)""")
    await db.commit()
    path.chmod(0o600)
    return db


async def public_config(request):
    data = configuration()
    data["vapidKey"] = os.getenv("FIREBASE_WEB_VAPID_KEY", "")
    return web.json_response(data)


async def worker_config(request):
    value = json.dumps(configuration().get("web", {}), ensure_ascii=True)
    return web.Response(text="self.riiFirebaseConfig=" + value + ";", content_type="application/javascript")


async def subscription(request):
    origin = request.headers.get("Origin")
    if origin and origin not in {"https://myrii.ru", "https://rii-bot.yearnings.ru"}:
        raise web.HTTPForbidden()
    try:
        data = await request.json()
    except (ValueError, TypeError):
        raise web.HTTPBadRequest()
    if not isinstance(data, dict):
        raise web.HTTPBadRequest()
    installation, secret = data.get("installation", ""), data.get("secret", "")
    token, platform = data.get("token"), data.get("platform")
    if (not isinstance(installation, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{20,128}", installation)
            or not isinstance(secret, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{40,128}", secret)
            or not isinstance(platform, str) or platform not in {"android", "ios", "web"}
            or (token is not None and (not isinstance(token, str) or not re.fullmatch(r"[a-zA-Z0-9_:.-]{20,4096}", token)))):
        raise web.HTTPBadRequest()
    group_id = data.get("group_id")
    if group_id is not None and (type(group_id) is not int or not 0 < group_id < 2**31):
        raise web.HTTPBadRequest()
    user_id = None
    auth = request.headers.get("Authorization", "")
    if auth and token is not None and platform in {"android", "ios"}:
        from database import get_user_by_auth_token
        scheme, _, auth_token = auth.partition(" ")
        if scheme.lower() == "bearer":
            profile = await get_user_by_auth_token(auth_token)
            if profile:
                user_id = profile["user_id"]

    if platform == "android" and data.get("check_recipient") is True:
        platform = "android_checked"
    digest = hashlib.sha256(secret.encode()).hexdigest()
    db = await connect()
    try:
        # Одна транзакция исключает перезапись владельца при параллельной регистрации.
        await db.execute("BEGIN IMMEDIATE")
        async with db.execute("SELECT secret_hash FROM subscriptions WHERE installation=?", (installation,)) as cursor:
            row = await cursor.fetchone()
        if row and not secrets.compare_digest(row[0], digest):
            raise web.HTTPForbidden()
        if not row:
            async with db.execute("SELECT count(*) FROM subscriptions") as cursor:
                if (await cursor.fetchone())[0] >= 50000:
                    raise web.HTTPServiceUnavailable()
        async with db.execute("SELECT installation FROM subscriptions WHERE token=?", (token,)) as cursor:
            owner = await cursor.fetchone()
        if owner and owner[0] != installation:
            raise web.HTTPConflict()
        await db.execute("""INSERT INTO subscriptions VALUES (?,?,?,?,?)
            ON CONFLICT(installation) DO UPDATE SET token=excluded.token,
            platform=excluded.platform, updated=excluded.updated""",
            (installation, digest, token, platform, time.time()))
        if token is None:
            await db.execute("DELETE FROM subscription_audience WHERE installation=?", (installation,))
        else:
            await db.execute("""INSERT INTO subscription_audience VALUES (?, ?, ?)
                ON CONFLICT(installation) DO UPDATE SET
                group_id=excluded.group_id, user_id=excluded.user_id""", (installation, group_id, user_id))
        await db.commit()
    finally:
        await db.close()
    return web.json_response({"ok": True})


def routes(app):
    app.router.add_get("/api/push/config", public_config)
    app.router.add_get("/api/push/worker-config.js", worker_config)
    app.router.add_post("/api/push/subscription", subscription)
