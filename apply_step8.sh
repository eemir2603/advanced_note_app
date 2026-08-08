#!/bin/bash
# Run this from inside your advanced_note_app repo folder:
#   bash apply_step8.sh
set -e

echo "Creating ui/themes/dark.qss..."
cat > ui/themes/dark.qss << 'EOF'
/*
Dark theme for NoteForge.

WHY QSS (Qt Style Sheets) instead of setting colors on each widget in
Python code: QSS is CSS-like and lives entirely separate from layout code.
Switching themes becomes "swap which file gets loaded" instead of hunting
through every widget constructor for a hardcoded QColor(...) call. It also
means designing a theme doesn't require touching Python at all - you could
hand this file to someone who only knows CSS.
*/

QWidget {
    background-color: #1e1e1e;
    color: #e0e0e0;
    font-size: 13px;
}

QMainWindow {
    background-color: #1e1e1e;
}

QLineEdit, QTextEdit, QTextBrowser {
    background-color: #252526;
    color: #e0e0e0;
    border: 1px solid #3c3c3c;
    border-radius: 4px;
    padding: 6px;
    selection-background-color: #264f78;
}

QLineEdit:focus, QTextEdit:focus {
    border: 1px solid #4fc3f7;
}

QPushButton {
    background-color: #2d2d30;
    color: #e0e0e0;
    border: 1px solid #3c3c3c;
    border-radius: 4px;
    padding: 6px 10px;
}

QPushButton:hover {
    background-color: #3c3c3c;
}

QPushButton:pressed {
    background-color: #094771;
}

QPushButton:disabled {
    color: #6a6a6a;
    background-color: #252526;
}

QPushButton:checkable:checked {
    background-color: #094771;
    border: 1px solid #4fc3f7;
}

QListView, QListWidget {
    background-color: #1e1e1e;
    border: 1px solid #3c3c3c;
    border-radius: 4px;
    outline: none;
}

QListView::item, QListWidget::item {
    padding: 6px;
}

QListView::item:selected, QListWidget::item:selected {
    background-color: #094771;
    color: #ffffff;
}

QListView::item:hover, QListWidget::item:hover {
    background-color: #2a2d2e;
}

QLabel {
    color: #a0a0a0;
}

QCheckBox {
    color: #e0e0e0;
}

QMenuBar {
    background-color: #2d2d30;
    color: #e0e0e0;
}

QMenuBar::item:selected {
    background-color: #3c3c3c;
}

QMenu {
    background-color: #2d2d30;
    color: #e0e0e0;
    border: 1px solid #3c3c3c;
}

QMenu::item:selected {
    background-color: #094771;
}

QScrollBar:vertical {
    background: #1e1e1e;
    width: 12px;
}

QScrollBar::handle:vertical {
    background: #3c3c3c;
    border-radius: 6px;
    min-height: 20px;
}

QScrollBar::handle:vertical:hover {
    background: #4a4a4a;
}

EOF

echo "Creating ui/themes/light.qss..."
cat > ui/themes/light.qss << 'EOF'
/*
Light theme for NoteForge. Mirrors dark.qss's structure/selectors exactly
so the two themes stay easy to compare and keep in sync - only the color
values differ.
*/

QWidget {
    background-color: #ffffff;
    color: #1e1e1e;
    font-size: 13px;
}

QMainWindow {
    background-color: #ffffff;
}

QLineEdit, QTextEdit, QTextBrowser {
    background-color: #f5f5f5;
    color: #1e1e1e;
    border: 1px solid #d0d0d0;
    border-radius: 4px;
    padding: 6px;
    selection-background-color: #cce5ff;
}

QLineEdit:focus, QTextEdit:focus {
    border: 1px solid #1976d2;
}

QPushButton {
    background-color: #f0f0f0;
    color: #1e1e1e;
    border: 1px solid #d0d0d0;
    border-radius: 4px;
    padding: 6px 10px;
}

QPushButton:hover {
    background-color: #e0e0e0;
}

QPushButton:pressed {
    background-color: #cce5ff;
}

QPushButton:disabled {
    color: #a0a0a0;
    background-color: #f5f5f5;
}

QPushButton:checkable:checked {
    background-color: #cce5ff;
    border: 1px solid #1976d2;
}

QListView, QListWidget {
    background-color: #ffffff;
    border: 1px solid #d0d0d0;
    border-radius: 4px;
    outline: none;
}

QListView::item, QListWidget::item {
    padding: 6px;
}

QListView::item:selected, QListWidget::item:selected {
    background-color: #1976d2;
    color: #ffffff;
}

QListView::item:hover, QListWidget::item:hover {
    background-color: #e8f0fe;
}

QLabel {
    color: #555555;
}

QCheckBox {
    color: #1e1e1e;
}

QMenuBar {
    background-color: #f0f0f0;
    color: #1e1e1e;
}

QMenuBar::item:selected {
    background-color: #e0e0e0;
}

QMenu {
    background-color: #ffffff;
    color: #1e1e1e;
    border: 1px solid #d0d0d0;
}

QMenu::item:selected {
    background-color: #cce5ff;
}

QScrollBar:vertical {
    background: #ffffff;
    width: 12px;
}

QScrollBar::handle:vertical {
    background: #d0d0d0;
    border-radius: 6px;
    min-height: 20px;
}

QScrollBar::handle:vertical:hover {
    background: #b0b0b0;
}

EOF

echo "Creating ui/theme_manager.py..."
cat > ui/theme_manager.py << 'EOF'
"""
theme_manager — loads a .qss file and applies it to the whole QApplication.

WHY this lives in ui/ (not services/ or utils/):
Stylesheets are a pure Qt/UI concern - core/ and services/ never need to
know a "theme" exists. Keeping this in ui/ matches the architecture rule
that only ui/ is allowed to import PySide6 widgets/rendering concerns
freely.

WHY apply_theme takes the QApplication instance rather than being a method
on MainWindow:
QSS applied via QApplication.setStyleSheet() cascades to every widget in
the whole app, not just one window - dialogs (ReminderDialog, QMessageBox)
pick up the theme too. If theming were scoped to MainWindow only, dialogs
would stay unstyled and look inconsistent.
"""

from pathlib import Path

from PySide6.QtWidgets import QApplication

THEMES_DIR = Path(__file__).parent / "themes"
AVAILABLE_THEMES = ("dark", "light")
DEFAULT_THEME = "dark"


def apply_theme(app: QApplication, theme_name: str) -> None:
    if theme_name not in AVAILABLE_THEMES:
        theme_name = DEFAULT_THEME

    qss_path = THEMES_DIR / f"{theme_name}.qss"
    app.setStyleSheet(qss_path.read_text())

EOF

echo "Creating utils/settings.py..."
cat > utils/settings.py << 'EOF'
"""
AppSettings — tiny JSON-backed key/value store for app preferences that
should survive restarts (currently just the chosen theme).

WHY a whole class for what's basically one setting right now:
Settings only ever grow (window size/position, default note type, autosave
interval, etc.) - a class with get/set/save gives every future preference
a home without needing a redesign. It's a few extra lines today to avoid
a rewrite later.

WHY JSON in a plain file instead of a `settings` table in SQLite:
App preferences aren't really "data" the way notes are - they don't need
FTS search, foreign keys, or transactions. A small JSON file next to the
database is simpler to read, edit by hand if needed, and doesn't add
schema/migration overhead for something this lightweight.
"""

import json
from pathlib import Path

import config

SETTINGS_PATH = config.DATA_DIR / "settings.json"

DEFAULTS = {
    "theme": "dark",
}


class AppSettings:
    def __init__(self, path: Path = SETTINGS_PATH):
        self._path = path
        self._data = dict(DEFAULTS)
        self._load()

    def _load(self) -> None:
        if self._path.exists():
            try:
                self._data.update(json.loads(self._path.read_text()))
            except (json.JSONDecodeError, OSError):
                pass  # corrupted or unreadable settings file -> fall back to defaults

    def save(self) -> None:
        self._path.parent.mkdir(parents=True, exist_ok=True)
        self._path.write_text(json.dumps(self._data, indent=2))

    def get_theme(self) -> str:
        return self._data.get("theme", DEFAULTS["theme"])

    def set_theme(self, theme_name: str) -> None:
        self._data["theme"] = theme_name
        self.save()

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

from PySide6.QtGui import QAction
from PySide6.QtWidgets import (
    QApplication,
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
from ui import theme_manager
from ui.dialogs.reminder_dialog import ReminderDialog
from ui.widgets.note_editor import NoteEditorWidget
from ui.widgets.note_list import NoteListWidget
from ui.widgets.search_bar import SearchBarWidget
from ui.widgets.sidebar import ALL_NOTES, SidebarWidget
from utils.settings import AppSettings


class MainWindow(QMainWindow):
    def __init__(
        self,
        app: QApplication,
        note_manager: NoteManager,
        folder_manager: FolderManager,
        tag_manager: TagManager,
        checklist_manager: ChecklistManager,
        reminder_manager: ReminderManager,
        notification_service: NotificationService,
        reminder_scheduler: ReminderScheduler,
        settings: AppSettings,
    ):
        super().__init__()
        self._app = app
        self._note_manager = note_manager
        self._folder_manager = folder_manager
        self._tag_manager = tag_manager
        self._checklist_manager = checklist_manager
        self._reminder_manager = reminder_manager
        self._notification_service = notification_service
        self._reminder_scheduler = reminder_scheduler
        self._settings = settings

        self._selected_note_id: int | None = None
        self._active_folder_filter: object = ALL_NOTES  # ALL_NOTES | None | int
        self._active_tag_filter: int | None = None
        self._active_search: str = ""

        self.setWindowTitle(config.APP_NAME)
        self.resize(1150, 650)

        self._build_menu_bar()
        self._build_ui()
        self._connect_signals()
        self._reload_sidebar()
        self._apply_filters()

        self._reminder_scheduler.reminder_due.connect(self._on_reminder_due)
        self._reminder_scheduler.start()

    def _build_menu_bar(self) -> None:
        view_menu = self.menuBar().addMenu("&View")

        self.toggle_theme_action = QAction("Toggle Dark / Light Mode", self)
        self.toggle_theme_action.triggered.connect(self._on_toggle_theme)
        view_menu.addAction(self.toggle_theme_action)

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

    def _on_toggle_theme(self) -> None:
        current = self._settings.get_theme()
        new_theme = "light" if current == "dark" else "dark"
        theme_manager.apply_theme(self._app, new_theme)
        self._settings.set_theme(new_theme)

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
from ui import theme_manager
from ui.main_window import MainWindow
from utils.settings import AppSettings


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
    settings = AppSettings()

    app = QApplication(sys.argv)
    theme_manager.apply_theme(app, settings.get_theme())

    window = MainWindow(
        app,
        note_manager,
        folder_manager,
        tag_manager,
        checklist_manager,
        reminder_manager,
        notification_service,
        reminder_scheduler,
        settings,
    )
    window.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()


EOF

echo ""
echo "Done! Now run:"
echo "  python -m pytest tests/ -v"
echo "  python main.py"
