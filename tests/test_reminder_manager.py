from datetime import datetime, timedelta

import pytest


def test_create_reminder(reminder_manager, note_manager):
    note = note_manager.create_note(title="Bandit level 25")
    trigger = datetime.now() + timedelta(hours=1)

    reminder = reminder_manager.create_reminder(note.id, trigger)

    assert reminder.id is not None
    assert reminder.is_active is True
    assert reminder.recurrence_rule is None


def test_create_reminder_rejects_invalid_recurrence(reminder_manager, note_manager):
    note = note_manager.create_note(title="Some note")
    with pytest.raises(ValueError):
        reminder_manager.create_reminder(note.id, datetime.now(), recurrence_rule="yearly")


def test_reminder_in_the_past_is_due(reminder_manager, note_manager):
    note = note_manager.create_note(title="Overdue task")
    past = datetime.now() - timedelta(minutes=5)
    reminder_manager.create_reminder(note.id, past)

    due = reminder_manager.get_due_reminders()

    assert len(due) == 1


def test_reminder_in_the_future_is_not_due(reminder_manager, note_manager):
    note = note_manager.create_note(title="Future task")
    future = datetime.now() + timedelta(hours=1)
    reminder_manager.create_reminder(note.id, future)

    assert reminder_manager.get_due_reminders() == []


def test_mark_fired_deactivates_one_time_reminder(reminder_manager, note_manager):
    note = note_manager.create_note(title="One-off")
    past = datetime.now() - timedelta(minutes=1)
    reminder = reminder_manager.create_reminder(note.id, past)

    reminder_manager.mark_fired(reminder.id)

    # a deactivated one-time reminder should never show up as due again
    assert reminder_manager.get_due_reminders() == []


def test_mark_fired_advances_daily_recurring_reminder(reminder_manager, note_manager):
    note = note_manager.create_note(title="Daily standup")
    past = datetime.now() - timedelta(minutes=1)
    reminder = reminder_manager.create_reminder(note.id, past, recurrence_rule="daily")

    fired = reminder_manager.mark_fired(reminder.id)

    assert fired.is_active is True
    assert fired.trigger_time > datetime.now()  # pushed a day into the future
    assert reminder_manager.get_due_reminders() == []  # not due again immediately


def test_monthly_recurrence_handles_month_rollover(reminder_manager, note_manager):
    note = note_manager.create_note(title="Rent reminder")
    reminder = reminder_manager.create_reminder(
        note.id, datetime(2026, 1, 31, 9, 0), recurrence_rule="monthly"
    )

    fired = reminder_manager.mark_fired(reminder.id)

    # Jan 31 + 1 month has no 31st in February -> clamps to Feb 28 (2026 isn't a leap year)
    assert fired.trigger_time == datetime(2026, 2, 28, 9, 0)


def test_snooze_makes_an_otherwise_due_reminder_not_due(reminder_manager, note_manager):
    note = note_manager.create_note(title="Snoozable")
    past = datetime.now() - timedelta(minutes=5)
    reminder = reminder_manager.create_reminder(note.id, past)
    assert len(reminder_manager.get_due_reminders()) == 1

    reminder_manager.snooze(reminder.id, minutes=10)

    assert reminder_manager.get_due_reminders() == []


def test_snooze_reactivates_a_fired_one_time_reminder(reminder_manager, note_manager):
    note = note_manager.create_note(title="Snooze after fire")
    past = datetime.now() - timedelta(minutes=5)
    reminder = reminder_manager.create_reminder(note.id, past)
    reminder_manager.mark_fired(reminder.id)  # deactivates it

    reminder_manager.snooze(reminder.id, minutes=10)
    fetched = reminder_manager.list_reminders_for_note(note.id)[0]

    assert fetched.is_active is True


def test_delete_reminder(reminder_manager, note_manager):
    note = note_manager.create_note(title="Temp reminder")
    reminder = reminder_manager.create_reminder(note.id, datetime.now())

    reminder_manager.delete_reminder(reminder.id)

    assert reminder_manager.list_reminders_for_note(note.id) == []

