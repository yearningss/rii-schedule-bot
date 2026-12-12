"""Отправка объявлений только подписанным устройствам РИИ. По умолчанию просмотр."""
import argparse
import asyncio
import json
import hashlib
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from services.push_service import connect


async def main():
    parser = argparse.ArgumentParser(description="Рассылка push пользователям РИИ")
    parser.add_argument("--title", required=True)
    parser.add_argument("--text", required=True)
    parser.add_argument("--send", action="store_true", help="Отправить; без флага только количество устройств")
    parser.add_argument("--campaign", default="", help="Уникальное имя рассылки для защиты от повторной отправки")
    audience = parser.add_mutually_exclusive_group()
    audience.add_argument("--all", action="store_true", help="Все подписанные устройства")
    audience.add_argument("--group", type=int, help="ID учебной группы")
    audience.add_argument("--user", type=int, help="ID пользователя в РИИ Расписание")
    audience.add_argument("--installation", help="Одна установка для проверки доставки")
    args = parser.parse_args()
    if not 1 <= len(args.title) <= 100 or not 1 <= len(args.text) <= 1000:
        parser.error("Заголовок: до 100 символов, текст: до 1000")
    if args.send and not re.fullmatch(r"[a-zA-Z0-9_-]{1,80}", args.campaign):
        parser.error("Для отправки укажите --campaign с уникальным именем рассылки")
    if args.group is not None and not 0 < args.group < 2**31:
        parser.error("Некорректный ID группы")
    if args.user is not None and not (-(2**63) <= args.user < 2**63 and args.user != 0):
        parser.error("Некорректный ID пользователя")
    target = ("a.group_id", args.group) if args.group is not None else (
        ("a.user_id", args.user) if args.user is not None else ("s.installation", args.installation))
    column, value = target
    db = await connect()
    try:
        query = """SELECT s.token, s.platform FROM subscriptions s
            LEFT JOIN subscription_audience a USING (installation) WHERE s.token IS NOT NULL"""
        if value is not None:
            query += f" AND {column}=?"
        rows = await (await db.execute(query, () if value is None else (value,))).fetchall()
        print(json.dumps({"devices": len(rows), "sending": args.send}))
        if not args.send or not rows:
            return
        await db.execute("""CREATE TABLE IF NOT EXISTS campaigns (
            name TEXT PRIMARY KEY, payload_hash TEXT NOT NULL)""")
        await db.execute("""CREATE TABLE IF NOT EXISTS deliveries (
            campaign TEXT NOT NULL, token_hash TEXT NOT NULL, status TEXT NOT NULL,
            PRIMARY KEY(campaign, token_hash))""")
        payload_hash = hashlib.sha256(json.dumps([args.title, args.text, column, value]).encode()).hexdigest()
        await db.execute("INSERT OR IGNORE INTO campaigns VALUES (?,?)", (args.campaign, payload_hash))
        existing = await (await db.execute("SELECT payload_hash FROM campaigns WHERE name=?", (args.campaign,))).fetchone()
        if existing[0] != payload_hash:
            parser.error("Это имя рассылки уже использовано для другого текста")
        await db.commit()
        import firebase_admin
        from firebase_admin import messaging
        firebase_admin.initialize_app()
        counts = {"accepted": 0, "failed": 0, "expired": 0}
        # Старые клиенты принимают только обычные уведомления.
        batches = {}
        for row in rows:
            checked = row[1] == "android_checked" and (args.user is not None or args.group is not None)
            batches.setdefault(checked, []).append(row)
        for checked, batch in ((mode, recipients[i:i+500]) for mode, recipients in batches.items()
                               for i in range(0, len(recipients), 500)):
            tokens = []
            for row in batch:
                current = await (await db.execute(
                    query + " AND s.token=?", (row[0],) if value is None else (value, row[0]),
                )).fetchone()
                if current is None or current[1] != row[1]:
                    continue
                token_hash = hashlib.sha256(row[0].encode()).hexdigest()
                claimed = await db.execute("INSERT OR IGNORE INTO deliveries VALUES (?,?,?)",
                                           (args.campaign, token_hash, "pending"))
                if claimed.rowcount:
                    tokens.append(row[0])
            await db.commit()
            # Не повторяем запрос с неопределённым результатом после обрыва связи.
            if not tokens:
                continue
            result = await asyncio.to_thread(messaging.send_each_for_multicast,
                messaging.MulticastMessage(tokens=tokens,
                    notification=None if checked else messaging.Notification(title=args.title, body=args.text),
                    data={"rii_target": "user" if args.user is not None else "group",
                          "rii_id": str(value), "rii_title": args.title, "rii_text": args.text,
                          "rii_campaign": args.campaign} if checked else None,
                    webpush=messaging.WebpushConfig(fcm_options=messaging.WebpushFCMOptions(link="https://myrii.ru/")),
                    android=messaging.AndroidConfig(priority="high")))
            for token, response in zip(tokens, result.responses):
                await db.execute("UPDATE deliveries SET status=? WHERE campaign=? AND token_hash=?",
                                 ("accepted" if response.success else "failed", args.campaign,
                                  hashlib.sha256(token.encode()).hexdigest()))
                if response.success:
                    counts["accepted"] += 1
                else:
                    counts["failed"] += 1
                    if isinstance(response.exception, messaging.UnregisteredError):
                        await db.execute("UPDATE subscriptions SET token=NULL WHERE token=?", (token,))
                        counts["expired"] += 1
            await db.commit()
        print(json.dumps(counts))
    finally:
        await db.close()


if __name__ == "__main__":
    asyncio.run(main())
