#!/bin/bash
# Run this from inside your advanced_note_app repo folder:
#   bash apply_step7.sh
set -e

echo "Creating core/reminder_manager.py..."
cat > core/reminder_manager.py << 'EOF'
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

EOF

echo "Creating db/repositories/reminder_repository.py..."
cat > db/repositories/reminder_repository.py << 'EOF'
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

EOF

echo "Creating services/scheduler.py..."
cat > services/scheduler.py << 'EOF'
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

EOF

echo "Creating services/notification_service.py..."
cat > services/notification_service.py << 'EOF'
"""
NotificationService — dispatches OS-level notifications via `plyer`,
which is cross-platform (Windows toast, macOS Notification Center, Linux
notify-send) - matching the cross-platform decision from the architecture
doc.

WHY every call is wrapped in try/except instead of letting failures
propagate:
Notification delivery depends on the OS having a working notification
daemon (e.g. some minimal Linux setups, CI environments, or sandboxes
don't have one). A missing notification backend is not a reason the whole
app should crash - worst case, the user doesn't see a popup, but the
reminder is still recorded and visible inside the app itself. We log to
stderr so the failure is still visible during development.
"""

import sys

import config


class NotificationService:
    def notify(self, title: str, message: str) -> None:
        try:
            from plyer import notification

            notification.notify(title=title, message=message, app_name=config.APP_NAME, timeout=10)
        except Exception as exc:  # noqa: BLE001 - deliberately broad, see docstring
            print(f"[NotificationService] Could not show notification: {exc}", file=sys.stderr)

EOF

echo "Creating ui/dialogs/reminder_dialog.py..."
cat > ui/dialogs/reminder_dialog.py << 'EOF'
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

EOF

echo "Updating core/models.py..."
cat > core/models.py << 'EOF'
"""
Domain models — plain dataclasses, zero dependencies on Qt or sqlite3.

WHY plain dataclasses instead of, say, dicts or Qt objects:
This is the object that flows through EVERY layer: repository -> manager ->
UI. If it were a raw dict, typos in key names (`note["titel"]`) would only
fail at runtime deep in the app. A dataclass gives autocomplete + type
checking. And keeping it Qt-free means core/note_manager.py is fully
unit-testable without ever importing PySide6.

We'll add Folder, Tag, ChecklistItem, Reminder to this file as we build
those features in later steps - no need to define them before we need them.
"""

from dataclasses import dataclass, field
from datetime import datetime


@dataclass
class Folder:
    id: int | None
    name: str
    parent_id: int | None = None
    created_at: datetime = field(default_factory=datetime.now)


@dataclass
class Tag:
    id: int | None
    name: str
    color: str | None = None


@dataclass
class ChecklistItem:
    id: int | None
    note_id: int
    text: str
    is_checked: bool = False
    position: int = 0


@dataclass
class Reminder:
    id: int | None
    note_id: int
    trigger_time: datetime
    recurrence_rule: str | None = None   # None | "daily" | "weekly" | "monthly"
    is_active: bool = True
    snoozed_until: datetime | None = None


@dataclass
class Note:
    id: int | None
    title: str
    content: str = ""
    folder_id: int | None = None
    is_pinned: bool = False
    is_encrypted: bool = False
    note_type: str = "text"          # "text" | "checklist" (enforced properly in Step 6)
    created_at: datetime = field(default_factory=datetime.now)
    updated_at: datetime = field(default_factory=datetime.now)

EOF

echo "Updating ui/main_window.py..."
cat > ui/main_window.py << 'EOF'
"""
MainWindow — assembles the UI and wires it to NoteManager, FolderManager,
TagManager, and ChecklistManager.

WHY checklist item signals are re-emitted through NoteEditorWidget instead
of MainWindow reaching directly into editor.checklist_widget:
MainWindow already only talks to NoteEditorWidget's public signals, never
its internal children. If checklist_widget were reached into directly,
NoteEditorWidget's internal layout would leak into MainWindow, making it
harder to change ChecklistWidget's internals later without also touching
MainWindow. This is the same encapsulation principle as note_list.py
wrapping QListView instead of MainWindow touching a raw QAbstractListModel.
"""

from PySide6.QtWidgets import (
    QHBoxLayout,
    QLabel,
    QMainWindow,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

import config
from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.models import Note, Reminder
from core.note_manager import NoteManager
from core.reminder_manager import ReminderManager
from core.tag_manager import TagManager
from services.notification_service import NotificationService
from services.scheduler import ReminderScheduler
from ui.dialogs.reminder_dialog import ReminderDialog
from ui.widgets.note_editor import NoteEditorWidget
from ui.widgets.note_list import NoteListWidget
from ui.widgets.search_bar import SearchBarWidget
from ui.widgets.sidebar import ALL_NOTES, SidebarWidget


class MainWindow(QMainWindow):
    def __init__(
        self,
        note_manager: NoteManager,
        folder_manager: FolderManager,
        tag_manager: TagManager,
        checklist_manager: ChecklistManager,
        reminder_manager: ReminderManager,
        notification_service: NotificationService,
        reminder_scheduler: ReminderScheduler,
    ):
        super().__init__()
        self._note_manager = note_manager
        self._folder_manager = folder_manager
        self._tag_manager = tag_manager
        self._checklist_manager = checklist_manager
        self._reminder_manager = reminder_manager
        self._notification_service = notification_service
        self._reminder_scheduler = reminder_scheduler

        self._selected_note_id: int | None = None
        self._active_folder_filter: object = ALL_NOTES  # ALL_NOTES | None | int
        self._active_tag_filter: int | None = None
        self._active_search: str = ""

        self.setWindowTitle(config.APP_NAME)
        self.resize(1150, 650)

        self._build_ui()
        self._connect_signals()
        self._reload_sidebar()
        self._apply_filters()

        self._reminder_scheduler.reminder_due.connect(self._on_reminder_due)
        self._reminder_scheduler.start()

    def _build_ui(self) -> None:
        self.sidebar = SidebarWidget()
        self.search_bar = SearchBarWidget()
        self.note_list = NoteListWidget()
        self.note_editor = NoteEditorWidget()

        self.new_note_button = QPushButton("+ New Note")
        self.new_checklist_button = QPushButton("+ New Checklist")
        self.pin_button = QPushButton("📌 Pin")
        self.pin_button.setEnabled(False)
        self.reminder_button = QPushButton("⏰ Set Reminder")
        self.reminder_button.setEnabled(False)
        self.reminder_label = QLabel("")
        self.reminder_label.setWordWrap(True)
        self.delete_button = QPushButton("Delete Note")
        self.delete_button.setEnabled(False)

        note_column_layout = QVBoxLayout()
        note_column_layout.addWidget(self.search_bar)
        note_column_layout.addWidget(self.new_note_button)
        note_column_layout.addWidget(self.new_checklist_button)
        note_column_layout.addWidget(self.note_list)
        note_column_layout.addWidget(self.pin_button)
        note_column_layout.addWidget(self.reminder_button)
        note_column_layout.addWidget(self.reminder_label)
        note_column_layout.addWidget(self.delete_button)

        note_column = QWidget()
        note_column.setLayout(note_column_layout)
        note_column.setFixedWidth(280)

        self.sidebar.setFixedWidth(200)

        central_layout = QHBoxLayout()
        central_layout.addWidget(self.sidebar)
        central_layout.addWidget(note_column)
        central_layout.addWidget(self.note_editor, stretch=1)

        central = QWidget()
        central.setLayout(central_layout)
        self.setCentralWidget(central)

    def _connect_signals(self) -> None:
        self.new_note_button.clicked.connect(self._on_new_note_clicked)
        self.new_checklist_button.clicked.connect(self._on_new_checklist_clicked)
        self.pin_button.clicked.connect(self._on_pin_clicked)
        self.reminder_button.clicked.connect(self._on_reminder_button_clicked)
        self.delete_button.clicked.connect(self._on_delete_clicked)
        self.note_list.note_selected.connect(self._on_note_selected)

        self.note_editor.title_changed.connect(self._on_title_changed)
        self.note_editor.content_changed.connect(self._on_content_changed)
        self.note_editor.tags_changed.connect(self._on_tags_changed)
        self.note_editor.checklist_item_added.connect(self._on_checklist_item_added)
        self.note_editor.checklist_item_toggled.connect(self._on_checklist_item_toggled)
        self.note_editor.checklist_item_text_edited.connect(self._on_checklist_item_text_edited)
        self.note_editor.checklist_item_deleted.connect(self._on_checklist_item_deleted)

        self.sidebar.folder_selected.connect(self._on_folder_filter_changed)
        self.sidebar.tag_selected.connect(self._on_tag_filter_changed)
        self.sidebar.new_folder_requested.connect(self._on_new_folder_requested)

        self.search_bar.search_changed.connect(self._on_search_changed)

    # --- event handlers: notes ------------------------------------------

    def _on_new_note_clicked(self) -> None:
        self._create_note(note_type="text")

    def _on_new_checklist_clicked(self) -> None:
        self._create_note(note_type="checklist")

    def _create_note(self, note_type: str) -> None:
        folder_id = self._active_folder_filter if self._active_folder_filter != ALL_NOTES else None
        title = "Untitled note" if note_type == "text" else "Untitled checklist"
        note = self._note_manager.create_note(title=title, folder_id=folder_id, note_type=note_type)
        self._apply_filters()
        self._select_note(note)

    def _on_delete_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.delete_note(self._selected_note_id)
        self._selected_note_id = None
        self.note_editor.clear()
        self.pin_button.setEnabled(False)
        self.reminder_button.setEnabled(False)
        self.reminder_label.setText("")
        self.delete_button.setEnabled(False)
        self._apply_filters()

    def _on_pin_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        note = self._note_manager.toggle_pin(self._selected_note_id)
        self._update_pin_button_label(note.is_pinned)
        self._apply_filters(keep_selection=True)

    def _on_reminder_button_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        result = ReminderDialog.get_reminder_details(self)
        if result is None:
            return  # user cancelled
        trigger_time, recurrence_rule = result
        self._reminder_manager.create_reminder(self._selected_note_id, trigger_time, recurrence_rule)
        self._update_reminder_label()

    def _on_reminder_due(self, reminder: Reminder) -> None:
        note = self._note_manager.get_note(reminder.note_id)
        note_title = note.title if note else "Note"

        self._notification_service.notify(
            title=f"{config.APP_NAME} Reminder", message=note_title
        )

        # The OS notification alone can't offer a "Snooze" button (plyer
        # doesn't support interactive actions across all platforms), so we
        # follow it with an in-app dialog that can.
        box = QMessageBox(self)
        box.setWindowTitle("Reminder")
        box.setText(f"Reminder: {note_title}")
        snooze_button = box.addButton("Snooze 10 min", QMessageBox.ActionRole)
        box.addButton("Dismiss", QMessageBox.AcceptRole)
        box.exec()

        if box.clickedButton() == snooze_button:
            self._reminder_manager.snooze(reminder.id)

        if self._selected_note_id == reminder.note_id:
            self._update_reminder_label()

    def _on_note_selected(self, note: Note) -> None:
        self._select_note(note)

    def _on_title_changed(self, new_title: str) -> None:
        if self._selected_note_id is None:
            return
        try:
            self._note_manager.update_note_content(self._selected_note_id, title=new_title)
            self._apply_filters(keep_selection=True)
        except ValueError:
            pass  # empty title mid-edit: don't persist yet, don't nag the user

    def _on_content_changed(self, new_content: str) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.update_note_content(self._selected_note_id, content=new_content)

    def _on_tags_changed(self, tag_names: list[str]) -> None:
        if self._selected_note_id is None:
            return
        self._tag_manager.set_tags_for_note(self._selected_note_id, tag_names)
        self._reload_sidebar(keep_folder_selection=True)

    # --- event handlers: checklist items ---------------------------------

    def _on_checklist_item_added(self, text: str) -> None:
        if self._selected_note_id is None:
            return
        self._checklist_manager.add_item(self._selected_note_id, text)
        self._refresh_checklist()

    def _on_checklist_item_toggled(self, item_id: int) -> None:
        self._checklist_manager.toggle_item(item_id)
        self._refresh_checklist()

    def _on_checklist_item_text_edited(self, item_id: int, new_text: str) -> None:
        try:
            self._checklist_manager.update_item_text(item_id, new_text)
        except ValueError:
            pass  # user cleared the text field - ignore rather than crash
        self._refresh_checklist()

    def _on_checklist_item_deleted(self, item_id: int) -> None:
        self._checklist_manager.delete_item(item_id)
        self._refresh_checklist()

    def _refresh_checklist(self) -> None:
        if self._selected_note_id is None:
            return
        items = self._checklist_manager.list_items(self._selected_note_id)
        self.note_editor.checklist_widget.load_items(items)

    # --- event handlers: filters -----------------------------------------

    def _on_folder_filter_changed(self, folder_filter: object) -> None:
        self._active_folder_filter = folder_filter
        self.sidebar.clear_tag_selection()
        self._active_tag_filter = None
        self._apply_filters()

    def _on_tag_filter_changed(self, tag_id: int | None) -> None:
        self._active_tag_filter = tag_id
        self._apply_filters()

    def _on_search_changed(self, text: str) -> None:
        self._active_search = text
        self._apply_filters()

    def _on_new_folder_requested(self, name: str) -> None:
        self._folder_manager.create_folder(name)
        self._reload_sidebar()

    # --- helpers ----------------------------------------------------------

    def _select_note(self, note: Note) -> None:
        self._selected_note_id = note.id
        tag_names = [t.name for t in self._tag_manager.tags_for_note(note.id)]
        checklist_items = (
            self._checklist_manager.list_items(note.id) if note.note_type == "checklist" else None
        )
        self.note_editor.load_note(note, tag_names, checklist_items)
        self.delete_button.setEnabled(True)
        self.pin_button.setEnabled(True)
        self.reminder_button.setEnabled(True)
        self._update_pin_button_label(note.is_pinned)
        self._update_reminder_label()

    def _update_reminder_label(self) -> None:
        if self._selected_note_id is None:
            self.reminder_label.setText("")
            return
        reminders = [
            r for r in self._reminder_manager.list_reminders_for_note(self._selected_note_id) if r.is_active
        ]
        if not reminders:
            self.reminder_label.setText("No reminder set")
            return
        next_reminder = min(reminders, key=lambda r: r.trigger_time)
        when = next_reminder.trigger_time.strftime("%b %d, %Y %H:%M")
        repeat = f" ({next_reminder.recurrence_rule})" if next_reminder.recurrence_rule else ""
        self.reminder_label.setText(f"⏰ {when}{repeat}")

    def _update_pin_button_label(self, is_pinned: bool) -> None:
        self.pin_button.setText("📌 Unpin" if is_pinned else "📌 Pin")

    def _apply_filters(self, keep_selection: bool = False) -> None:
        """The single place that decides 'which notes are currently
        visible,' given search text + folder filter + tag filter. Search
        takes priority over folder/tag - typing in the search box searches
        everywhere, not just the currently open folder, which matches how
        search behaves in every note app users already know."""
        if self._active_search.strip():
            notes = self._note_manager.search_notes(self._active_search)
        elif self._active_tag_filter is not None:
            note_ids = set(self._tag_manager.note_ids_for_tag(self._active_tag_filter))
            notes = [n for n in self._note_manager.list_notes() if n.id in note_ids]
        elif self._active_folder_filter == ALL_NOTES:
            notes = self._note_manager.list_notes()
        else:
            notes = self._note_manager.list_notes_in_folder(self._active_folder_filter)

        self.note_list.refresh(notes)

        if not keep_selection:
            self._selected_note_id = None
            self.note_editor.clear()
            self.pin_button.setEnabled(False)
            self.reminder_button.setEnabled(False)
            self.reminder_label.setText("")
            self.delete_button.setEnabled(False)

    def _reload_sidebar(self, keep_folder_selection: bool = False) -> None:
        self.sidebar.refresh_tags(self._tag_manager.list_all_tags())
        if not keep_folder_selection:
            self.sidebar.refresh_folders(self._folder_manager.list_folders())

EOF

echo "Updating main.py..."
cat > main.py << 'EOF'
"""
Application entrypoint.

WHY main.py stays this thin:
This file's only job is to build the dependency chain (Database ->
NoteRepository -> NoteManager -> MainWindow) and start the Qt event loop.
It should NEVER contain business logic - if you find yourself writing
"if note.is_pinned" here, that logic belongs in core/note_manager.py
instead.

WHY the wiring happens here and nowhere else:
This is the ONE place in the whole app that knows about every layer at
once (db, core, ui). Every other file only knows about the layer directly
below it. That's what makes each layer independently testable - and it
means "how is everything connected" has exactly one place to look.
"""

import sys

from PySide6.QtWidgets import QApplication

import config
from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.reminder_manager import ReminderManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.checklist_repository import ChecklistRepository
from db.repositories.folder_repository import FolderRepository
from db.repositories.note_repository import NoteRepository
from db.repositories.reminder_repository import ReminderRepository
from db.repositories.tag_repository import TagRepository
from services.notification_service import NotificationService
from services.scheduler import ReminderScheduler
from ui.main_window import MainWindow


def ensure_data_dir_exists() -> None:
    """Create the app's data folder on first run. Lives here (not in
    config.py) because config.py should only compute paths, never perform
    filesystem side effects - that keeps it safe to import from tests."""
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)


def main() -> None:
    ensure_data_dir_exists()

    database = Database()  # defaults to the real on-disk DB from config.py
    conn = database.connect()

    note_manager = NoteManager(NoteRepository(conn))
    folder_manager = FolderManager(FolderRepository(conn))
    tag_manager = TagManager(TagRepository(conn))
    checklist_manager = ChecklistManager(ChecklistRepository(conn))
    reminder_manager = ReminderManager(ReminderRepository(conn))

    notification_service = NotificationService()
    reminder_scheduler = ReminderScheduler(reminder_manager)

    app = QApplication(sys.argv)
    window = MainWindow(
        note_manager,
        folder_manager,
        tag_manager,
        checklist_manager,
        reminder_manager,
        notification_service,
        reminder_scheduler,
    )
    window.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()


EOF

echo "Updating tests/conftest.py..."
cat > tests/conftest.py << 'EOF'
"""
Shared pytest fixtures.

WHY ":memory:" for tests:
Tests must never touch the real ~/.local/share/NoteForge/noteforge.db -
that would (a) pollute your actual notes and (b) make tests depend on
whatever state your real database happens to be in, breaking repeatability.
An in-memory SQLite database is created fresh for every single test
function and vanishes the moment the connection closes.
"""

import pytest

from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.reminder_manager import ReminderManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.checklist_repository import ChecklistRepository
from db.repositories.folder_repository import FolderRepository
from db.repositories.note_repository import NoteRepository
from db.repositories.reminder_repository import ReminderRepository
from db.repositories.tag_repository import TagRepository


@pytest.fixture
def db_connection():
    database = Database(db_path=":memory:")
    conn = database.connect()
    yield conn
    database.close()


@pytest.fixture
def note_manager(db_connection):
    """A NoteManager wired to a fresh in-memory database. Any test that
    needs to exercise business rules (validation, pinning, etc.) should
    use this instead of talking to NoteRepository directly."""
    return NoteManager(NoteRepository(db_connection))


@pytest.fixture
def folder_manager(db_connection):
    return FolderManager(FolderRepository(db_connection))


@pytest.fixture
def tag_manager(db_connection):
    return TagManager(TagRepository(db_connection))


@pytest.fixture
def checklist_manager(db_connection):
    return ChecklistManager(ChecklistRepository(db_connection))


@pytest.fixture
def reminder_manager(db_connection):
    return ReminderManager(ReminderRepository(db_connection))

EOF

echo "Creating tests/test_reminder_manager.py..."
cat > tests/test_reminder_manager.py << 'EOF'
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

EOF

echo ""
echo "Installing plyer (cross-platform OS notifications)..."
pip install plyer --quiet

echo ""
echo "Done! Now run:"
echo "  python -m pytest tests/ -v"
echo "  python main.py"
