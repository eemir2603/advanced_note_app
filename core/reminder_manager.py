"""
ReminderManager — business rules for reminders: creating them, deciding
what "due" means, advancing recurring reminders, and snoozing.

WHY mark_fired() auto-deactivates one-time reminders instead of leaving
that to the caller:
Without this, a one-time reminder whose trigger_time has passed would
show up in get_due_reminders() on EVERY scheduler poll forever (e.g. every
30 seconds), spamming the user with duplicate notifications. Firing once
and then deactivating is what "one-time" should mean. Recurring reminders
instead jump forward to their next occurrence, so they naturally stop
being "due" until that time arrives.

WHY snoozing sets `snoozed_until` rather than moving `trigger_time`:
trigger_time represents the reminder's real schedule (e.g. "every day at
9am"). Snoozing is a temporary, one-off delay layered on top - it
shouldn't permanently shift a recurring reminder's schedule. Keeping them
as separate fields means "snooze this one instance" and "this repeats
daily at 9am" don't fight each other.
"""

import calendar
from datetime import datetime, timedelta

from core.models import Reminder
from db.repositories.reminder_repository import ReminderRepository

VALID_RECURRENCE_RULES = (None, "daily", "weekly", "monthly")
DEFAULT_SNOOZE_MINUTES = 10


class ReminderManager:
    def __init__(self, reminder_repository: ReminderRepository):
        self._repo = reminder_repository

    def create_reminder(
        self, note_id: int, trigger_time: datetime, recurrence_rule: str | None = None
    ) -> Reminder:
        if recurrence_rule not in VALID_RECURRENCE_RULES:
            raise ValueError(f"Invalid recurrence_rule: {recurrence_rule}")
        reminder = Reminder(id=None, note_id=note_id, trigger_time=trigger_time, recurrence_rule=recurrence_rule)
        return self._repo.add(reminder)

    def list_reminders_for_note(self, note_id: int) -> list[Reminder]:
        return self._repo.list_by_note(note_id)

    def get_due_reminders(self, now: datetime | None = None) -> list[Reminder]:
        return self._repo.get_due(now or datetime.now())

    def mark_fired(self, reminder_id: int) -> Reminder:
        """Call this once a reminder has actually been shown to the user
        (notification dispatched). Advances recurring reminders to their
        next occurrence; deactivates one-time reminders so they don't
        re-fire on the next scheduler poll."""
        reminder = self._get_or_raise(reminder_id)
        reminder.snoozed_until = None

        if reminder.recurrence_rule is None:
            reminder.is_active = False
        else:
            reminder.trigger_time = self._next_occurrence(reminder.trigger_time, reminder.recurrence_rule)

        return self._repo.update(reminder)

    def snooze(self, reminder_id: int, minutes: int = DEFAULT_SNOOZE_MINUTES) -> Reminder:
        reminder = self._get_or_raise(reminder_id)
        reminder.is_active = True
        reminder.snoozed_until = datetime.now() + timedelta(minutes=minutes)
        return self._repo.update(reminder)

    def delete_reminder(self, reminder_id: int) -> None:
        self._repo.delete(reminder_id)

    def _get_or_raise(self, reminder_id: int) -> Reminder:
        reminder = self._repo.get_by_id(reminder_id)
        if reminder is None:
            raise ValueError(f"No reminder with id={reminder_id}")
        return reminder

    @staticmethod
    def _next_occurrence(current: datetime, rule: str) -> datetime:
        if rule == "daily":
            return current + timedelta(days=1)
        if rule == "weekly":
            return current + timedelta(weeks=1)
        if rule == "monthly":
            # Naive but correct month-rollover: December -> next January,
            # and clamp the day so "Jan 31 + 1 month" doesn't crash on
            # February (which has no 31st) - it lands on Feb 28/29 instead.
            month = current.month + 1
            year = current.year + (month - 1) // 12
            month = ((month - 1) % 12) + 1
            last_day_of_month = calendar.monthrange(year, month)[1]
            day = min(current.day, last_day_of_month)
            return current.replace(year=year, month=month, day=day)
        raise ValueError(f"Unsupported recurrence rule: {rule}")

