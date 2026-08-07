"""
ReminderScheduler — polls for due reminders on a QTimer and emits a signal
for each one. Lives in services/ (not core/) because "run on a repeating
timer" is a Qt-flavored concern, unlike the pure business logic in
ReminderManager.

WHY polling with a QTimer instead of scheduling each reminder individually
(e.g. one QTimer per reminder, firing exactly at trigger_time):
Individual timers would need to be created, cancelled, and rescheduled
every time a reminder is added, edited, deleted, or the app restarts -
a lot of bookkeeping for something a simple periodic check handles just
as well. A note-taking app's reminders don't need millisecond precision;
checking every 30 seconds means reminders fire within 30 seconds of their
trigger_time, which is more than good enough, and dramatically simpler
to reason about.
"""

from PySide6.QtCore import QObject, QTimer, Signal

from core.models import Reminder
from core.reminder_manager import ReminderManager

DEFAULT_POLL_INTERVAL_MS = 30_000  # 30 seconds


class ReminderScheduler(QObject):
    reminder_due = Signal(Reminder)

    def __init__(self, reminder_manager: ReminderManager, interval_ms: int = DEFAULT_POLL_INTERVAL_MS):
        super().__init__()
        self._reminder_manager = reminder_manager
        self._timer = QTimer(self)
        self._timer.setInterval(interval_ms)
        self._timer.timeout.connect(self._check_due_reminders)

    def start(self) -> None:
        self._timer.start()

    def stop(self) -> None:
        self._timer.stop()

    def _check_due_reminders(self) -> None:
        for reminder in self._reminder_manager.get_due_reminders():
            # mark_fired BEFORE emitting: if a listener's handling of this
            # signal throws or is slow, we still won't re-notify for the
            # same reminder on the next poll 30 seconds later.
            self._reminder_manager.mark_fired(reminder.id)
            self.reminder_due.emit(reminder)

