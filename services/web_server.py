# Встроенный легковесный HTTP-сервер на aiohttp.web для обслуживания Telegram Mini App
from __future__ import annotations

import asyncio
import hashlib
import hmac
import secrets
from collections import deque
from urllib.parse import parse_qsl
from config import BOT_TOKEN, YANDEX_CLIENT_ID
import logging
import json
import time
import re
import html
import xml.etree.ElementTree as ET
from pathlib import Path
import aiohttp
from aiohttp import web
from services.api import api_client
from services.singleflight import SingleFlight
from services.teacher_service import find_teacher_info, get_all_teachers_list
from services.kiosk_service import get_live_board_data, BELLS_SCHEDULE, get_teacher_full_schedule
from database import get_user, set_user_group, set_user_subgroup, update_user_notifications

logger = logging.getLogger("rii_schedule_bot.web")

WEBAPP_DIR = Path(__file__).resolve().parent.parent / "webapp"
WEB_ORIGINS = {"https://myrii.ru", "https://rii-bot.yearnings.ru"}

async def prevent_stale_pages(request: web.Request, response: web.StreamResponse) -> None:
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    origin = request.headers.get("Origin")
    if request.path.startswith("/api/") and origin in WEB_ORIGINS:
        response.headers["Access-Control-Allow-Origin"] = origin
        response.headers["Vary"] = ", ".join(filter(None, [response.headers.get("Vary"), "Origin"]))
    # Личные данные и страницы не должны попадать в общий кэш CDN.
    if request.path.startswith("/api/") or request.path in {"/", "/index.html", "/kiosk", "/kiosk.html", "/tv", "/tv.html", "/sw.js"}:
        response.headers["Cache-Control"] = "no-store, no-cache, must-revalidate"
    elif request.method in {"GET", "HEAD"} and response.status == 200 and Path(request.path).suffix.lower() in {".css", ".js", ".png", ".jpg", ".jpeg", ".svg", ".ico", ".webp", ".woff", ".woff2", ".ttf"}:
        response.headers["Cache-Control"] = "public, max-age=3600"


async def handle_api_preflight(request: web.Request) -> web.Response:
    # Разрешаем веб-приложению обращаться к отдельному домену авторизации.
    if request.headers.get("Origin") not in WEB_ORIGINS:
        return web.Response(status=403)
    return web.Response(status=204, headers={
        "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
        "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Telegram-Init-Data",
    })


async def handle_index(request: web.Request) -> web.FileResponse:
    host = (request.headers.get("X-Forwarded-Host") or request.headers.get("Host") or "").lower()
    if "tv" in host:
        return web.FileResponse(WEBAPP_DIR / "tv.html")
    elif "kiosk" in host:
        return web.FileResponse(WEBAPP_DIR / "kiosk.html")
    index_file = WEBAPP_DIR / "index.html"
    return web.FileResponse(index_file)

async def handle_tv(request: web.Request) -> web.FileResponse:
    return web.FileResponse(WEBAPP_DIR / "tv.html")

async def handle_kiosk(request: web.Request) -> web.FileResponse:
    return web.FileResponse(WEBAPP_DIR / "kiosk.html")

async def handle_api_groups(request: web.Request) -> web.Response:
    try:
        groups = await api_client.get_groups()
        return web.json_response(groups)
    except Exception as e:
        logger.error("Ошибка API groups: %s", e)
        return web.json_response({"error": "Failed to fetch groups"}, status=500)

async def handle_api_schedule(request: web.Request) -> web.Response:
    group_id_str = request.query.get("group_id")
    if not group_id_str:
        return web.json_response({"error": "Missing group_id"}, status=400)
    try:
        group_id = int(group_id_str)
        if group_id <= 0:
            raise ValueError
    except ValueError:
        return web.json_response({"error": "Некорректный group_id"}, status=400)
    try:
        sched = await api_client.get_schedule(group_id)
        return web.json_response(sched)
    except Exception as e:
        logger.error("Ошибка API schedule для группы %s: %s", group_id_str, e)
        return web.json_response({"error": "Failed to fetch schedule"}, status=500)

def telegram_user_id(request: web.Request) -> int:
    raw = request.headers.get("X-Telegram-Init-Data", "")
    try:
        if not raw or len(raw) > 8192:
            raise ValueError
        pairs = parse_qsl(raw, strict_parsing=True, max_num_fields=24)
        data = dict(pairs)
        if len(data) != len(pairs):
            raise ValueError
        signature = data.pop("hash")
        check = "\n".join(f"{key}={value}" for key, value in sorted(data.items()))
        key = hmac.digest(b"WebAppData", BOT_TOKEN.encode(), "sha256")
        expected = hmac.new(key, check.encode(), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(expected, signature):
            raise ValueError
        if not -30 <= time.time() - int(data["auth_date"]) <= 3600:
            raise ValueError
        uid = json.loads(data["user"])["id"]
        if type(uid) is not int or not 0 < uid < 2**63:
            raise ValueError
        return uid
    except (KeyError, ValueError, TypeError):
        raise web.HTTPUnauthorized(text="Нужна действительная подпись Telegram")


async def handle_api_get_user(request: web.Request) -> web.Response:
    uid = telegram_user_id(request)
    user = await get_user(uid) or {}
    return web.json_response({
        "user_id": uid, "group_id": user.get("group_id"),
        "group_name": user.get("group_name"), "subgroup": user.get("subgroup", 0),
    })


async def verified_group_name(group_id: int) -> str:
    if type(group_id) is not int or not 0 < group_id < 2**31:
        raise web.HTTPBadRequest(text="Некорректная группа")
    try:
        group = await api_client.get_group_by_id(group_id)
    except (aiohttp.ClientError, asyncio.TimeoutError, ValueError):
        raise web.HTTPServiceUnavailable(text="Список групп временно недоступен")
    if not group:
        raise web.HTTPBadRequest(text="Группа не найдена")
    return group["name"]


async def handle_api_sync_user(request: web.Request) -> web.Response:
    uid = telegram_user_id(request)
    try:
        data = await request.json()
        if not isinstance(data, dict):
            raise ValueError
        group_id = data.get("group_id")
        subgroup = data.get("subgroup")
        if group_id is not None and (type(group_id) is not int or group_id <= 0):
            raise ValueError
        if subgroup is not None and (type(subgroup) is not int or subgroup not in (0, 1, 2)):
            raise ValueError
    except (ValueError, TypeError):
        raise web.HTTPBadRequest(text="Некорректные настройки")
    if group_id is not None:
        await set_user_group(uid, group_id, await verified_group_name(group_id))
    if subgroup is not None:
        await set_user_subgroup(uid, subgroup)
    return web.json_response({"status": "ok"})


async def handle_api_app_auth_session(request: web.Request) -> web.Response:
    session_token = secrets.token_urlsafe(16)
    from database import create_auth_session
    await create_auth_session(session_token)
    return web.json_response({
        "status": "ok",
        "session_token": session_token,
        "bot_username": "rubinst_bot",
        "auth_url": f"https://t.me/rubinst_bot?start=auth_{session_token}",
        "deep_link": f"tg://resolve?domain=rubinst_bot&start=auth_{session_token}"
    })

async def handle_api_app_auth_check(request: web.Request) -> web.Response:
    from database import redeem_auth_session, get_auth_session
    if request.method == "GET":
        # Старые клиенты не могут получить токен по одной ссылке.
        return web.json_response({"status": "expired"}, status=200)
    try:
        data = await request.json()
        token, code = data["session_token"], data["code"]
        if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{22}", token):
            raise ValueError
        if not isinstance(code, str) or not re.fullmatch(r"[a-fA-F0-9]{12}", code):
            raise ValueError
    except (KeyError, TypeError, ValueError):
        raise web.HTTPBadRequest(text="Некорректный код входа")
    session = await redeem_auth_session(token, code.lower())
    if not session:
        current = await get_auth_session(token)
        status = "expired" if not current or current["status"] in {"expired", "consumed"} else "invalid_code"
        return web.json_response({"status": status})

    if session["status"] == "confirmed" and session.get("user_id"):
        user = await get_user(session["user_id"])
        return web.json_response({
            "status": "confirmed",
            "auth_token": session.get("auth_token"),
            "user": {
                "user_id": user["user_id"] if user else session["user_id"],
                "group_id": user.get("group_id") if user else None,
                "group_name": user.get("group_name") if user else None,
                "subgroup": user.get("subgroup", 0) if user else 0,
                "notifications_enabled": user.get("notifications_enabled", 1) if user else 1,
                "first_name": user.get("first_name") if user else None,
                "last_name": user.get("last_name") if user else None,
                "username": user.get("username") if user else None,
                "avatar_url": user.get("avatar_url") if user else None,
                "has_mobile_app": 1
            }
        })
    
    return web.json_response({"status": session["status"]})

async def handle_api_app_profile(request: web.Request) -> web.Response:
    scheme, _, auth_token = request.headers.get("Authorization", "").partition(" ")
    auth_token = auth_token.strip() if scheme.lower() == "bearer" else ""
        
    if not auth_token or auth_token.startswith("dev_"):
        return web.json_response({"error": "Unauthorized"}, status=401)
        
    from database import get_user_by_auth_token, update_user_custom_avatar
    user = await get_user_by_auth_token(auth_token)
    if not user:
        return web.json_response({"error": "Invalid auth token"}, status=401)
        
    if request.method == "POST":
        try:
            data = await request.json()
            gid = data.get("group_id")
            sg = data.get("subgroup")
            avatar_url = data.get("avatar_url")
            if data.get("avatar_base64") is not None:
                raise web.HTTPBadRequest(text="Загрузка файлов аватара отключена")
            if avatar_url is not None and (
                not isinstance(avatar_url, str) or not re.fullmatch(r"custom:[A-Za-z0-9_-]{1,64}", avatar_url)
            ):
                raise web.HTTPBadRequest(text="Некорректный аватар")
            notifications_enabled = data.get("notifications_enabled")
            notify_before_mins = data.get("notify_before_mins")
            notify_lesson_start = data.get("notify_lesson_start")
            notify_breaks = data.get("notify_breaks")
            notify_changes = data.get("notify_changes")

            if sg is not None and (type(sg) is not int or sg not in (0, 1, 2)):
                raise web.HTTPBadRequest(text="Некорректная подгруппа")
            if gid is not None:
                await set_user_group(user["user_id"], gid, await verified_group_name(gid))
            if sg is not None:
                await set_user_subgroup(user["user_id"], int(sg))
            if avatar_url:
                await update_user_custom_avatar(user["user_id"], avatar_url)
            if any(x is not None for x in (notifications_enabled, notify_before_mins, notify_lesson_start, notify_breaks, notify_changes)):
                await update_user_notifications(
                    user_id=user["user_id"],
                    notifications_enabled=int(notifications_enabled) if notifications_enabled is not None else None,
                    notify_before_mins=int(notify_before_mins) if notify_before_mins is not None else None,
                    notify_lesson_start=int(notify_lesson_start) if notify_lesson_start is not None else None,
                    notify_breaks=int(notify_breaks) if notify_breaks is not None else None,
                    notify_changes=int(notify_changes) if notify_changes is not None else None,
                )

            user = await get_user(user["user_id"])
        except web.HTTPException:
            raise
        except Exception as e:
            logger.error("Ошибка обновления профиля мобильного приложения: %s", e)
            return web.json_response({"error": "Failed to update profile"}, status=500)

    return web.json_response({
        "user_id": user["user_id"],
        "group_id": user.get("group_id"),
        "group_name": user.get("group_name"),
        "subgroup": user.get("subgroup", 0),
        "notifications_enabled": user.get("notifications_enabled", 1),
        "notify_before_mins": user.get("notify_before_mins", 10),
        "notify_lesson_start": user.get("notify_lesson_start", 1),
        "notify_breaks": user.get("notify_breaks", 1),
        "notify_changes": user.get("notify_changes", 1),
        "first_name": user.get("first_name"),
        "last_name": user.get("last_name"),
        "username": user.get("username"),
        "avatar_url": user.get("avatar_url"),
        "has_mobile_app": user.get("has_mobile_app", 1)
    })

async def handle_api_app_device_sync(request: web.Request) -> web.Response:
    try:
        data = await request.json()
        device_id = data.get("device_id")
        if not device_id:
            return web.json_response({"error": "Missing device_id"}, status=400)

        client_user_id = data.get("client_user_id")
        platform = data.get("platform", "android")
        group_id = data.get("group_id")
        subgroup = data.get("subgroup")
        notifications_enabled = data.get("notifications_enabled")
        notify_before_mins = data.get("notify_before_mins")
        notify_breaks = data.get("notify_breaks")
        notify_lesson_start = data.get("notify_lesson_start")
        notify_changes = data.get("notify_changes")
        app_version = data.get("app_version")
        auth_token = data.get("auth_token")

        if auth_token:
            from database import get_user_by_auth_token
            if not isinstance(auth_token, str) or not await get_user_by_auth_token(auth_token):
                return web.json_response({"error": "Invalid auth token"}, status=401)
        if not isinstance(device_id, str) or not 1 <= len(device_id) <= 128:
            raise web.HTTPBadRequest(text="Некорректное устройство")
        if client_user_id is not None and (not isinstance(client_user_id, str) or len(client_user_id) > 128):
            raise web.HTTPBadRequest(text="Некорректное устройство")

        if subgroup is not None and (type(subgroup) is not int or subgroup not in (0, 1, 2)):
            raise web.HTTPBadRequest(text="Некорректная подгруппа")
        group_name = await verified_group_name(group_id) if group_id is not None else None

        from database import register_or_update_device_user
        user = await register_or_update_device_user(
            device_id=str(device_id),
            client_user_id=str(client_user_id) if client_user_id else None,
            platform=str(platform),
            group_id=int(group_id) if group_id is not None else None,
            group_name=str(group_name) if group_name is not None else None,
            subgroup=int(subgroup) if subgroup is not None else 0,
            notifications_enabled=int(notifications_enabled) if notifications_enabled is not None else 1,
            notify_before_mins=int(notify_before_mins) if notify_before_mins is not None else 10,
            notify_breaks=int(notify_breaks) if notify_breaks is not None else 1,
            notify_lesson_start=int(notify_lesson_start) if notify_lesson_start is not None else 1,
            notify_changes=int(notify_changes) if notify_changes is not None else 1,
            app_version=str(app_version) if app_version is not None else None,
            auth_token=str(auth_token) if auth_token else None
        )

        return web.json_response({"status": "ok", "user": user})
    except web.HTTPException:
        raise
    except PermissionError:
        return web.json_response({"error": "Invalid auth token"}, status=401)
    except Exception as e:
        logger.error("Ошибка API device sync: %s", e)
        return web.json_response({"error": "Failed to sync device user"}, status=500)

async def handle_api_app_device_unlink(request: web.Request) -> web.Response:
    try:
        data = await request.json()
        device_id = data.get("device_id")
        client_user_id = data.get("client_user_id")
        auth_token = data.get("auth_token")

        from database import unlink_device_user
        unlinked = await unlink_device_user(
            device_id=str(device_id) if device_id else None,
            client_user_id=str(client_user_id) if client_user_id else None,
            auth_token=str(auth_token) if auth_token else None
        )
        if not unlinked:
            return web.json_response({"error": "Unauthorized"}, status=401)
        return web.json_response({"status": "ok"})
    except Exception as e:
        logger.error("Ошибка API device unlink: %s", e)
        return web.json_response({"error": "Failed to unlink device"}, status=500)

async def fetch_yandex_identity(token: str) -> dict:
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=8)) as client:
        async with client.get(
            "https://login.yandex.ru/info", params={"format": "json"},
            headers={"Authorization": f"OAuth {token}"}, allow_redirects=False,
        ) as response:
            if response.status in (400, 401, 403):
                raise web.HTTPUnauthorized(text="Недействительный токен Яндекса")
            if response.status != 200:
                raise web.HTTPServiceUnavailable(text="Яндекс ID временно недоступен")
            return await response.json()


async def handle_api_app_auth_yandex(request: web.Request) -> web.Response:
    try:
        data = await request.json()
        token = data["access_token"]
        if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9._~-]{1,2048}", token):
            raise ValueError
    except (KeyError, TypeError, ValueError):
        raise web.HTTPBadRequest(text="Требуется OAuth-токен Яндекса")
    try:
        identity = await fetch_yandex_identity(token)
    except (aiohttp.ClientError, asyncio.TimeoutError, ValueError):
        raise web.HTTPServiceUnavailable(text="Яндекс ID временно недоступен")
    if not isinstance(identity, dict) or identity.get("client_id") != YANDEX_CLIENT_ID or not identity.get("id"):
        raise web.HTTPUnauthorized(text="Токен выдан другому приложению")
    avatar = identity.get("default_avatar_id")
    avatar_url = None
    if isinstance(avatar, str) and re.fullmatch(r"[A-Za-z0-9_/-]{1,128}", avatar) and not identity.get("is_avatar_empty"):
        avatar_url = f"https://avatars.yandex.net/get-yapic/{avatar}/islands-200"
    from database import register_or_login_yandex_user
    user = await register_or_login_yandex_user(
        yandex_id=str(identity["id"]), first_name=identity.get("first_name"),
        last_name=identity.get("last_name"), display_name=identity.get("display_name"),
        email=identity.get("default_email"), avatar_url=avatar_url,
    )
    return web.json_response({"status": "confirmed", "auth_token": user["auth_token"], "user": user})


_changelog_cache = {"timestamp": 0.0, "data": []}
_loads = SingleFlight()
_changelog_retry_at = 0.0


async def get_app_changelog_data() -> list:
    return await _loads.run("changelog", _load_app_changelog)

async def _load_app_changelog() -> list:
    global _changelog_retry_at
    now = time.monotonic()
    if now < _changelog_retry_at:
        return _changelog_cache["data"]
    if now - _changelog_cache["timestamp"] < 300 and _changelog_cache["data"]:
        return _changelog_cache["data"]

    # 1. Запрос через публичный Atom-фид релизов GitHub (без ограничений rate-limit)
    try:
        headers = {"User-Agent": "RiiScheduleServer/1.0"}
        async with aiohttp.ClientSession() as session:
            async with session.get(
                "https://github.com/yearningss/rii-schedule-bot/releases.atom",
                headers=headers,
                timeout=aiohttp.ClientTimeout(total=5)
            ) as resp:
                if resp.status == 200:
                    text = await resp.text()
                    root = ET.fromstring(text)
                    ns = {"atom": "http://www.w3.org/2005/Atom"}
                    parsed_releases = []
                    for entry in root.findall("atom:entry", ns):
                        title = (entry.find("atom:title", ns).text or "").strip()
                        updated = (entry.find("atom:updated", ns).text or "").strip()
                        raw_html = entry.find("atom:content", ns).text or ""

                        tag_match = re.search(r'v?(\d+\.\d+\.\d+)', title)
                        tag = tag_match.group(1) if tag_match else "1.0.0"
                        build_match = re.search(r'(?:сборка|\+)\s*(\d+)', title, re.IGNORECASE)
                        build_num = int(build_match.group(1)) if build_match else 1

                        body_text = raw_html.replace("</li>", "\n").replace("</p>", "\n\n").replace("<br>", "\n").replace("<br/>", "\n")
                        body_text = re.sub(r'<li>\s*', '* ', body_text)
                        body_text = re.sub(r'<[^>]+>', '', body_text)
                        body_text = html.unescape(body_text).strip()

                        parsed_releases.append({
                            "tag_name": tag,
                            "name": title,
                            "build": build_num,
                            "published_at": updated,
                            "body": body_text,
                            "html_url": f"https://github.com/yearningss/rii-schedule-bot/releases/tag/v{tag}",
                            "assets": [
                                {
                                    "name": "RiiSchedule.apk",
                                    "size": 55597479,
                                    "download_url": f"https://github.com/yearningss/rii-schedule-bot/releases/download/v{tag}/RiiSchedule.apk"
                                },
                                {
                                    "name": "RiiSchedule-debug.apk",
                                    "size": 153946152,
                                    "download_url": f"https://github.com/yearningss/rii-schedule-bot/releases/download/v{tag}/RiiSchedule-debug.apk"
                                },
                                {
                                    "name": "RiiSchedule.ipa",
                                    "size": 8196388,
                                    "download_url": f"https://github.com/yearningss/rii-schedule-bot/releases/download/v{tag}/RiiSchedule.ipa"
                                }
                            ]
                        })
                    if parsed_releases:
                        _changelog_cache["data"] = parsed_releases
                        _changelog_cache["timestamp"] = time.monotonic()
                        return _changelog_cache["data"]
    except Exception as e:
        logger.warning("Не удалось получить releases.atom: %s", e)

    _changelog_retry_at = time.monotonic() + 60
    return _changelog_cache["data"]

async def get_latest_app_version_data(platform: str = "android") -> dict:
    changelog = await get_app_changelog_data()
    is_ios = (platform.lower() == "ios")
    target_ext = "RiiSchedule.ipa" if is_ios else "RiiSchedule.apk"
    download_url = f"https://github.com/yearningss/rii-schedule-bot/releases/latest/download/{target_ext}"
    if changelog:
        latest = changelog[0]
        return {
            "status": "ok",
            "latest_version": latest["tag_name"],
            "latest_build": latest.get("build", 13),
            "download_url": download_url,
            "release_notes": latest.get("body") or "Исправления ошибок и улучшения стабильности.",
            "is_required": False
        }

    return {
        "status": "ok",
        "latest_version": "1.0.22",
        "latest_build": 23,
        "download_url": f"https://github.com/yearningss/rii-schedule-bot/releases/download/v1.0.22/{target_ext}",
        "release_notes": "Обновление v1.0.22 (сборка 23): новый дизайн Material 3, плавное переключение недели и подгруппы, оптимизация серверных загрузок и уведомлений.",
        "is_required": False
    }

async def handle_api_app_version(request: web.Request) -> web.Response:
    # Проверка актуальной версии мобильного приложения РИИ
    platform = request.query.get("platform", "android")
    data = await get_latest_app_version_data(platform)
    return web.json_response(data)

async def handle_api_app_changelog(request: web.Request) -> web.Response:
    # Возвращает список всех релизов и изменений напрямую из GitHub Releases
    data = await get_app_changelog_data()
    return web.json_response(data)

async def handle_api_season_theme(request: web.Request) -> web.Response:
    # Возвращает активную сезонную тему оформления
    from services.season_service import resolve_auto_theme, ALL_THEMES
    theme = resolve_auto_theme()
    return web.json_response({
        "status": "ok",
        "current_theme": theme,
        "all_themes": list(ALL_THEMES.values())
    })

async def handle_api_teacher(request: web.Request) -> web.Response:
    # Возвращает подробную информацию о преподавателе по имени
    name = request.query.get("name", "").strip()
    if not name:
        return web.json_response({"error": "Missing name parameter"}, status=400)
    post_hint = request.query.get("post", "").strip() or None
    try:
        info = find_teacher_info(name, post_hint=post_hint)
        return web.json_response(info)
    except Exception as e:
        logger.error("Ошибка API teacher для %s: %s", name, e)
        return web.json_response({"error": "Failed to get teacher info"}, status=500)

async def handle_api_teachers(request: web.Request) -> web.Response:
    # Возвращает список всех преподавателей института
    q = request.query.get("q", "").strip().lower()
    try:
        teachers = get_all_teachers_list()
        if q:
            teachers = [
                t for t in teachers
                if q in t.get("full_name", "").lower()
                or q in t.get("short_name", "").lower()
                or q in t.get("department", "").lower()
                or q in t.get("disciplines", "").lower()
            ]
        return web.json_response(teachers)
    except Exception as e:
        logger.error("Ошибка API teachers: %s", e)
        return web.json_response({"error": "Failed to list teachers"}, status=500)

async def handle_api_kiosk_live_board(request: web.Request) -> web.Response:
    try:
        force_str = request.query.get("force", "0")
        force_refresh = force_str in ("1", "true", "True")
        data = await get_live_board_data(force_refresh=force_refresh)
        return web.json_response(data)
    except Exception as e:
        logger.error("Ошибка API kiosk live-board: %s", e)
        return web.json_response({"error": "Failed to fetch live board"}, status=500)

async def handle_api_kiosk_bells(request: web.Request) -> web.Response:
    return web.json_response({
        "status": "ok",
        "bells": BELLS_SCHEDULE
    })

async def handle_api_kiosk_teacher_schedule(request: web.Request) -> web.Response:
    name = request.query.get("name", "").strip()
    if not name:
        return web.json_response({"error": "Missing name parameter"}, status=400)
    try:
        data = await get_teacher_full_schedule(name)
        return web.json_response(data)
    except Exception as e:
        logger.error("Ошибка API kiosk teacher-schedule для %s: %s", name, e)
        return web.json_response({"error": "Failed to fetch teacher schedule"}, status=500)

async def cleanup_upstream_clients(app):
    from services.kiosk_service import _loads as kiosk_loads
    await _loads.close()
    await kiosk_loads.close()
    await api_client.close()

@web.middleware
async def timing_middleware(request, handler):
    started = time.monotonic()
    try:
        return await handler(request)
    finally:
        elapsed = time.monotonic() - started
        if request.path.startswith("/api/") and elapsed >= 1:
            logger.warning("Медленный запрос %s %s: %.3f с", request.method, request.path, elapsed)

# Ограничение нагрузки на публичные точки входа и регистрации устройств.
_AUTH_LIMITS = {
    "/api/push/subscription": 300,
    "/api/app/auth/session": 120,
    "/api/app/auth/check": 300,
    "/api/app/auth/yandex": 120,
    "/api/app/device/sync": 1200,
}


def create_auth_limit_middleware():
    recent = {path: deque() for path in _AUTH_LIMITS}

    @web.middleware
    async def limit(request, handler):
        if request.method == "POST" and request.path in recent:
            queue = recent[request.path]
            now = time.monotonic()
            while queue and queue[0] <= now - 60:
                queue.popleft()
            if len(queue) >= _AUTH_LIMITS[request.path]:
                raise web.HTTPTooManyRequests(headers={"Retry-After": "60"})
            queue.append(now)
        return await handler(request)

    return limit


def create_web_app() -> web.Application:
    app = web.Application(middlewares=[timing_middleware, create_auth_limit_middleware()], client_max_size=32 * 1024)
    from services.push_service import routes as push_routes
    push_routes(app)
    app.on_cleanup.append(cleanup_upstream_clients)
    app.on_response_prepare.append(prevent_stale_pages)
    app.router.add_options("/api/{path:.*}", handle_api_preflight)
    app.router.add_get("/", handle_index)
    app.router.add_get("/tv", handle_tv)
    app.router.add_get("/tv.html", handle_tv)
    app.router.add_get("/kiosk", handle_kiosk)
    app.router.add_get("/kiosk.html", handle_kiosk)
    app.router.add_get("/api/kiosk/live-board", handle_api_kiosk_live_board)
    app.router.add_get("/api/kiosk/bells", handle_api_kiosk_bells)
    app.router.add_get("/api/kiosk/teacher-schedule", handle_api_kiosk_teacher_schedule)
    app.router.add_get("/api/groups", handle_api_groups)
    app.router.add_get("/api/schedule", handle_api_schedule)
    app.router.add_get("/api/teacher", handle_api_teacher)
    app.router.add_get("/api/teachers", handle_api_teachers)
    app.router.add_get("/api/user", handle_api_get_user)
    app.router.add_post("/api/user/sync", handle_api_sync_user)
    app.router.add_post("/api/app/auth/session", handle_api_app_auth_session)
    app.router.add_get("/api/app/auth/check", handle_api_app_auth_check)
    app.router.add_post("/api/app/auth/check", handle_api_app_auth_check)
    app.router.add_post("/api/app/auth/yandex", handle_api_app_auth_yandex)
    app.router.add_get("/api/app/profile", handle_api_app_profile)
    app.router.add_post("/api/app/profile", handle_api_app_profile)
    app.router.add_post("/api/app/device/sync", handle_api_app_device_sync)
    app.router.add_post("/api/app/device/unlink", handle_api_app_device_unlink)
    app.router.add_get("/api/app/version", handle_api_app_version)
    app.router.add_get("/api/app/changelog", handle_api_app_changelog)
    app.router.add_get("/api/season/theme", handle_api_season_theme)
    app.router.add_static("/", WEBAPP_DIR)
    return app

async def start_web_server(host: str, port: int) -> web.AppRunner:
    app = create_web_app()
    runner = web.AppRunner(app, access_log_format='%a "%m %U %H" %s %b')
    await runner.setup()
    site = web.TCPSite(runner, host, port)
    await site.start()
    logger.info("Web App сервер запущен на http://%s:%d", host, port)
    return runner
