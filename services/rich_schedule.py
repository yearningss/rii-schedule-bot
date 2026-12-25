"""Расписание в формате Rich Messages Telegram."""
from html import escape
import logging

from aiogram.exceptions import TelegramBadRequest
from aiogram.types import InputRichMessage

from services.api import get_rubtsovsk_now, parse_para_time_range

DAYS = ("Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье")
logger = logging.getLogger(__name__)


def safe(value):
    return escape(str(value or "").strip(), quote=False)


def lesson(item, subgroup):
    double = item.get("isDouble")
    slots = ([subgroup] if subgroup in (1, 2) else [1, 2]) if double else [1]
    result = []
    for i in slots:
        subject = safe(item.get(f"subj{i}"))
        room = safe(item.get(f"aud{i}"))
        if not (subject or room):
            continue
        label = f"{i} п/г · " if double else ""
        kind = safe(item.get(f"type{i}"))
        teacher = safe(item.get(f"teacher{i}"))
        details = " · ".join(filter(None, (kind, f"ауд. {room}" if room else "", teacher)))
        result.append(f"<p><b>{label}{subject or 'Занятие'}</b>" +
                      (f"<br>{details}" if details else "") + "</p>")
    return "".join(result)


def timetable(user, schedule, week, day=None, *, note="", current=False):
    now = get_rubtsovsk_now()
    today = now.isoweekday() if week == int(schedule.get("weekNumber", 1)) else None
    minutes = now.hour * 60 + now.minute
    days = schedule.get("scheduleData", {}).get(str(week), {})
    title = f"{safe(user['group_name'])} · {'I' if week == 1 else 'II'} неделя"
    blocks = [f"<h2>{title}</h2>"]
    if note:
        blocks.append(f"<p><i>{safe(note)}</i></p>")
    for d in ([day] if day is not None else range(1, 7)):
        items = days.get(str(d), {})
        rows = []
        active = False
        for key in sorted(items, key=int):
            body = lesson(items[key], user.get("subgroup", 0))
            if not body:
                continue
            start, end, begin, finish = parse_para_time_range(schedule.get("paraTimes", {}).get(key), int(key))
            status = ""
            if d == today and not active and minutes < end:
                active = True
                status = (f"Идёт · осталось {end - minutes} мин" if minutes >= start
                          else f"Следующая · через {start - minutes} мин")
            header = f"{int(key)} пара · {begin}–{finish}"
            if status:
                header += f" · <i>{status}</i>"
            rows.append((status, f"<h4>{header}</h4>{body}"))
        empty = "Пар нет"
        if current and rows:
            rows = [row for row in rows if row[0]]
            empty = "На сегодня все пары завершены"
        content = "".join(row[1] for row in rows) or f"<p>{empty}</p>"
        name = DAYS[d - 1]
        if day is None:
            opened = " open" if d == today else ""
            blocks.append(f"<details{opened}><summary>{name} · {len(rows)}</summary>{content}</details>")
        else:
            clock = now.strftime(" · %H:%M по Рубцовску") if d == today else ""
            blocks.append(f"<h3>{name}{clock}</h3>{content}")
    return "".join(blocks)


def bells(schedule):
    times = schedule.get("paraTimes") or {str(n): None for n in range(1, 7)}
    rows = []
    for key in sorted(times, key=int):
        _, _, start, end = parse_para_time_range(times[key], int(key))
        rows.append(f"<tr><td>{int(key)}</td><td>{start}</td><td>{end}</td></tr>")
    return ("<h2>Звонки · Рубцовск</h2><table striped compact>"
            "<tr><th>Пара</th><th>Начало</th><th>Конец</th></tr>" + "".join(rows) + "</table>")


def exams(user, schedule):
    blocks = [f"<h2>Сессия · {safe(user['group_name'])}</h2>"]
    for exam in schedule.get("exams") or []:
        when = " · ".join(filter(None, (safe(exam.get("date")), safe(exam.get("time")))))
        room = safe(exam.get("aud"))
        info = " · ".join(filter(None, (safe(exam.get("type")), f"ауд. {room}" if room else "")))
        blocks.append(f"<h4>{when or 'Дата уточняется'}</h4><p><b>{safe(exam.get('subj')) or 'Экзамен'}</b>"
                      + (f"<br>{info}" if info else "") + "</p>")
    if len(blocks) == 1:
        blocks.append("<p>Экзамены не назначены или сессия завершена.</p>")
    return "".join(blocks)


async def deliver(message, markup, keyboard=None, *, edit=False):
    """При отказе Telegram обработчик продолжит отправку обычного расписания."""
    rich = InputRichMessage(html=markup, skip_entity_detection=True)
    try:
        if edit:
            await message.edit_text(rich_message=rich, parse_mode=None, reply_markup=keyboard)
        else:
            await message.bot.send_rich_message(
                chat_id=message.chat.id, rich_message=rich, reply_markup=keyboard,
                message_thread_id=message.message_thread_id if message.is_topic_message else None,
            )
        return True
    except TelegramBadRequest as exc:
        if "message is not modified" in str(exc).lower():
            raise
        logger.warning("Telegram отклонил формат Rich, используется обычное расписание: %s", exc.message)
        return False
