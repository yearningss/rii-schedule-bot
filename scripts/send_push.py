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
    parser.add_argument("--installation", default="", help="Только одна установка для проверки доставки")
    args = parser.parse_args()
    if not 1 <= len(args.title) <= 100 or not 1 <= len(args.text) <= 1000:
        parser.error("Заголовок: до 100 символов, текст: до 1000")
    if args.send and not re.fullmatch(r"[a-zA-Z0-9_-]{1,80}", args.campaign):
        parser.error("Для отправки укажите --campaign с уникальным именем рассылки")
    db = await connect()
    try:
        rows = await (await db.execute("SELECT token FROM subscriptions WHERE token IS NOT NULL AND (?='' OR installation=?)",
                                     (args.installation, args.installation))).fetchall()
        print(json.dumps({"devices": len(rows), "sending": args.send}))
        if not args.send or not rows:
            return
        await db.execute("""CREATE TABLE IF NOT EXISTS campaigns (
            name TEXT PRIMARY KEY, payload_hash TEXT NOT NULL)""")
        await db.execute("""CREATE TABLE IF NOT EXISTS deliveries (
            campaign TEXT NOT NULL, token_hash TEXT NOT NULL, status TEXT NOT NULL,
            PRIMARY KEY(campaign, token_hash))""")
        payload_hash = hashlib.sha256((args.title + '\n' + args.text).encode()).hexdigest()
        await db.execute("INSERT OR IGNORE INTO campaigns VALUES (?,?)", (args.campaign, payload_hash))
        existing = await (await db.execute("SELECT payload_hash FROM campaigns WHERE name=?", (args.campaign,))).fetchone()
        if existing[0] != payload_hash:
            parser.error("Это имя рассылки уже использовано для другого текста")
        await db.commit()
        import firebase_admin
        from firebase_admin import messaging
        firebase_admin.initialize_app()
        counts = {"accepted": 0, "failed": 0, "expired": 0}
        for start in range(0, len(rows), 500):
            tokens = []
            for row in rows[start:start+500]:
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
                    notification=messaging.Notification(title=args.title, body=args.text),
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
