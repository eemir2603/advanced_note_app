"""
ReminderDialog — modal dialog for picking a reminder's date/time and
recurrence. A thin Qt wrapper with one static convenience method
(get_reminder_details) so callers don't need to know about QDialog's
exec()/result() dance - they just get back a (datetime, recurrence_rule)
tuple or None if the user cancelled.
"""

from datetime import datetime, timedelta

from PySide6.QtCore import QDateTime
from PySide6.QtWidgets import (
    QComboBox,
    QDateTimeEdit,
    QDialog,
    QDialogButtonBox,
    QFormLayout,
)

RECURRENCE_OPTIONS = [
    ("Does not repeat", None),
    ("Daily", "daily"),
    ("Weekly", "weekly"),
    ("Monthly", "monthly"),
]


class ReminderDialog(QDialog):
    def __init__(self, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Set Reminder")

        self.datetime_edit = QDateTimeEdit()
        self.datetime_edit.setCalendarPopup(True)
        self.datetime_edit.setDateTime(QDateTime.fromString(
            (datetime.now() + timedelta(hours=1)).isoformat(), "yyyy-MM-ddTHH:mm:ss"
        ))

        self.recurrence_combo = QComboBox()
        for label, _value in RECURRENCE_OPTIONS:
            self.recurrence_combo.addItem(label)

        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)

        layout = QFormLayout(self)
        layout.addRow("Remind me at:", self.datetime_edit)
        layout.addRow("Repeat:", self.recurrence_combo)
        layout.addRow(buttons)

    def selected_trigger_time(self) -> datetime:
        qdt = self.datetime_edit.dateTime()
        return datetime.fromisoformat(qdt.toString("yyyy-MM-ddTHH:mm:ss"))

    def selected_recurrence_rule(self) -> str | None:
        return RECURRENCE_OPTIONS[self.recurrence_combo.currentIndex()][1]

    @staticmethod
    def get_reminder_details(parent=None) -> tuple[datetime, str | None] | None:
        dialog = ReminderDialog(parent)
        if dialog.exec() == QDialog.Accepted:
            return dialog.selected_trigger_time(), dialog.selected_recurrence_rule()
        return None

