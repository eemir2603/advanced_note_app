"""
ReminderRepository — raw persistence for the `reminders` table.

WHY get_due() filters in SQL instead of "fetch everything, filter in
Python": as reminder count grows, this stays a fast indexed-ish query
instead of pulling every reminder (including ones years away) into memory
on every scheduler poll. Small today, but this is the kind of habit that
keeps an app fast as data grows instead of needing a rewrite later.
"""

import sqlite3
from datetime import datetime

from core.models import Reminder


class ReminderRepository:
    def __init__(self, connection: sqlite3.Connection):
        self._conn = connection

    def add(self, reminder: Reminder) -> Reminder:
        cursor = self._conn.execute(
            """
            INSERT INTO reminders (note_id, trigger_time, recurrence_rule, is_active, snoozed_until)
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                reminder.note_id,
                reminder.trigger_time.isoformat(),
                reminder.recurrence_rule,
                int(reminder.is_active),
                reminder.snoozed_until.isoformat() if reminder.snoozed_until else None,
            ),
        )
        self._conn.commit()
        reminder.id = cursor.lastrowid
        return reminder

    def get_by_id(self, reminder_id: int) -> Reminder | None:
        row = self._conn.execute(
            "SELECT * FROM reminders WHERE id = ?", (reminder_id,)
        ).fetchone()
        return self._row_to_reminder(row) if row else None

    def list_by_note(self, note_id: int) -> list[Reminder]:
        rows = self._conn.execute(
            "SELECT * FROM reminders WHERE note_id = ? ORDER BY trigger_time", (note_id,)
        ).fetchall()
        return [self._row_to_reminder(row) for row in rows]

    def get_due(self, now: datetime) -> list[Reminder]:
        """A reminder is due when it's active, its trigger time has
        arrived, AND it isn't currently snoozed past that time."""
        rows = self._conn.execute(
            """
            SELECT * FROM reminders
            WHERE is_active = 1
              AND trigger_time <= ?
              AND (snoozed_until IS NULL OR snoozed_until <= ?)
            """,
            (now.isoformat(), now.isoformat()),
        ).fetchall()
        return [self._row_to_reminder(row) for row in rows]

    def update(self, reminder: Reminder) -> Reminder:
        if reminder.id is None:
            raise ValueError("Cannot update a reminder that has no id")
        self._conn.execute(
            """
            UPDATE reminders
            SET trigger_time = ?, recurrence_rule = ?, is_active = ?, snoozed_until = ?
            WHERE id = ?
            """,
            (
                reminder.trigger_time.isoformat(),
                reminder.recurrence_rule,
                int(reminder.is_active),
                reminder.snoozed_until.isoformat() if reminder.snoozed_until else None,
                reminder.id,
            ),
        )
        self._conn.commit()
        return reminder

    def delete(self, reminder_id: int) -> None:
        self._conn.execute("DELETE FROM reminders WHERE id = ?", (reminder_id,))
        self._conn.commit()

    @staticmethod
    def _row_to_reminder(row: sqlite3.Row) -> Reminder:
        return Reminder(
            id=row["id"],
            note_id=row["note_id"],
            trigger_time=datetime.fromisoformat(row["trigger_time"]),
            recurrence_rule=row["recurrence_rule"],
            is_active=bool(row["is_active"]),
            snoozed_until=datetime.fromisoformat(row["snoozed_until"]) if row["snoozed_until"] else None,
        )

